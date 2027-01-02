#!/usr/bin/env python3
"""
resolver.py - links the focused window to an exported menu.

A global menu needs two things the Wayland protocol world does not hand
us directly:

1. which menus exist. Applications publish theirs in one of two ways:
   they call com.canonical.AppMenu.Registrar.RegisterWindow(windowId,
   menuObjectPath) (Qt, Electron, Chromium, Firefox under X11/XWayland),
   or they are GTK applications exporting org.gtk.Menus on the session
   bus at paths derived from their application id.

2. which menu belongs to the focused window. Registration uses X11
   window ids that Wayland does not expose to us, so instead we match
   by application identity: the registrar sender's unix PID gives us
   /proc/<pid>/cmdline and /proc/<pid>/exe; the focused toplevel's
   app_id comes from wlr-foreign-toplevel. Both sides are normalised
   (lowercased, punctuation stripped) and compared. When toplevel
   tracking is unavailable we fall back to the only registration if
   there is exactly one.

Everything here is pure session-bus + /proc + Wayland - no compositor
IPC of any kind.
"""

import os
import re
import time

import dbus
import dbus.service

from gi.repository import GLib

REGISTRAR_NAME = 'com.canonical.AppMenu.Registrar'
REGISTRAR_PATH = '/com/canonical/AppMenu/Registrar'

NEG_TTL = 30.0               # seconds a failed probe stays cached
DISCOVERED_TTL = 10.0        # seconds a found unregistered menubar is reused
# last reverse-DNS segments too generic to identify an application
_GENERIC_SEGMENTS = {'app', 'application', 'client', 'desktop', 'gui',
                     'launcher', 'main'}

_POLL_EXTERNAL_MS = 2000


def normalize(text):
    if not text:
        return ''
    return re.sub(r'[^a-z0-9]+', '', str(text).lower())


def basename(path):
    return os.path.basename(path.rstrip('/')) if path else ''


class Registration(object):

    def __init__(self, window_id, sender, menu_path):
        self.window_id = window_id
        self.sender = sender
        self.menu_path = menu_path
        self.pid = None
        self.identities = set()      # normalised identity tokens
        self.bus_names = set()       # well-known names of the sender

    def __repr__(self):
        return '<Registration %s %s pid=%s ids=%s>' % (
                self.window_id, self.menu_path, self.pid,
                sorted(self.identities))


class Registrar(object):
    """Owns com.canonical.AppMenu.Registrar and tracks registrations."""

    def __init__(self, session, on_change=None, log=None):
        self.session = session
        self.on_change = on_change or (lambda: None)
        self._log = log or (lambda msg: None)
        self.owned = False
        self.external = False
        self.registrations = {}      # window_id -> Registration
        self._claims = {}  # window ID -> unique sender -> Registration
        self._pid_cache = {}         # sender -> pid
        self._no_menubar = {}        # sender -> time its probe failed
        self._discovered = {}        # app id -> (time, (sender, path))
        self._service = self._watch = None
        self._owner = None
        self._retry = self._timer = 0
        self._active = self._pending = False
        self._epoch = 0

    def snapshot(self):
        """Detach all probe data on the owning thread, including cache keys."""
        return dict(registrations=[(w, r.sender, r.menu_path)
                                   for w, r in self.registrations.items()],
                    caches=self.caches())

    def caches(self):
        return [self._pid_cache.copy(), self._no_menubar.copy(),
                list(self._discovered.items())]

    def restore_caches(self, caches):
        self._pid_cache, self._no_menubar, hits = caches
        self._discovered = {tuple(k) if isinstance(k, list) else k: v
                            for k, v in hits}

    def start(self):
        if self._active:
            return
        self._active = True
        self._watch = self.session.add_signal_receiver(
            self._changed, 'NameOwnerChanged', 'org.freedesktop.DBus',
            'org.freedesktop.DBus', '/org/freedesktop/DBus', arg0=REGISTRAR_NAME)
        self._reconcile()

    def _changed(self, *_):
        # Signals can arrive after a newer transition. Ask the bus for truth.
        if self._active and not self._retry:
            self._retry = GLib.idle_add(self._reconcile)

    def _detach(self):
        self._epoch += 1
        self._pending = self.external = self.owned = False
        self._owner = None
        if self._timer:
            GLib.source_remove(self._timer)
            self._timer = 0
        if self._service is not None:
            self._service.remove_from_connection()
            self._service = None
        self._claims.clear()
        if self.registrations:
            self._rebuild({})

    def stop(self):
        if not self._active:
            return
        self._active = False
        if self._retry:
            GLib.source_remove(self._retry)
            self._retry = 0
        if self._watch is not None:
            if self.session.get_is_connected():
                self._watch.remove()
            self._watch = None
        owned = self.owned
        self._detach()
        if owned and self.session.get_is_connected():
            self.session.release_name(REGISTRAR_NAME)

    def _reconcile(self):
        self._retry = 0
        if not self._active:
            return False
        try:
            # DO_NOT_QUEUE. An already-owned name is normal on a delayed signal.
            result = self.session.request_name(REGISTRAR_NAME, 4)
            if result in (1, 4):  # PRIMARY_OWNER, ALREADY_OWNER
                if self._service is None:
                    self._detach()
                    try:
                        self._service = _RegistrarService(self.session, self)
                    except Exception:
                        self.session.release_name(REGISTRAR_NAME)
                        raise
                    self.owned = True
                    self._log('local registrar')
            else:
                owner = str(self.session.get_name_owner(REGISTRAR_NAME))
                if self._owner != owner:
                    self._detach()
                    self._owner = owner
                    self.external = True
                    self._log('external registrar')
                    self._timer = GLib.timeout_add(_POLL_EXTERNAL_MS, self._poll_external)
                    self._poll_external()
        except dbus.exceptions.DBusException:
            # Lost the race between RequestName and GetNameOwner.
            self._retry = GLib.timeout_add(250, self._reconcile)
        return False

    def _poll_external(self):
        if not self.external or self._pending:
            return self.external
        epoch = self._epoch
        self._pending = True

        def failed(_error):
            if epoch == self._epoch:
                self._pending = False
                if self.registrations:
                    self._rebuild({})
                self._changed()

        def received(menus):
            if epoch != self._epoch:
                return
            self._pending = False
            try:
                rows = ((w, *pair) for w, pair in menus.items()) if isinstance(
                    menus, dict) else menus
                fresh = {}
                for w, s, p in rows:
                    if (int(w) in fresh or not str(s).startswith(':')
                            or len(fresh) >= 4096 or len(str(p)) > 1024):
                        self._rebuild({})
                        return
                    fresh[int(w)] = (str(s), str(p))
            except (TypeError, ValueError):
                self._rebuild({})
                return
            if fresh != {w: (r.sender, r.menu_path)
                         for w, r in self.registrations.items()}:
                self._rebuild(fresh)

        try:
            obj = self.session.get_object(self._owner, REGISTRAR_PATH, introspect=False)
            obj.GetMenus(dbus_interface=REGISTRAR_NAME, timeout=1,
                         reply_handler=received, error_handler=failed)
        except dbus.exceptions.DBusException as exc:
            failed(exc)
        return True

    # -------------------------------------------------- registrar service

    def _publish_claims(self, wid):
        claims = self._claims.get(wid, {})
        if len(claims) == 1:
            self.registrations[wid] = next(iter(claims.values()))
        else:
            # A synthetic ID (including zero) can be shared by several clients.
            # Never select one by order. Wait for unambiguous ownership.
            self.registrations.pop(wid, None)
        if not claims:
            self._claims.pop(wid, None)
        self.on_change()

    def register_window(self, window_id, menu_path, sender):
        wid = int(window_id)
        if (not str(sender).startswith(':') or len(str(menu_path)) > 1024
                or self.external or (wid not in self._claims and len(self._claims) >= 4096)):
            return
        claims = self._claims.setdefault(wid, {})
        if len(claims) >= 64 and sender not in claims:
            return
        claims[str(sender)] = Registration(wid, str(sender), str(menu_path))
        self._publish_claims(wid)

    def unregister_window(self, window_id, sender):
        wid = int(window_id)
        if self._claims.get(wid, {}).pop(str(sender), None) is not None:
            self._publish_claims(wid)

    def registrations_died(self, sender):
        # a bus name vanished; drop its registrations and everything
        # cached about it, so the per-sender caches stay bounded
        self._pid_cache.pop(sender, None)
        self._no_menubar.pop(sender, None)
        for app_id in [a for a, (_t, hit) in self._discovered.items()
                       if hit[0] == sender]:
            del self._discovered[app_id]
        for wid in list(self._claims):
            self.unregister_window(wid, sender)
        dead = [w for w, r in self.registrations.items() if r.sender == sender]
        for window_id in dead:
            del self.registrations[window_id]
        if dead:
            self._log('%s died; dropped %d registrations' % (sender, len(dead)))
            self.on_change()

    def _rebuild(self, mapping):
        self.registrations = {w: Registration(w, s, p)
                              for w, (s, p) in mapping.items()}
        if self._active:
            self.on_change()

    # -------------------------------------------------------- identities

    def _sender_pid(self, sender, *, fresh=False):
        if not fresh and sender in self._pid_cache:
            return self._pid_cache[sender]
        pid = None
        try:
            obj = self.session.get_object('org.freedesktop.DBus',
                                          '/org/freedesktop/DBus')
            pid = int(obj.GetConnectionUnixProcessID(sender, timeout=.35 if fresh else 2))
        except dbus.exceptions.DBusException:
            pid = None
        self._pid_cache[sender] = pid
        return pid

    def _identity_for(self, registration):
        if registration.identities:
            return registration.identities
        pid = registration.pid = self._sender_pid(registration.sender)
        registration.identities = self._identity_for_pid(pid)
        return registration.identities

    def _identity_for_pid(self, pid):
        tokens = set()
        if pid:
            for path in self._proc_paths(pid):
                base = basename(path)
                if base:
                    tokens.add(normalize(base))
            try:
                with open('/proc/%d/cmdline' % pid, 'rb') as handle:
                    args = handle.read().split(b'\x00')
                argv0 = args[0].decode('utf-8', 'replace') if args else ''
                if basename(argv0):
                    tokens.add(normalize(basename(argv0)))
            except OSError:
                pass
        tokens.discard('')
        return tokens

    @staticmethod
    def _proc_paths(pid):
        paths = []
        try:
            paths.append(os.path.realpath('/proc/%d/exe' % pid))
        except OSError:
            pass
        return [p for p in paths if p and p != '/']

    # ------------------------------------------------------------- match

    def match(self, app_id, title, toplevels_available):
        if not self.registrations:
            return None

        exact, loose = self._wanted(app_id)
        # a window title sometimes carries the binary name; weak signal,
        # used only if identity matching fails below

        # the whole app id first; the last reverse-DNS segment only when
        # nothing matches exactly, so two apps sharing a last segment
        # cannot take each other's menus when one of them matches exactly
        best = None
        for wanted in (exact, loose):
            if not wanted:
                continue
            candidates = [r for r in self.registrations.values()
                          if self._identity_for(r) & wanted]
            candidates = self._distinct(candidates)
            if len(candidates) > 1:
                return None
            if candidates:
                best = candidates[0]
            if best is not None:
                break

        if best is None and len(self.registrations) == 1 and \
                not toplevels_available:
            # no way to know what is focused; a single registration is
            # very likely the app the user is using
            best = next(iter(self.registrations.values()))

        return (best.sender, best.menu_path) if best else None

    @staticmethod
    def _distinct(candidates):
        # Multiple registrations of the exact same export aren't ambiguous;
        # different paths or owners are. Never rank by menu length.
        unique = {}
        for registration in candidates:
            unique.setdefault((registration.sender, registration.menu_path), registration)
        return list(unique.values())

    @staticmethod
    def _wanted(app_id):
        """(exact, loose) identity tokens for an app id.

        exact is the whole normalised id. loose is the last segment of a
        reverse-DNS id, so 'org.kde.dolphin' or a flatpak's
        'org.mozilla.firefox' can match its 'dolphin' / 'firefox' binary;
        it stays empty when that segment is too generic to identify an
        app ('org.example.App' must not match every 'app' binary)."""
        exact = {normalize(app_id)} - {''}
        loose = set()
        if app_id and '.' in str(app_id):
            last = normalize(str(app_id).rsplit('.', 1)[-1])
            if len(last) >= 3 and last not in _GENERIC_SEGMENTS:
                loose = {last} - exact
        return exact, loose

    # ------------------------------------------------ unregistered menus

    def discover_unregistered(self, app_id, focused_pid=None):
        """Qt applications on compositors without KDE's appmenu Wayland
        protocol hide their menubar and export it at /MenuBar/<n>, but
        never call RegisterWindow, so the registrar never hears of them.
        Look for those objects on the bus connections of processes whose
        identity matches the focused app. Refuse competing exports in the
        strongest identity tier instead of guessing from menu length.

        A hit is cached per app id for DISCOVERED_TTL seconds and dropped
        as soon as its bus name vanishes (registrations_died), so refocusing
        the app does not repeat the ListNames/Introspect/GetLayout round."""
        now = time.monotonic()
        self.deadline = now + 2
        self.module = []
        cache_key = (app_id, focused_pid) if focused_pid else app_id
        cached = self._discovered.get(cache_key)
        if cached is not None:
            if now - cached[0] < DISCOVERED_TTL:
                return cached[1]
            del self._discovered[cache_key]

        exact, loose = self._wanted(app_id)
        if not exact and not loose:
            return None
        try:
            obj = self.session.get_object('org.freedesktop.DBus',
                                          '/org/freedesktop/DBus')
            names = obj.ListNames(dbus_interface='org.freedesktop.DBus',
                                  timeout=2)
        except dbus.exceptions.DBusException:
            return None
        # Exact process/app identity outranks loose names, but competing
        # exports in the same tier cannot be assigned to a window safely.
        candidates, rank = set(), 0
        for name in names:
            if getattr(self, 'cancelled', lambda: False)() or time.monotonic() >= self.deadline:
                return None
            name = str(name)
            if not name.startswith(':'):
                continue
            if now - self._no_menubar.get(name, -NEG_TTL) < NEG_TTL:
                continue
            pid = self._sender_pid(name)
            if not pid:
                continue
            if focused_pid and pid != focused_pid:
                continue
            identity = self._identity_for_pid(pid)
            tier = 3 if focused_pid else 2 if identity & exact else 1 if identity & loose else 0
            if not tier:
                continue
            found = False
            for path in self._menubar_paths(name):
                count = self._top_level_count(name, path)
                if count is None:
                    continue
                found = True
                if tier > rank:
                    candidates, rank = set(), tier
                if tier == rank:
                    candidates.add((name, path))
            if not found and not self.module:
                # a hung or menu-less process: do not ask it again soon
                self._no_menubar[name] = now
        best = next(iter(candidates)) if len(candidates) == 1 else None
        if best:
            self._discovered[cache_key] = (now, best)
            self._log('unregistered menubar %s %s for %s'
                      % (best[0], best[1], app_id))
        return best

    def _menubar_paths(self, name):
        from native_probe import inspect_owner, DBUSMENU
        try:
            paths = inspect_owner(self.session, name, self.deadline)
        except Exception:
            return []
        for path, kind in paths:
            if kind != DBUSMENU:
                self.module.append((name, path))
        return [p for p,k in paths if k == DBUSMENU]

    def _top_level_count(self, name, path):
        try:
            obj = self.session.get_object(name, path, introspect=False)
            layout = obj.GetLayout(0, 1, dbus.Array([], signature='s'),
                                   dbus_interface='com.canonical.dbusmenu',
                                   timeout=.5)
            return len(layout[1][2])
        except (dbus.exceptions.DBusException, IndexError, TypeError):
            return None


class _RegistrarService(dbus.service.Object):
    """The com.canonical.AppMenu.Registrar interface apps call."""

    def __init__(self, bus_name, owner):
        dbus.service.Object.__init__(self, bus_name, REGISTRAR_PATH)
        self.owner = owner

    @dbus.service.method(REGISTRAR_NAME, in_signature='uo',
                         sender_keyword='sender')
    def RegisterWindow(self, windowId, menuObjectPath, sender=None):
        self.owner.register_window(int(windowId), str(menuObjectPath),
                                   str(sender))

    @dbus.service.method(REGISTRAR_NAME, in_signature='u', sender_keyword='sender')
    def UnregisterWindow(self, windowId, sender=None):
        self.owner.unregister_window(windowId, sender)

    @dbus.service.method(REGISTRAR_NAME, in_signature='u', out_signature='so')
    def GetMenuForWindow(self, windowId):
        reg = self.owner.registrations.get(int(windowId))
        if reg:
            return dbus.Struct((dbus.String(reg.sender),
                                dbus.ObjectPath(reg.menu_path)))
        raise dbus.exceptions.DBusException(
                'com.canonical.AppMenu.Registrar.Error.NoMenuForWindow')

    @dbus.service.method(REGISTRAR_NAME, out_signature='a{u(so)}')
    def GetMenus(self):
        out = {}
        for window_id, reg in self.owner.registrations.items():
            out[dbus.UInt32(window_id)] = dbus.Struct((
                    dbus.String(reg.sender),
                    dbus.ObjectPath(reg.menu_path)))
        return out

    @dbus.service.signal(REGISTRAR_NAME, signature='uo')
    def WindowRegistered(self, windowId, menuObjectPath):
        pass

    @dbus.service.signal(REGISTRAR_NAME, signature='u')
    def WindowUnregistered(self, windowId):
        pass


# ---------------------------------------------------------------------------
# GTK application menu discovery
# ---------------------------------------------------------------------------

INTROSPECT_IFACE = 'org.freedesktop.DBus.Introspectable'


class GtkProbe(object):
    """Discovers GTK menubar export paths for an application id.

    GtkApplication exports org.gtk.Actions at the application object path
    (/org/gnome/Nautilus for app id org.gnome.Nautilus) and the menubar
    GMenuModel with org.gtk.Menus under <app path>/menus/menubar (the app
    menu, when present, under /menus/appmenu). Window actions live under
    <app path>/window/<n>. We confirm every path with a D-Bus Introspect
    before using it, so nothing is assumed.
    """

    def __init__(self, session, log=None):
        self.session = session
        self._log = log or (lambda msg: None)
        self._neg_cache = {}         # bus_name -> time of last failure

    def discover(self, app_id):
        if not app_id or '.' not in app_id:
            return None
        bus_name = app_id
        failed_at = self._neg_cache.get(bus_name)
        if failed_at is not None and time.time() - failed_at < NEG_TTL:
            return None
        try:
            owner = self.session.get_object('org.freedesktop.DBus',
                                            '/org/freedesktop/DBus')
            if not owner.NameHasOwner(bus_name, timeout=2):
                self._neg_cache[bus_name] = time.time()
                return None
        except dbus.exceptions.DBusException:
            self._neg_cache[bus_name] = time.time()
            return None

        # GApplication maps '-' to '_': D-Bus object paths do not allow '-'
        app_path = '/' + bus_name.replace('.', '/').replace('-', '_')
        if not self._introspectable(bus_name, app_path):
            self._neg_cache[bus_name] = time.time()
            return None

        win_path = self._find_window_path(bus_name, app_path)
        menubar_path, appmenu_path = self._find_menu_paths(bus_name, app_path)
        if not menubar_path and not appmenu_path:
            self._neg_cache[bus_name] = time.time()
            return None

        self._log('gtk probe %s: bus=%s app=%s win=%s menubar=%s appmenu=%s'
                  % (app_id, bus_name, app_path, win_path, menubar_path,
                     appmenu_path))
        return {
            'bus_name': bus_name,
            'app_path': app_path,
            'win_path': win_path,
            'menubar_path': menubar_path,
            'appmenu_path': appmenu_path,
        }

    def _introspectable(self, bus_name, path):
        xml = self._introspect(bus_name, path)
        return xml is not None and 'org.gtk.Actions' in xml

    def _find_window_path(self, bus_name, app_path, *, active_only=False):
        xml = self._introspect(bus_name, app_path)
        if not xml or '/window"' not in xml and "name='window'" not in xml \
                and 'name="window"' not in xml:
            return None
        win_dir = app_path + '/window'
        xml = self._introspect(bus_name, win_dir)
        if not xml:
            return None
        numbers = re.findall(r'name=["\'](\d+)["\']', xml)
        if active_only:
            return self.active_window(bus_name, win_dir, numbers) if 1 <= len(numbers) <= 12 else None
        if len(numbers) == 1:
            candidate = win_dir + '/' + numbers[0]
            if self._introspect(bus_name, candidate) is not None:
                return candidate
        if 1 < len(numbers) <= 12:
            return self.active_window(bus_name, win_dir, numbers)
        return None

    def active_window(self, bus_name, win_dir, numbers):
        """Some applications expose a boolean win.is-active GAction."""
        active = []
        deadline = time.monotonic() + .5
        for number in numbers:
            remaining = deadline - time.monotonic()
            if remaining <= 0:
                return None
            path = win_dir + '/' + number
            try:
                obj = self.session.get_object(bus_name, path, introspect=False)
                actions = dbus.Interface(obj, 'org.gtk.Actions')
                _, _, state = actions.Describe('is-active', timeout=remaining)
                if len(state) != 1 or not isinstance(state[0], dbus.Boolean):
                    return None
                if state[0]:
                    active.append(path)
            except dbus.exceptions.DBusException:
                return None
        return active[0] if len(active) == 1 else None

    def _find_menu_paths(self, bus_name, app_path):
        candidates = []
        xml = self._introspect(bus_name, app_path)
        if xml and ('name="menus"' in xml or "name='menus'" in xml):
            menus_dir = app_path + '/menus'
            sub = self._introspect(bus_name, menus_dir)
            if sub:
                for child in re.findall(r'name=["\']([^"\']+)["\']', sub):
                    if child in ('menubar', 'appmenu'):
                        path = menus_dir + '/' + child
                        if path not in candidates:
                            candidates.append(path)
        if not candidates:
            # standard GtkApplication layout, verified anyway
            candidates = [app_path + '/menus/menubar',
                          app_path + '/menus/appmenu']
        menubar_path = None
        appmenu_path = None
        for candidate in candidates:
            xml = self._introspect(bus_name, candidate)
            if not xml or 'org.gtk.Menus' not in xml:
                continue
            if candidate.endswith('/menubar'):
                menubar_path = candidate
            elif candidate.endswith('/appmenu'):
                appmenu_path = candidate
        return menubar_path, appmenu_path

    def _introspect(self, bus_name, path):
        try:
            obj = self.session.get_object(bus_name, path, introspect=False)
            iface = dbus.Interface(obj, INTROSPECT_IFACE)
            xml = str(iface.Introspect(timeout=.5))
            return xml if len(xml) <= 262144 else None
        except (dbus.exceptions.DBusException, ValueError):
            # ValueError: the app id yields an invalid object path
            return None
