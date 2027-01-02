#!/usr/bin/env python3
"""
globalmenu_daemon.py - companion daemon for the Noctalia global-menu
plugin.

The Noctalia v5 plugin runtime cannot speak D-Bus or Wayland, so this
daemon does all of that work and talks to the plugin over two simple
channels:

  daemon -> plugin   JSON lines on stdout, consumed by the plugin's
                     service entry with noctalia.runStream().
  plugin -> daemon   HTTP POST on a loopback-only server; the ephemeral
                     port and a private per-session token are reported
                     in the initial hello line, and every request must
                     present the token in an X-GlobalMenu-Token header.

Menus come from (in order of preference, per focused application):
  1. com.canonical.dbusmenu  (Qt, Electron, Chromium, Firefox apps that
     registered with the AppMenu registrar)
  2. org.gtk.Menus           (GTK applications exporting a menubar)
  3. shortcut mappings       (curated menus whose items activate GTK
                             actions or synthesize keystrokes)
  4. accessibility           (opt-in, niri only)
  5. fallback                (window + session actions)

Window tracking uses wlr-foreign-toplevel-management with additional
focus validation through niri IPC when available.
"""

import argparse
import hashlib
import subprocess
import hmac
import json
import os
import re
import secrets
import shutil
import signal
import socket
import sys
import threading
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

import dbus
from dbus.mainloop.glib import DBusGMainLoop
try:
    from gi.repository import Gio, GioUnix, GLib
    _DesktopAppInfo = GioUnix.DesktopAppInfo
except ImportError:
    from gi.repository import Gio, GLib
    _DesktopAppInfo = Gio.DesktopAppInfo

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))

import fcntl
from pathlib import Path
import supervisor
import state_events
import private_state
import compatibility
import compat_setup
from collections import deque
from concurrent.futures import ThreadPoolExecutor
import accessible
from compatibility import REASONS as accessible_reasons, Cache, Refused, require, focus, comm, unique_process_window, matches
from providers import (
    ActiveWindowEvidence,
    Capability,
    CapabilityLevel,
    CAPABILITY_LEVEL_MODES,
    ConnectionHealth,
    EvidenceSnapshot,
    EvidenceState,
    IdentityBinding,
    NONE_PROVIDER,
    ObjectLifetime,
    OperationKind,
    OutputPlacementEvidence,
    ProcessIdentityEvidence,
    ProviderId,
    WindowManagementEvidence,
    WorkspaceOccupancyEvidence,
    authorize_operation,
    classify_capability_level,
    dispatch_permission,
    niri_toplevel_associations,
    reconcile_all,
    reconcile_evidence,
    sway_toplevel_associations,
)
from hudsearch import HudIndex                       # noqa: E402
from fallback import FallbackMenu                 # noqa: E402
from keyer import Keyer                           # noqa: E402
from menureader import DbusMenuReader, GtkMenuReader  # noqa: E402
from resolver import Registrar, GtkProbe          # noqa: E402
from shortcuts import ShortcutStore               # noqa: E402
from waybridge import WaylandBridge, query_workspace_desktop  # noqa: E402

PROTOCOL = 1
HEARTBEAT_MS = 4000
CHUNK_SIZE = 48000
RESEND_AFTER_ACTIVATE_MS = 300
PROBE_COALESCE_MS = 35
PROBE_MODERATE_COALESCE_MS = 150
PROBE_BURST_COALESCE_MS = 350
ADAPTIVE_WINDOW_SEC = 1.0


class StdoutBridge(object):
    """Serialises JSON lines to stdout (main thread only).

    The HUD index for the current menu is built lazily, on the HTTP thread
    that serves the first /hud-search request, instead of on the main loop at
    every publication. Focus switching publishes several menus in a row and
    the bar never reads the index, so the eager build was main-loop time
    proportional to menu size that the user did not see any benefit from.
    """

    def __init__(self):
        self._lock = threading.Lock()
        self.tree_seq = 0
        self._hud_lock = threading.Lock()
        self._hud_build_lock = threading.Lock()
        self._hud_args = None
        self._hud_built = None

    def line(self, payload):
        try:
            data = json.dumps(payload)
        except (TypeError, ValueError):
            return
        with self._lock:
            try:
                sys.stdout.write(data + '\n')
                sys.stdout.flush()
            except (BrokenPipeError, OSError):
                return

    @property
    def hud_index(self):
        # Only readers serialize index construction. Publications never wait
        # for a search, and the JSON snapshot is immutable across threads.
        with self._hud_build_lock:
            with self._hud_lock:
                args = self._hud_args
                if self._hud_built is not None or args is None:
                    return self._hud_built
            index = HudIndex(*args[:-1], json.loads(args[-1]))
            with self._hud_lock:
                if self._hud_args is not args:
                    return None
                self._hud_built = index
                return index

    @hud_index.setter
    def hud_index(self, index):
        with self._hud_lock:
            self._hud_args = None
            self._hud_built = index

    def emit_menu(self, app_id, title, source, tree, app_name='', status='',
                  window_id=None, encoded_tree=None):
        self.tree_seq += 1
        header = {'type': 'menu', 'app': app_id or '', 'title': title or '',
                  'appName': app_name or '', 'source': source,
                  'windowId': window_id, 'id': self.tree_seq,
                  'status': status}
        body = encoded_tree if encoded_tree is not None else json.dumps(tree)
        with self._hud_lock:
            self._hud_args = (app_id or '', source, window_id, self.tree_seq, body)
            self._hud_built = None
        if len(body) <= CHUNK_SIZE:
            header['tree'] = tree
            self.line(header)
            return
        chunks = [body[i:i + CHUNK_SIZE]
                  for i in range(0, len(body), CHUNK_SIZE)]
        header['chunks'] = len(chunks)
        for index, chunk in enumerate(chunks):
            part = dict(header)
            part['chunk'] = index
            part['body'] = chunk
            self.line(part)
            if index < len(chunks) - 1:
                # keep part ordering deterministic
                with self._lock:
                    sys.stdout.flush()


class LocalHTTPServer(ThreadingHTTPServer):
    """Bound handlers before spawning threads, including unauthenticated peers."""
    request_queue_size = 16
    connection_seconds = 5

    def __init__(self, *args, **kwargs):
        self.slots = threading.BoundedSemaphore(12)
        super().__init__(*args, **kwargs)

    def process_request(self, request, address):
        if not self.slots.acquire(blocking=False):
            self.shutdown_request(request)
            return
        try:
            super().process_request(request, address)
        except BaseException:
            self.slots.release()
            raise

    def process_request_thread(self, request, address):
        def expire():
            try:
                request.shutdown(socket.SHUT_RDWR)
            except OSError:
                pass
        timer = threading.Timer(self.connection_seconds, expire)
        try:
            request.settimeout(2)
            timer.start()
            super().process_request_thread(request, address)
        finally:
            timer.cancel()
            self.slots.release()

    def handle_error(self, request, address):
        # Never dump request data, partial JSON or exception text to stderr.
        pass


class CommandServer(BaseHTTPRequestHandler):
    daemon_ref = None

    def log_message(self, fmt, *args):
        pass

    def _reply(self, payload):
        try:
            data = json.dumps(payload).encode('utf-8')
            self.send_response(200)
            self.send_header('Content-Type', 'application/json')
            self.send_header('Content-Length', str(len(data)))
            self.end_headers()
            self.wfile.write(data)
        except (OSError, BrokenPipeError):
            pass

    def _deny(self):
        try:
            self.send_response(403)
            self.send_header('Content-Length', '0')
            self.end_headers()
        except (OSError, BrokenPipeError):
            pass

    def _authorized(self):
        """Only the plugin that spawned this daemon may talk to it.

        A binding to 127.0.0.1 alone does not separate users on a
        multi-user machine, so every request must present the private
        token from the hello line and name the loopback host.
        """
        ref = self.daemon_ref
        if ref is None or not ref.token:
            return False
        supplied = self.headers.get('X-GlobalMenu-Token', '')
        try:
            if not hmac.compare_digest(supplied.encode('utf-8'),
                                       str(ref.token).encode('utf-8')):
                return False
        except (AttributeError, UnicodeEncodeError):
            return False
        host = self.headers.get('Host', '')
        hostname = host.split(':', 1)[0].strip().lower()
        return hostname in ('127.0.0.1', 'localhost')

    def do_GET(self):
        if not self._authorized():
            self._deny()
            return
        if self.path == '/health':
            self._reply({'ok': True, 'source': self.daemon_ref.source_name})
        else:
            self._reply({'ok': False})

    def do_POST(self):
        if not self._authorized():
            self._deny()
            return
        ctype = self.headers.get('Content-Type', '').split(';', 1)[0]
        if self.path not in ('/cmd', '/hud-search') or ctype.strip().lower() != 'application/json':
            self._reply({'ok': False})
            return
        try:
            if self.headers.get('Transfer-Encoding') or len(self.headers.get_all('Content-Length', [])) != 1:
                self._reply({'ok': False})
                return
            length = int(self.headers['Content-Length'])
            if length < 0 or length > 65536:
                self._reply({'ok': False})
                return
            body = self.rfile.read(length)
            if len(body) != length:
                return
            request = json.loads(body.decode('utf-8'))
        except (ValueError, OSError, RecursionError):
            self._reply({'ok': False})
            return
        if not isinstance(request, dict):
            self._reply({'ok': False})
            return
        if self.path == '/hud-search':
            index = getattr(self.daemon_ref.out, 'hud_index', None)
            self._reply(index.response(request) if index and getattr(self.daemon_ref, '_ready', True)
                        else {'ok': False})
            return
        self._reply({'ok': self.daemon_ref.queue_command(request) is not False})


def enabled_key(tree, key):
    return any((n.get('enabled') or n.get('deferred')) and (n.get('key') == key or
               enabled_key(n.get('children', []), key)) for n in tree)


class GlobalMenuDaemon(object):

    def __init__(self, data_dir, shortcuts_dir, verbose=False):
        self.data_dir = data_dir
        self.shortcuts_dir = shortcuts_dir
        self.verbose = verbose
        self.debug_flag = Path(data_dir) / 'debug.enabled'
        try:
            private_state.read(self.debug_flag, 64)
            self.debug = True
        except (OSError, ValueError):
            self.debug = False
        self._stopping = self._ready = False
        self._initial_id = self._watch_id = self._resolve_id = 0
        self._death_watch = None
        self._departed = None
        self.revisions = {}
        self.target = self.window = None

        self.out = StdoutBridge()
        self.token = secrets.token_hex(32)
        self.session = None
        self.registrar = None
        self.gtk_probe = None
        self.store = None
        self.keyer = Keyer(self.log)
        self.wayland = None
        self.fallback = None

        self.reader = None
        self.source_name = 'none'
        self.app_id = None
        self.app_title = None
        self.app_name = ''
        self.mapping = None
        self.shortcut_actions = {}
        self.last_tree = []
        self._app_names = {}
        self._wm_classes = None
        self._last_window_state = None
        self._last_desktop_state = None
        self._workspace_sample = None
        self._workspace_sample_rev = 0
        self._workspace_sample_running = False
        self._workspace_sample_timer = 0

        self.generation = 0
        self.status = ''
        self.last_snapshot = None
        self.worker = ThreadPoolExecutor(max_workers=1)
        self.pending = None
        self.access_busy = False
        self._variants = {}
        self._events = None
        self._event_failures = 0
        self._event_refresh = 0
        self._workspace_socket = None
        self._workspaces = {}
        self._niri_windows = {}
        self._niri_focused_id = None
        self._niri_focus_tracked = False
        self._sway_associations = ()
        self._focused_space = None
        self._workspace_watch = 0
        self._workspace_timeout = self._workspace_retry = 0
        self._workspace_attempts = 0
        self._wayland_ready_epoch = 0
        self._workspace_since = None
        self._workspace_epoch = 1
        self._workspace_rev = 0
        self._workspace_observed_at = 0.0
        self._target_observed_at = 0.0
        self._empty_workspace = False
        self._discovery = None  # active cold-discovery metadata for the shield
        self._ipc_retries = {}
        self.config = {'accessibleMenus': False, 'shortcutMenus': True, 'fallbackMenus': True}
        self._command_slots = threading.BoundedSemaphore(64)
        self._http = None
        self._heartbeat_id = 0
        self._probe_timer = 0
        self._probe_token = None
        self._resolve_times = deque(maxlen=12)
        self._resolving = False
        self.last_evidence = None
        self._manual_exporter = None
        self._exporter_scan_id = 0
        self._exporter_candidates = {}
        self._exporter_selection_id = 0
        self._exporter_pending = None
        self._compat_cache = {}
        self._compat_state = None
        self._compat_context = None

    # ------------------------------------------------------------- logging

    def log(self, message):
        if self.verbose:
            # Callers can see private paths, labels and exception text.
            safe = message if message in ('local registrar', 'external registrar',
                                          'command error', 'unknown command',
                                          'wayland send failed') else 'backend event'
            sys.stderr.write('[global-menu-daemon] %s\n' % safe)
            sys.stderr.flush()

    # ---------------------------------------------------------------- setup

    def _display_app_name(self, app_id):
        """Human name for an app id ("org.gnome.Nautilus" -> "Files")."""
        if not app_id:
            return ''
        cached = self._app_names.get(app_id)
        if cached is not None:
            return cached
        name = ''
        for candidate in (app_id + '.desktop', app_id):
            try:
                info = _DesktopAppInfo.new(candidate)
            except Exception:
                info = None
            if info is not None:
                name = info.get_display_name() or info.get_name() or ''
                if name:
                    break
        if not name:
            # Wine/Xwayland apps ("robloxstudiobeta.exe") match no desktop id;
            # their .desktop file names the window class in StartupWMClass
            name = self._wm_class_names().get(str(app_id).lower(), '')
        if name:
            # "Roblox Studio (Vinegar)" -> "Roblox Studio": a trailing
            # parenthetical names the packaging, not the app
            name = re.sub(r'\s*\([^()]*\)\s*$', '', name) or name
        else:
            base = re.sub(r'\.exe$', '', str(app_id), flags=re.IGNORECASE)
            tail = base.rsplit('.', 1)[-1]
            name = re.sub(r'[-_]+', ' ', tail).strip().title()
        self._app_names[app_id] = name
        return name

    def _wm_class_names(self):
        """StartupWMClass (lowercased) -> display name, built once.

        shortcut: apps installed after the daemon started are not indexed
        until the plugin reloads; rebuild on a miss if that matters.
        """
        if self._wm_classes is None:
            self._wm_classes = {}
            try:
                apps = Gio.AppInfo.get_all()
            except Exception:
                apps = []
            for info in apps:
                get_class = getattr(info, 'get_startup_wm_class', None)
                try:
                    wm_class = get_class() if get_class else None
                except (TypeError, AttributeError):
                    # Some GI versions expose an unbound method on AppInfo.
                    continue
                if wm_class:
                    label = info.get_display_name() or info.get_name() or ''
                    if label:
                        self._wm_classes.setdefault(wm_class.lower(), label)
        return self._wm_classes

    def setup(self):
        from dbus.mainloop.glib import threads_init
        threads_init()
        self.trace('startup')
        try:
            self.session = dbus.SessionBus(private=True, mainloop=DBusGMainLoop())
            self.session.set_exit_on_disconnect(False)
            self.session.call_on_disconnection(self._disconnected)
        except dbus.exceptions.DBusException as exc:
            self.out.line({'type': 'fatal', 'error':
                           'no session bus'})
            return False

        self._load_config()
        # Wait for the current shell configuration before touching AT-SPI.
        self.config['accessibleMenus'] = False

        self.registrar = Registrar(self.session, on_change=self._schedule_resolve,
                                   log=self.log)
        self.gtk_probe = GtkProbe(self.session, log=self.log)

        user_shortcuts = os.path.expanduser(
                '~/.config/noctalia/global-menu/shortcuts/apps')
        self.store = ShortcutStore(self.shortcuts_dir, user_shortcuts,
                                   log=self.log)

        self.wayland = WaylandBridge(on_focus=self._on_focus_changed,
                                     on_update=self._on_windows_changed,
                                     on_disconnect=self._on_wayland_disconnected,
                                     on_topology=self._on_workspace_topology,
                                     on_toplevel_list=self._on_toplevel_list,
                                     log=self.log)
        if not self.wayland.start():
            self.wayland.stop()
            self.wayland = None
            self.log('no wayland tracking; menus match by single '
                     'registration only')

        self.fallback = FallbackMenu(self.session, self.wayland)

        self._start_http()
        self._watch_bus_deaths()
        self._watch_workspaces()

        if self.wayland is not None:
            self._watch_id = GLib.io_add_watch(self.wayland.get_watch_fd(), GLib.IO_IN,
                              self._on_wayland_watch)

        self._heartbeat_id = GLib.timeout_add(HEARTBEAT_MS, self._heartbeat)
        self.registrar.start()
        self._ready = True
        self.trace('ready', registrar=self.registrar.owned)
        self._emit_hello()
        # publish the focused window's state (maximized/minimized/...)
        self._emit_window_state()
        self._refresh_workspace_sample()
        # first resolve once things settle
        self._initial_id = GLib.timeout_add(600, self._initial_resolve)
        return True

    def _disconnected(self, _connection):
        if self._ready:
            self.trace("bus_disconnected")
            os.kill(os.getpid(), signal.SIGTERM)

    def _schedule_resolve(self):
        if self._ready and not self._resolve_id:
            self._resolve_id = GLib.idle_add(self._deferred_resolve)

    def _deferred_resolve(self):
        self._resolve_id = 0
        if self._ready:
            self.resolve()
        return False

    def _initial_resolve(self):
        self._initial_id = 0
        if not self.generation:
            self.resolve()
        return False

    def _emit_hello(self):
        """The one-time handshake: port + private token for the HTTP API."""
        self.out.line({
            'type': 'hello', 'protocol': PROTOCOL, 'debug': self.debug,
            'port': self._http_port,
            'pid': os.getpid(), 'started': compatibility._start_time(os.getpid()),
            'token': self.token,
            'features': self._features(),
        })

    def _features(self):
        caps = self.wayland.capabilities() if self.wayland is not None else {}
        cap_names = frozenset(caps.get('capabilitySet', ()))
        cap_enums = {c for c in Capability if c.value in cap_names}
        has_pid = bool(self.target and len(self.target) == 4 and self.target[3])
        has_plc = bool(self._tracked_placement(self.target))
        if has_pid:
            cap_enums.add(Capability.PROCESS_IDENTITY)
        if has_plc:
            cap_enums.add(Capability.OUTPUT_PLACEMENT)
        manual_live = bool(
            self._manual_exporter and self.reader
            and not getattr(self.reader, 'stopped', False)
            and not self.reader.empty()
        )
        exporter_selection_ready = bool(self._ready and getattr(self, 'session', None))
        level = classify_capability_level(
            cap_enums,
            has_process_identity=has_pid,
            has_output_placement=has_plc,
            has_manual_exporter=manual_live,
        )
        return {
            'connectionState': caps.get('connectionState', 'disconnected'),
            'connectionEpoch': caps.get('connectionEpoch', 0),
            'toplevels': (self.wayland is not None and
                          self.wayland.has_toplevels()),
            'fullscreen': (self.wayland is not None and
                           self.wayland.has_toplevels() and
                           self.wayland.manager_version >= 2),
            'extWorkspace': bool(caps.get('extWorkspace')),
            'extToplevelList': bool(caps.get('extToplevelList')),
            'toplevelList': bool(caps.get('toplevelList')),
            'toplevelListInitialComplete': bool(caps.get('toplevelListInitialComplete')),
            'toplevelListHealth': caps.get('toplevelListHealth', EvidenceState.UNKNOWN.value),
            'toplevelListEpoch': caps.get('toplevelListEpoch', 0),
            'workspaceTopology': bool(caps.get('workspaceTopology')),
            'workspaceTopologyHealth': caps.get('workspaceTopologyHealth', EvidenceState.UNKNOWN.value),
            'workspaceTopologyEpoch': caps.get('workspaceTopologyEpoch', 0),
            'workspaceAdapter': caps.get('workspaceAdapter'),
            'capabilitySet': sorted(cap_names),
            'capabilityLevel': level.value,
            'capabilityMode': CAPABILITY_LEVEL_MODES[level],
            'discoverySupported': level is CapabilityLevel.A,
            'windowControlsSupported': Capability.WINDOW_MANAGEMENT in cap_enums,
            'manualSelection': manual_live,
            'nativeMenuAvailable': bool(
                self.reader and self.source_name in ('dbusmenu', 'gtk')
                and not getattr(self.reader, 'stopped', False)
                and not self.reader.empty()),
            'nativeExporterSelectionAvailable': bool(
                exporter_selection_ready and not self.mapping),
            'nativeExporterSelectionBlocked': bool(
                exporter_selection_ready and self.mapping),
            'compatibilitySetupSupported': True,
            'providerEpoch': caps.get('epoch', 0),
            'health': caps.get('health', EvidenceState.UNKNOWN.value),
            'wtype': self.keyer.available(),
            'registrar': self.registrar.owned,
            'shortcuts': len(self.store.mappings),
        }

    def _publish_capabilities(self):
        features = self._features()
        if (features['connectionState'] == 'ready'
                and features['connectionEpoch'] != self._wayland_ready_epoch):
            self._wayland_ready_epoch = features['connectionEpoch']
            # A long outage may exhaust the independent IPC stream retries.
            # A synchronized display is a new opportunity, not a budget reset.
            if not self._workspace_watch and not self._workspace_retry and self._workspace_attempts:
                self._watch_workspaces()
        if features != getattr(self, '_last_features', None):
            self._last_features = features
            self.out.line({'type': 'capabilities', 'features': features})

    def _start_http(self):
        CommandServer.daemon_ref = self
        server = LocalHTTPServer(('127.0.0.1', 0), CommandServer)
        self._http = server
        self._http_port = server.server_address[1]
        thread = threading.Thread(target=server.serve_forever,
                                  name='globalmenu-http')
        thread.daemon = True
        thread.start()

    def _watch_bus_deaths(self):
        self._death_watch = self.session.add_signal_receiver(
                self._bus_name_vanished, 'NameOwnerChanged',
                'org.freedesktop.DBus', 'org.freedesktop.DBus',
                '/org/freedesktop/DBus')

    def _bus_name_vanished(self, name, old, new):
        if self._ready and name and not new and self.registrar:
            if self._departed is not None:
                self._departed.add(str(name))
            self.registrar.registrations_died(str(name))
            if self._manual_exporter and self._manual_exporter.get('sender') == str(name):
                self._clear_manual_exporter()
                self._publish_capabilities()
                self._schedule_resolve()
            if self.reader and name in (getattr(self.reader, 'sender', None),
                                        getattr(self.reader, 'bus_name', None)):
                self._schedule_resolve()

    def _watch_workspaces(self):
        self._workspace_retry = 0
        if self._stopping or self._workspace_watch:
            return False
        try:
            if compatibility.focus_provider() != 'niri' or not os.getenv('NIRI_SOCKET'):
                return False
            sock = self._workspace_socket = socket.socket(socket.AF_UNIX)
            sock.settimeout(.35)
            sock.connect(os.environ['NIRI_SOCKET'])
            sock.sendall(b'"EventStream"\n')
            sock.setblocking(False)
            self._workspace_buffer = bytearray()
            flags = GLib.IO_IN | GLib.IO_HUP | GLib.IO_ERR | GLib.IO_NVAL
            self._workspace_watch = GLib.io_add_watch(sock.fileno(), flags, self._workspace_events)
            self._workspace_timeout = GLib.timeout_add(2000, self._snapshot_expired, sock)
        except (OSError, Refused):
            self._workspace_lost()
        return False

    def _snapshot_expired(self, sock):
        if sock is self._workspace_socket and self._workspace_since is None:
            self._workspace_timeout = 0
            self._workspace_lost()
        return False

    def _workspace_lost(self):
        for source in (self._workspace_watch, self._workspace_timeout):
            if source:
                GLib.source_remove(source)
        self._workspace_watch = self._workspace_timeout = 0
        if self._workspace_socket:
            self._workspace_socket.close()
            self._workspace_socket = None
        self._workspaces.clear()
        self._niri_windows.clear()
        self._niri_focused_id = None
        self._niri_focus_tracked = False
        self._focused_space = None
        self._workspace_epoch = getattr(self, '_workspace_epoch', 0) + 1
        self._workspace_rev = 0
        self._workspace_observed_at = 0.0
        self._workspace_sample = None
        self._workspace_sample_rev += 1
        self._emit_window_state()
        self._refresh_workspace_sample()
        if self._discovery is not None:
            self._cancel_discovery('workspace_tracking_lost')
            self.status = 'Interrupted'
            self.emit_current()
        # A flapping socket cannot reset its budget just by connecting.
        if self._workspace_since is not None and time.monotonic() - self._workspace_since >= 30:
            self._workspace_attempts = 0
        self._workspace_since = None
        delays = (500, 2000, 5000)
        if not self._stopping and not self._workspace_retry:
            if self._workspace_attempts < len(delays):
                delay = delays[self._workspace_attempts]
                self._workspace_attempts += 1
            else:
                # IPC may restart independently of the display connection.
                delay = 15000 + secrets.randbelow(5001)
            self._workspace_retry = GLib.timeout_add(delay, self._watch_workspaces)

    def _workspace_events(self, _fd, condition):
        try:
            require(not condition & (GLib.IO_HUP | GLib.IO_ERR | GLib.IO_NVAL))
            data = self._workspace_socket.recv(65536)
            require(data)
            self._workspace_buffer.extend(data)
            require(len(self._workspace_buffer) <= 4 * 1024 * 1024)
            while b'\n' in self._workspace_buffer:
                raw, _, self._workspace_buffer = self._workspace_buffer.partition(b'\n')
                event = json.loads(raw)
                require(isinstance(event, dict) and 'Err' not in event)
                self._workspace_event(event)
            return True
        except BlockingIOError:
            return True
        except (OSError, ValueError, Refused, KeyError, TypeError, AttributeError):
            self._workspace_watch = 0  # Returning False removes this source.
            self._workspace_lost()
            return False

    def _workspace_event(self, event):
        # Consume the atomic initial snapshot and ordered Niri deltas. Do
        # not block the UI loop on another compositor round trip per event.
        if 'WorkspacesChanged' in event:
            rows = event['WorkspacesChanged']['workspaces']
            require(isinstance(rows, list) and all(isinstance(w, dict)
                    and type(w.get('id')) is int and type(w.get('is_focused')) is bool
                    and 'active_window_id' in w and 'output' in w for w in rows))
            require(sum(w['is_focused'] for w in rows) <= 1)
            if self._workspace_timeout:
                GLib.source_remove(self._workspace_timeout)
                self._workspace_timeout = 0
            if self._workspace_since is None:
                self._workspace_since = time.monotonic()
            self._workspaces = {w['id']: w for w in rows}
            self._focused_space = next((w['id'] for w in rows if w['is_focused']), None)
        elif 'WorkspaceActiveWindowChanged' in event:
            change = event['WorkspaceActiveWindowChanged']
            ws = self._workspaces.get(change['workspace_id'])
            if ws:
                ws['active_window_id'] = change['active_window_id']
            if change['workspace_id'] != self._focused_space:
                return
        elif event.get('WorkspaceActivated', {}).get('focused') is True:
            self._focused_space = event['WorkspaceActivated']['id']
        elif 'WindowsChanged' in event:
            rows = event['WindowsChanged'].get('windows')
            require(isinstance(rows, list) and len(rows) <= 4096)
            updated = {}
            for row in rows:
                if isinstance(row, dict) and type(row.get('id')) is int and row['id'] >= 0:
                    updated[row['id']] = dict(row)
            self._niri_windows = updated
            self._niri_focused_id = next(
                (wid for wid, w in updated.items() if w.get('is_focused') is True), None)
            self._niri_focus_tracked = True
            if self.target and self.target[0] not in self._niri_windows:
                self.resolve()
            elif self.target:
                win = self._niri_windows[self.target[0]]
                if (win.get('app_id'), win.get('pid')) != tuple(self.target[1:3]):
                    self.resolve()
            return
        elif 'WindowOpenedOrChanged' in event:
            win = event['WindowOpenedOrChanged'].get('window')
            if isinstance(win, dict) and type(win.get('id')) is int and win['id'] >= 0:
                wid = win['id']
                if wid in self._niri_windows or len(self._niri_windows) < 4096:
                    self._niri_windows[wid] = dict(win)
                if win.get('is_focused') is True:
                    self._niri_focused_id = wid
                    self._niri_focus_tracked = True
                    for other_id, other in self._niri_windows.items():
                        if other_id != wid:
                            other['is_focused'] = False
                if self.target and self.target[0] == wid:
                    if (win.get('app_id'), win.get('pid')) != tuple(self.target[1:3]):
                        self.resolve()
            return
        elif 'WindowClosed' in event:
            wid = event['WindowClosed'].get('id')
            if type(wid) is int:
                self._niri_windows.pop(wid, None)
                if self._niri_focused_id == wid:
                    self._niri_focused_id = None
                if self.target and self.target[0] == wid:
                    self.resolve()
            return
        elif 'WindowFocusChanged' in event:
            wid = event['WindowFocusChanged'].get('id')
            if wid is None or type(wid) is int:
                self._niri_focused_id = wid
                self._niri_focus_tracked = True
                for win_id, win in self._niri_windows.items():
                    win['is_focused'] = (wid is not None and win_id == wid)
            return
        elif 'WindowFocusTimestampChanged' in event:
            return
        else:
            return
        ws = self._workspaces.get(self._focused_space)
        if ws is None:
            require(self._discovery is None)
            return
        self._workspace_rev = getattr(self, '_workspace_rev', 0) + 1
        self._workspace_observed_at = time.monotonic()
        self._workspace_sample = None
        self._workspace_sample_rev += 1
        self._cancel_workspace_sample_timer()
        empty = ws['active_window_id'] is None
        moved = self._discovery and (
            ws['id'] != self._discovery['workspaceId'] or
            ws['output'] != self._discovery['output'] or
            ws['active_window_id'] != self._discovery.get('niriWindowId', ws['active_window_id']))
        # A layer can keep the same foreign handle while the compositor
        # moves to another occupied workspace. Retire the previous binding.
        changed_target = self.target and self.target[0] != ws['active_window_id']
        if empty != self._empty_workspace or moved or changed_target:
            self._empty_workspace = empty
            self.resolve()
        elif self.status == 'Shield placement unavailable' and self._tracked_placement(self.target):
            self._schedule_resolve()
        self._emit_window_state()

    def _tracked_placement(self, target):
        ws = self._workspaces.get(self._focused_space)
        if (self._workspace_watch and target and ws and ws['active_window_id'] == target[0]
                and isinstance(ws['output'], str) and ws['output']):
            return ws['id'], ws['output']
        return None

    def _on_wayland_watch(self, _fd, _condition):
        if self.wayland:
            self.wayland.drain()
            self._publish_capabilities()
        return True

    def _on_focus_changed(self, app_id, title):
        if self._ready:
            self._workspace_sample_rev += 1
            self._workspace_sample = None
            snapshot = self._workspace_event_snapshot()
            self._empty_workspace = bool(snapshot and snapshot['active_window_id'] is None)
            self.resolve()
            self._refresh_workspace_sample()

    def _on_wayland_disconnected(self):
        # Resolve clears the Phase 6 generation, cancels discovery and retires
        # readers. Never keep a detached handle as an action target.
        self._cancel_probe_timer()
        self._workspace_sample_rev += 1
        self._workspace_sample = None
        self._cancel_workspace_sample_timer()
        self._empty_workspace = True
        self._variants.clear()
        self.last_evidence = None
        if self._ready:
            self.resolve()
            self._emit_window_state()

    def _on_windows_changed(self):
        self._workspace_sample_rev += 1
        self._workspace_sample = None
        GLib.idle_add(self._emit_window_state)
        self._refresh_workspace_sample()

    def _workspace_event_snapshot(self):
        if not getattr(self, '_workspace_watch', 0):
            return None
        return self._workspaces.get(self._focused_space)

    def _cancel_workspace_sample_timer(self):
        timer = getattr(self, '_workspace_sample_timer', 0)
        if timer:
            GLib.source_remove(timer)
            self._workspace_sample_timer = 0

    def _sample_provider(self):
        bridge = self.wayland
        if (not bridge or not bridge.has_toplevels() or self._workspace_event_snapshot() is not None):
            return None
        return getattr(bridge, 'workspace_provider', None)

    def _has_workspace_topology(self):
        bridge = self.wayland
        if bridge is None or not hasattr(bridge, 'workspace_topology'):
            return False
        topo = bridge.workspace_topology()
        return (topo is not None and topo.health.connected
                and topo.health.state is EvidenceState.KNOWN)

    def _on_workspace_topology(self, snapshot, delta):
        """React to committed ext-workspace-v1 topology updates and loss.

        Never infer window membership, emptiness, focused seat, PID, or shield
        placement from topology alone. Use transitions to invalidate obsolete
        permissions immediately (including silent switches while a launcher
        holds focus) and reduce redundant occupancy polling.
        """
        if not self._ready or self._stopping:
            return
        ws_stream = self._workspace_event_snapshot() is not None
        if delta.disconnected:
            self._workspace_sample_rev += 1
            self._workspace_sample = None
            if not ws_stream and (self.target is not None or self.revisions or self._discovery is not None):
                self.resolve()
            self._emit_window_state()
            return
        if delta.initial:
            # First committed snapshot suppresses periodic polling without
            # causing a duplicate startup resolve().
            if self._has_workspace_topology():
                self._cancel_workspace_sample_timer()
            return
        if delta.active_set_changed or delta.groups_changed or delta.outputs_changed:
            self._workspace_sample_rev += 1
            self._workspace_sample = None
            if ws_stream:
                # Ordered compositor stream handles active-window proof; cancel
                # cold discovery if its output vanished or group membership changed.
                if self._discovery is not None and (delta.outputs_changed or delta.groups_changed):
                    output_names = {o.name for o in snapshot.outputs if o.name}
                    if delta.outputs_changed and self._discovery.get('output') and self._discovery['output'] not in output_names:
                        self._cancel_discovery('output_removed')
                    elif delta.groups_changed:
                        disc_out = self._discovery.get('output')
                        in_any_group = any(
                            any(o.name == disc_out for o in g.outputs)
                            for g in snapshot.groups
                        ) if disc_out else False
                        if disc_out and not in_any_group:
                            self._cancel_discovery('workspace_group_changed')
                return
            # Without an ordered compositor stream, immediately invalidate
            # obsolete permissions even when a launcher holds keyboard focus
            # or when group membership changed with the same active set.
            self.resolve()
            self._refresh_workspace_sample()
            self._emit_window_state()

    def _on_toplevel_list(self, snapshot, delta):
        """Receive independent ext-foreign-toplevel-list-v1 snapshots.

        Enumeration alone never authorizes activation, PID proof, or window
        management, and never correlates against wlr handles by app_id/title.
        """
        if not self._ready or self._stopping:
            return
        if delta.disconnected:
            self._sway_associations = ()
            if not (self.wayland and self.wayland.has_toplevels()):
                self.last_evidence = None

    def _refresh_workspace_sample(self):
        # Phase 6's ordered workspace event stream wins when available.
        # Optional occupancy queries supplement other compositors without
        # replacing process/focus proof or touching the accessibility worker.
        if getattr(self, '_stopping', False) or not getattr(self, '_ready', False):
            return
        provider = self._sample_provider()
        if not provider:
            self._cancel_workspace_sample_timer()
            return
        win = self.wayland.focused_window()
        if win is not None and not win.activated and not self._has_workspace_topology():
            if not self._workspace_sample_timer:
                self._workspace_sample_timer = GLib.timeout_add(750, self._workspace_sample_tick)
        else:
            self._cancel_workspace_sample_timer()
        if self._workspace_sample_running:
            return
        self._workspace_sample_running = True
        rev = self._workspace_sample_rev
        bridge = self.wayland

        def work():
            try:
                result = query_workspace_desktop(provider)
            except Exception:
                result = None
            GLib.idle_add(self._workspace_sample_answered, bridge, provider, rev, result)

        threading.Thread(target=work, name='workspace-occupancy', daemon=True).start()

    def _workspace_sample_tick(self):
        win = self.wayland.focused_window() if self.wayland else None
        if not self._sample_provider() or win is None or win.activated:
            self._workspace_sample_timer = 0
            return False
        self._refresh_workspace_sample()
        return True

    def _workspace_sample_answered(self, bridge, provider, rev, result):
        self._workspace_sample_running = False
        if not self._ready or self._stopping:
            return False
        if self.wayland is not bridge or provider != self._sample_provider():
            self._refresh_workspace_sample()
            return False
        if rev != self._workspace_sample_rev:
            self._refresh_workspace_sample()
            return False
        self._workspace_sample = (provider, rev, result, time.monotonic())
        if type(result) is bool and result != self._empty_workspace:
            self._empty_workspace = result
            self.resolve()
        self._emit_window_state()
        return False

    def _emit_window_state(self):
        """Publish explicit occupancy reliability separately from window state."""
        if self.wayland is None:
            return False
        state = self.wayland.window_state()
        event = self._workspace_event_snapshot()
        sample = getattr(self, '_workspace_sample', None)
        if not self.wayland.has_toplevels():
            state, desktop, reliability = None, False, 'unsupported'
        elif event is not None:
            desktop, reliability = event['active_window_id'] is None, 'known'
        elif (sample is not None and sample[:2] == (self._sample_provider(), self._workspace_sample_rev)
              and type(sample[2]) is bool and time.monotonic() - sample[3] <= 10):
            desktop, reliability = sample[2], 'known'
        else:
            windows = tuple(self.wayland.toplevels.copy().values())
            desktop = not any(not w.minimized or w.activated for w in windows)
            reliability = 'stale' if sample else ('unknown' if self._sample_provider() else 'unsupported')
        if desktop and reliability == 'known':
            state = None
        occupancy = (desktop, reliability)
        if state != self._last_window_state or occupancy != getattr(self, '_last_desktop_state', None):
            self._last_window_state = dict(state) if state else None
            self._last_desktop_state = occupancy
            self.out.line({'type': 'window', 'state': self._last_window_state,
                           'desktop': desktop, 'desktopState': reliability})
        return False

    def _heartbeat(self):
        self.trace('heartbeat', registrar=self.registrar.owned)
        self.out.line({'type': 'ping', 't': int(time.time() * 1000)})
        return True

    # --------------------------------------------------------------- config

    def _config_path(self):
        return os.path.join(self.data_dir, 'config.json')

    def _load_config(self):
        try:
            stored = json.loads(private_state.read(self._config_path(), 16384))
            if isinstance(stored, dict):
                self.config.update({k: bool(stored[k]) for k in
                                    ('shortcutMenus', 'fallbackMenus', 'accessibleMenus')
                                    if k in stored})
        except (OSError, ValueError, RecursionError):
            pass

    def _save_config(self):
        try:
            private_state.replace(self._config_path(), json.dumps(self.config).encode())
        except OSError:
            pass

    # ------------------------------------------------------------- commands

    def queue_command(self, request):
        if self._stopping or not self._command_slots.acquire(blocking=False):
            return False

        def deliver():
            try:
                return self._run_command(request)
            finally:
                self._command_slots.release()
        try:
            GLib.idle_add(deliver)
        except Exception:
            self._command_slots.release()
            raise
        return True

    @staticmethod
    def _public_exporter(candidate):
        return {key: candidate[key] for key in ('id', 'kind', 'sender', 'menu_path')
                if key in candidate}

    def _discover_exporters(self, scan_id):
        try:
            result = supervisor.run(
                {'exporters': {}},
                lambda: not self._stopping and scan_id == self._exporter_scan_id,
                guard=lambda: not self._stopping and scan_id == self._exporter_scan_id,
            )
            candidates = result.get('candidates', [])
        except Exception:
            candidates = []
        GLib.idle_add(self._exporters_ready, scan_id, candidates)

    def _exporters_ready(self, scan_id, candidates):
        if self._stopping or scan_id != self._exporter_scan_id:
            return False
        valid = []
        if isinstance(candidates, list):
            for candidate in candidates[:64]:
                if (not isinstance(candidate, dict) or
                        candidate.get('kind') not in ('dbusmenu', 'gtk') or
                        not isinstance(candidate.get('id'), str) or
                        not isinstance(candidate.get('sender'), str) or
                        not isinstance(candidate.get('menu_path'), str)):
                    continue
                valid.append(candidate)
        self._exporter_candidates = {candidate['id']: candidate for candidate in valid}
        self.out.line({'type': 'exporters', 'scan': scan_id,
                       'candidates': [self._public_exporter(c) for c in valid],
                       'done': True})
        return False

    def _validate_exporter(self, scan_id, selection_id, candidate):
        try:
            result = supervisor.run(
                {'validateExporter': candidate},
                lambda: not self._stopping
                and scan_id == self._exporter_scan_id
                and selection_id == self._exporter_selection_id,
                guard=lambda: not self._stopping
                and scan_id == self._exporter_scan_id
                and selection_id == self._exporter_selection_id,
            )
            candidate = result.get('candidate')
        except Exception:
            candidate = None
        GLib.idle_add(self._exporter_selected, scan_id, selection_id, candidate)

    def _exporter_selected(self, scan_id, selection_id, candidate):
        if (self._stopping or scan_id != self._exporter_scan_id
                or selection_id != self._exporter_selection_id or not candidate
                or self._exporter_candidates.get(candidate.get('id')) != candidate):
            return False
        if not self._install_manual_exporter(candidate):
            self.out.line({'type': 'exporter-selection', 'ok': False})
            return False
        self.out.line({'type': 'exporter-selection', 'ok': True})
        return False

    def _install_manual_exporter(self, candidate):
        try:
            require(not self.mapping, 'explicit_mapping')
            sender = candidate.get('sender')
            pid = candidate.get('pid')
            started = candidate.get('start_time')
            require(isinstance(sender, str) and sender.startswith(':')
                    and type(pid) is int and isinstance(started, str)
                    and started.isdecimal(), 'exporter_changed')
            require(self.registrar._sender_pid(sender, fresh=True) == pid
                    and compatibility._start_time(pid) == started, 'exporter_changed')
            if candidate['kind'] == 'dbusmenu':
                reader = DbusMenuReader(self.session, sender, candidate['menu_path'],
                                        on_changed=self._reader_changed)
            else:
                reader = GtkMenuReader(
                    self.session, sender, candidate['app_path'], None,
                    candidate['menu_path'], None, on_changed=self._reader_changed,
                )
            reader.start()
            reader.refresh()
            require(not reader.empty(), 'empty_exporter')
            require(self.registrar._sender_pid(sender, fresh=True) == pid
                    and compatibility._start_time(pid) == started, 'exporter_changed')
        except Exception:
            if 'reader' in locals():
                reader.stop()
            return False

        self._cancel_probe_timer()
        self._exporter_selection_id += 1
        if self.pending is not None:
            self.pending.cancel()
        if self.reader is not None:
            self.reader.stop()
        self.generation += 1
        self.revisions.clear()
        self.last_snapshot = None
        self.reader = reader
        self._manual_exporter = dict(candidate)
        self.native_source = candidate['kind']
        self.source_name = candidate['kind']
        self.last_tree = self.tree_payload(reader)
        self.status = 'Manual native exporter'
        self._publish_capabilities()
        self.emit_current()
        return True

    def _clear_manual_exporter(self):
        self._exporter_selection_id += 1
        if self._manual_exporter is not None:
            if self.reader is not None:
                self.reader.stop()
                self.reader = None
            self._manual_exporter = None
            self.last_tree = []
            self.last_snapshot = None
            self.revisions.clear()
            self.source_name = 'none'
            self.status = ''
            self.emit_current()
            self._publish_capabilities()

    def _run_command(self, request):
        self._reported_request = None
        if not getattr(self, '_ready', True):
            ok = False
        else:
            ok = False
            try:
                ok = bool(self.handle_command(request))
            except Exception as exc:      # never die from a bad command
                self.log('command error')
        request_id = request.get('requestId')
        reported = self._reported_request
        self._reported_request = None
        # Successful scheduling is not a completed activation. The delayed
        # dispatcher or accessibility worker reports the actual outcome.
        # Synchronous manual-exporter failures also emit their own error.
        deferred = ok and (
            (request.get('cmd') == 'activate' and self._manual_exporter is None)
            or (request.get('cmd') == 'window' and request.get('action') != 'unminimize_all')
        )
        if request_id is not None and not deferred and reported != str(request_id):
            self.out.line({
                'type': 'command-result',
                'id': str(request_id),
                'label': 'Menu action',
                'ok': ok,
            })
        return False

    def handle_command(self, request):
        cmd = request.get('cmd')
        if cmd == 'debug':
            self.debug = request.get('enabled') is True
            try:
                if self.debug:
                    private_state.replace(self.debug_flag, b'')
                else:
                    private_state.remove(self.debug_flag)
            except OSError as exc:
                self.out.line(dict(type='diagnostic', error='debug_flag', errno=exc.errno))
            self.trace('debug_started', socket=bool(os.getenv('NIRI_SOCKET')),
                       niri_cli=bool(shutil.which('niri')),
                       hyprland=bool(os.getenv('HYPRLAND_INSTANCE_SIGNATURE')),
                       sway=bool(os.getenv('SWAYSOCK')),
                       wtype=self.keyer.available(), accessible=self.config['accessibleMenus'])
            return True
        if cmd == 'layout':
            self.trace('layout', **{k:request[k] for k in ('budget','used','visible','overflow','vertical')
                                    if type(request.get(k)) in (int,float,bool)})
            return True
        if cmd == 'activate':
            if self.source_name == 'fallback' and request.get('key') in (
                    'Session  »  Suspend', 'Session  »  Restart', 'Session  »  Shut Down'):
                if request.get('confirmed') is not True:
                    return False
            if request.get('hud') is True:
                wid = request.get('windowId')
                if (type(wid) is not int or self.wayland is None or
                        self.wayland.focused_wid != wid or
                        not self._same_window(self.window, self.wayland.focused_window())):
                    return False
                if self.source_name == 'fallback' and request.get('key') in (
                        'Session  »  Suspend', 'Session  »  Restart', 'Session  »  Shut Down'):
                    return False
            revision = request.get('id')
            if not self.revisions:
                self.trace('no_published_menu')
                return False
            if type(revision) is float and revision.is_integer():
                revision = int(revision)
            self.trace('received', requested=revision if type(revision) is int else -1)
            if not isinstance(request.get('key'), str) or type(revision) is not int:
                self.trace('invalid_request')
                return False
            reason = self._revision_error(revision, request.get('key'))
            if reason:
                self.trace(reason)
                return False
        if cmd in ('cancelDiscovery', 'shieldReady'):
            requested_gen = request.get('generation')
            active = self._discovery
            if active is None:
                return False
            if type(requested_gen) is not int or requested_gen != active['generation']:
                return False
            if cmd == 'shieldReady':
                if active.get('started') or request.get('output') != active['output']:
                    return False
                try:
                    self.pending = self.worker.submit(self._access, requested_gen, self.target,
                                                      active['cache'], None)
                except RuntimeError:
                    self._access_done(requested_gen, active['cache'], 'Discovery failed', None)
                    return False
                active['started'] = True
                return True
            self._cancel_discovery('Cancelled')
            return True
        if cmd in ('retryMenu', 'clearMenu', 'window', 'session', 'readMenu',
                   'discoverExporters', 'selectExporter', 'clearExporter',
                   'assessCompatibility', 'activateRuntimeA11y',
                   'applyCompatibility', 'restoreCompatibility'):
            # The panel's Close Window row carries the published revision as
            # "id"; the bar's direct controls carry it as "menuId" only.
            # Either field must name the live revision, and a field that is
            # present is never ignored, so one current value cannot vouch
            # for a stale or malformed sibling.
            revisions = [request[field] for field in (('id', 'menuId') if cmd == 'window' else ('id',))
                        if field in request]
            if not revisions or any(type(value) is not int or value != self.out.tree_seq for value in revisions):
                return False
        if cmd == 'assessCompatibility':
            context = self._capture_compatibility_context()
            if context is None:
                self.out.line({'type': 'compatibility-result', 'ok': False,
                               'error': 'stale_request'})
                return False
            self._compat_context = None
            self._compat_state = None
            token, target, revision, evidence = context
            has_native = self.source_name in ('dbusmenu', 'gtk')
            has_menu = bool(self.last_tree) and self.source_name in (
                'dbusmenu', 'gtk', 'atspi')
            def _run_assess():
                if not self._compatibility_current(context):
                    return
                result = compat_setup.assess_compatibility(
                    self.data_dir, target, has_native_menu=has_native,
                    has_menu=has_menu, session_bus=self.session)
                GLib.idle_add(self._emit_compatibility, context, result)
            try:
                self.worker.submit(_run_assess)
            except RuntimeError:
                return False
            return True
        if cmd in ('activateRuntimeA11y', 'applyCompatibility', 'restoreCompatibility'):
            if request.get('confirmed') is not True:
                return False
            context = self._compat_context
            if context is None or not self._compatibility_current(context):
                return False
            token, target, revision, evidence = context
            if request.get('id') != revision:
                return False
            state = self._compat_state or {}
            if (cmd == 'activateRuntimeA11y' and not state.get('runtimeActivatable')
                    or cmd == 'applyCompatibility' and not state.get('setupSupported')
                    or cmd == 'restoreCompatibility' and not state.get('setupApplied')):
                return False
            # Consume approval. A retry must acquire a fresh assessment.
            self._compat_context = None
            self._compat_state = None
            def _authorized():
                if not self._compatibility_current(context):
                    return False
                try:
                    self._guard(token, target)
                    return self._compatibility_current(context)
                except Exception:
                    return False
            def _run_setup():
                if not _authorized():
                    res = {'ok': False, 'error': 'stale_request'}
                elif cmd == 'activateRuntimeA11y':
                    res = compat_setup.try_runtime_a11y_activation(
                        self.session, authorize=_authorized)
                elif cmd == 'applyCompatibility':
                    res = compat_setup.apply_setup(
                        self.data_dir, target, authorize=_authorized,
                        session_bus=self.session)
                else:
                    res = compat_setup.restore_setup(
                        self.data_dir, target, authorize=_authorized)
                def _done():
                    if (token == self.generation and target == self.target
                            and revision == self.out.tree_seq):
                        self._compat_cache.pop(tuple(target), None)
                        self.out.line({'type': 'compatibility-result', **res})
                        self.out.line({'type': 'compatibility', 'data': {
                            'appId': target[1], 'menuId': revision,
                            'status': 'unknown', 'reason': 'Retry compatibility check'}})
                        if res.get('ok'):
                            self._schedule_resolve()
                    return False
                GLib.idle_add(_done)
            try:
                self.worker.submit(_run_setup)
            except RuntimeError:
                return False
            return True
        if cmd == 'discoverExporters':
            self._exporter_scan_id += 1
            scan_id = self._exporter_scan_id
            self._exporter_selection_id += 1
            self._exporter_candidates = {}
            self.out.line({'type': 'exporters', 'scan': scan_id,
                           'candidates': [], 'done': False})
            try:
                self._exporter_pending = self.worker.submit(self._discover_exporters, scan_id)
            except RuntimeError:
                self.out.line({'type': 'exporters', 'scan': scan_id,
                               'candidates': [], 'done': True})
                return False
            return True
        elif cmd == 'selectExporter':
            scan_id, exporter_id = request.get('scan'), request.get('exporter')
            candidate = (self._exporter_candidates.get(exporter_id)
                         if type(scan_id) is int and scan_id == self._exporter_scan_id
                         and isinstance(exporter_id, str) else None)
            if candidate is None:
                return False
            self._exporter_selection_id += 1
            selection_id = self._exporter_selection_id
            try:
                self._exporter_pending = self.worker.submit(
                    self._validate_exporter, scan_id, selection_id, dict(candidate))
            except RuntimeError:
                return False
            return True
        elif cmd == 'clearExporter':
            if self._manual_exporter is None:
                return False
            self._clear_manual_exporter()
            self.resolve()
            return True
        if cmd in ('retryMenu', 'clearMenu') and self.app_id:
            cache = self._cache()
            self._variants.clear()
            if cmd == 'retryMenu':
                self._ipc_retries.pop(self.app_id, None)
                private_state.remove(cache.path)
            else:
                cache.write('Cleared')
            self.resolve()
            return True
        elif cmd == 'readMenu' and self.source_name == 'atspi':
            self._read_states(True)
            return True
        elif cmd == 'activate':
            return self.activate(request.get('key', ''),
                                 request.get('requestId'),
                                 request.get('label'))
        elif cmd == 'config':
            for key in ('shortcutMenus', 'fallbackMenus', 'accessibleMenus'):
                if key in request:
                    self.config[key] = bool(request[key])
            self._save_config()
            self.resolve()
            return True
        elif cmd == 'refresh':
            self.last_snapshot = None
            self.emit_current()
            return True
        elif cmd == 'reloadShortcuts':
            self.store.reload()
            self.resolve()
            return True
        elif cmd == 'window':
            # Direct bar controls are additionally bound to the published revision.
            direct_revision = request.get('menuId') if 'menuId' in request else None
            if 'menuId' in request and (type(direct_revision) is not int or
                                       direct_revision != self.out.tree_seq):
                return False
            if self.wayland is None or not self.wayland.has_toplevels():
                return False
            action = request.get('action', '')
            if action == 'quit':
                return False
            if action == 'unminimize_all':
                return bool(self.wayland.window_action(action))
            window = self.window
            if (window is None or window is not self.wayland.focused_window()
                    or request.get('windowId') != window.wid):
                return False
            token = self.generation
            target = self.target

            request_id = request.get('requestId')

            def emit_result(success):
                if request_id is not None:
                    self.out.line({
                        'type': 'command-result',
                        'id': str(request_id),
                        'label': 'Menu action',
                        'ok': bool(success),
                    })

            def restored(remaining):
                if token != self.generation or window is not self.window:
                    emit_result(False)
                    return False
                try:
                    if direct_revision is not None:
                        require(direct_revision == self.out.tree_seq, 'stale_menu')
                    self._guard(token, target)
                    self._authorize_reconciled(OperationKind.WINDOW_MANAGEMENT, action)
                    if action in ('minimize', 'maximize'):
                        require(self.wayland.window_action(action, expected=window), 'window_changed')
                    else:
                        require(self.wayland.window_action(action, pinned=window), 'window_action_failed')
                except (Refused, OSError, ValueError, subprocess.SubprocessError) as exc:
                    if remaining and str(exc) in ('inactive', 'No focused application', 'probe_pending', 'ipc_unavailable'):
                        GLib.timeout_add(50, restored, remaining - 1)
                    else:
                        emit_result(False)
                    return False
                except Exception:
                    emit_result(False)
                    return False
                emit_result(True)
                return False

            GLib.timeout_add(80, restored, 20)
            return True
        elif cmd == 'session':
            action = request.get('action', '')
            if action != 'lock' and request.get('confirmed') is not True:
                return False
            return bool(self.fallback and self.fallback.execute('session', action))
        elif cmd == 'ping':
            self.out.line({'type': 'pong'})
            return True
        else:
            self.log('unknown command')
            return False

    # -------------------------------------------------------------- resolve

    def _emit_discovery(self, state, meta, stage='', detail='', current=None, total=None, reason=''):
        payload = {
            'type': 'discovery',
            'state': state,
            'generation': meta['generation'],
            'app': meta['app'],
            'appName': meta['appName'],
            'windowId': meta.get('windowId'),
            'workspaceId': meta.get('workspaceId'),
            'output': meta.get('output', ''),
            'stage': stage,
            'detail': detail,
            'reason': reason,
        }
        if type(current) is int and type(total) is int and total > 0:
            payload['current'] = current
            payload['total'] = total
        self.out.line(payload)

    def _cancel_discovery(self, reason='Cancelled'):
        active = self._discovery
        if active is None:
            return
        self._discovery = None
        self.generation += 1
        if self.pending is not None:
            self.pending.cancel()
        self.access_busy = False
        if active.get('app') and reason == 'Cancelled':
            try:
                Cache(self.data_dir, active['app']).write('Cancelled')
            except Exception:
                pass
        self._emit_discovery('cancelled', active, stage='cancelled',
                             detail='Discovery cancelled', reason=reason)
        if reason == 'Cancelled':
            self.status = 'Cancelled'
            self.emit_current()

    def _cancel_probe_timer(self):
        timer = getattr(self, '_probe_timer', 0)
        if timer:
            GLib.source_remove(timer)
            self._probe_timer = 0
        self._probe_token = None

    def _adaptive_probe_delay(self, now=None):
        """Scale probe delay up during rapid focus bursts while keeping
        isolated focus switches at PROBE_COALESCE_MS (35 ms).

        Authorization revocation is ALWAYS synchronous inside resolve() and
        never delayed by this scheduler.
        """
        current = time.monotonic() if now is None else float(now)
        cutoff = current - ADAPTIVE_WINDOW_SEC
        recent = self._resolve_times
        while recent and recent[0] < cutoff:
            recent.popleft()
        recent.append(current)
        count = len(recent)
        if count <= 2:
            return PROBE_COALESCE_MS
        if count <= 4:
            return PROBE_MODERATE_COALESCE_MS
        return PROBE_BURST_COALESCE_MS

    def _schedule_probe(self, token, app_id, tracked, delay_ms=None):
        self._cancel_probe_timer()
        self._probe_token = token
        wait_ms = PROBE_COALESCE_MS if delay_ms is None else int(delay_ms)
        self._probe_timer = GLib.timeout_add(
            wait_ms, self._launch_probe, token, app_id, tracked)

    def _launch_probe(self, token, app_id, tracked):
        self._probe_timer = 0
        if (token != self.generation or self._stopping
                or self._probe_token != token or self._resolve_id):
            return False
        self._probe_token = None
        self._departed = set()
        self.pending = self.worker.submit(
            self._probe, token, app_id, self.registrar.snapshot(), tracked)
        return False

    def evidence_snapshot(self, now=None):
        """Return the current reconciled immutable EvidenceSnapshot.

        Preserves original observation timestamps and never marks adapter
        health KNOWN solely because previously collected target data exists.
        """
        bridge = self.wayland
        if bridge is not None and hasattr(bridge, 'evidence_snapshot'):
            proto = bridge.evidence_snapshot(now=now)
        else:
            proto = EvidenceSnapshot.unknown(NONE_PROVIDER, epoch=0, revision=0, timestamp=0.0)

        ws_event = self._workspace_event_snapshot()
        sample = getattr(self, '_workspace_sample', None)
        adapter_name = self._sample_provider() if bridge is not None else None
        has_adapter = bool(ws_event is not None or self.target or sample is not None)
        if not has_adapter:
            return proto

        live_stream = bool(ws_event is not None and getattr(self, '_workspace_watch', 0)
                           and getattr(self, '_workspace_since', None) is not None)
        a_name = 'niri' if ws_event is not None else (adapter_name or 'adapter')
        a_provider = ProviderId(a_name, 'compositor-adapter', 1)
        a_epoch = getattr(self, '_workspace_epoch', 1)
        a_rev = getattr(self, '_workspace_rev', 0)
        a_caps = set()

        target_ts = float(getattr(self, '_target_observed_at', 0.0) or 0.0)
        ws_ts = float(getattr(self, '_workspace_observed_at', 0.0) or 0.0)
        sample_ts = float(sample[3]) if (sample is not None and len(sample) >= 4) else 0.0
        now_ts = time.monotonic() if now is None else float(now)

        if self.target and len(self.target) == 4 and self.target[3]:
            a_caps.add(Capability.PROCESS_IDENTITY)
            pid_ev = ProcessIdentityEvidence(
                EvidenceState.KNOWN if target_ts > 0 else EvidenceState.STALE,
                a_provider, a_epoch, a_rev, target_ts,
                window_id=self.target[0], app_id=self.target[1],
                pid=self.target[2], start_time=self.target[3],
                reason='' if target_ts > 0 else 'missing_observation_timestamp',
            )
        else:
            pid_ev = ProcessIdentityEvidence(
                EvidenceState.UNKNOWN, a_provider, a_epoch, a_rev, target_ts,
                reason='process_identity_unavailable',
            )

        if live_stream:
            a_caps.update((Capability.WORKSPACE_OCCUPANCY, Capability.WORKSPACE_EVENTS))
            occ_ev = WorkspaceOccupancyEvidence(
                EvidenceState.KNOWN if ws_ts > 0 else EvidenceState.STALE,
                a_provider, a_epoch, a_rev, ws_ts,
                empty=ws_event['active_window_id'] is None,
                workspace_id=ws_event.get('id'),
                output=ws_event.get('output') or None,
                reason='' if ws_ts > 0 else 'missing_observation_timestamp',
            )
            placement_tuple = self._tracked_placement(self.target)
            if placement_tuple and self.target and len(self.target) == 4:
                a_caps.add(Capability.OUTPUT_PLACEMENT)
                plc_ev = OutputPlacementEvidence(
                    EvidenceState.KNOWN if (ws_ts > 0 and target_ts > 0) else EvidenceState.STALE,
                    a_provider, a_epoch, a_rev, min(ws_ts, target_ts) if (ws_ts > 0 and target_ts > 0) else 0.0,
                    workspace_id=placement_tuple[0], output=placement_tuple[1],
                    window_id=self.target[0],
                    pid=self.target[2],
                    start_time=self.target[3],
                    app_id=self.target[1],
                )
            else:
                plc_ev = OutputPlacementEvidence(
                    EvidenceState.UNKNOWN, a_provider, a_epoch, a_rev, ws_ts,
                    reason='placement_unavailable',
                )
        elif (sample is not None and sample[:2] == (adapter_name, self._workspace_sample_rev)
              and type(sample[2]) is bool and sample_ts > 0 and now_ts - sample_ts <= 10):
            a_caps.add(Capability.WORKSPACE_OCCUPANCY)
            occ_ev = WorkspaceOccupancyEvidence(
                EvidenceState.KNOWN, a_provider, a_epoch, a_rev, sample_ts,
                empty=sample[2],
            )
            plc_ev = OutputPlacementEvidence(
                EvidenceState.UNSUPPORTED, a_provider, a_epoch, a_rev, sample_ts,
                reason='placement_unavailable',
            )
        else:
            occ_ev = WorkspaceOccupancyEvidence(
                EvidenceState.STALE if sample else EvidenceState.UNKNOWN,
                a_provider, a_epoch, a_rev, sample_ts or ws_ts,
                reason='stale_occupancy' if sample else 'occupancy_unknown',
            )
            plc_ev = OutputPlacementEvidence(
                EvidenceState.UNSUPPORTED, a_provider, a_epoch, a_rev, ws_ts,
                reason='placement_unavailable',
            )

        if live_stream:
            a_caps.add(Capability.CONNECTION_HEALTH)
            adap_health = ConnectionHealth(a_provider, a_epoch, a_rev, True, EvidenceState.KNOWN, ws_ts)
            adap_ts = ws_ts
        else:
            # Do NOT mark adapter health KNOWN merely because cached target
            # or polled sample data exists without an active stream.
            adap_health = ConnectionHealth(
                a_provider, a_epoch, a_rev, False, EvidenceState.UNKNOWN,
                target_ts or sample_ts,
                reason='polled_sample_only' if sample is not None else 'no_live_adapter_stream',
            )
            adap_ts = target_ts or sample_ts

        adap = EvidenceSnapshot(
            provider=a_provider,
            epoch=a_epoch,
            revision=a_rev,
            timestamp=adap_ts,
            seat=None,
            serial=None,
            capabilities=frozenset(a_caps),
            health=adap_health,
            active_window=ActiveWindowEvidence(EvidenceState.UNKNOWN, a_provider, a_epoch, a_rev, adap_ts),
            process_identity=pid_ev,
            workspace_occupancy=occ_ev,
            output_placement=plc_ev,
            window_management=WindowManagementEvidence(EvidenceState.UNSUPPORTED, a_provider, a_epoch, a_rev, adap_ts),
            source_health=((a_provider.name, a_epoch, adap_health),),
        )
        binding = self._hyprland_wlr_binding(adapter_name=a_name, now=now)
        return reconcile_evidence(proto, adap, binding=binding, now=now)

    def _hyprland_wlr_binding(self, adapter_name=None, now=None):
        """Construct a trustworthy WLR <-> Hyprland IPC binding ONLY from
        a live, non-conflicted hyprland-toplevel-mapping-v1 64-bit address."""
        bridge = self.wayland
        if bridge is None or not hasattr(bridge, 'hyprland_mappings'):
            return None
        a_name = adapter_name or getattr(bridge, 'workspace_provider', None)
        if a_name != 'hyprland':
            return None
        if not self.window or not self.target or len(self.target) != 4 or not self.target[3]:
            return None
        win_life = getattr(self.window, 'lifetime', None)
        if not isinstance(win_life, ObjectLifetime):
            return None
        snap = bridge.hyprland_mappings()
        if (snap is None or not getattr(snap, 'connected', False)
                or getattr(snap, 'state', None) is not EvidenceState.KNOWN
                or getattr(snap, 'conflicted_count', 0) > 0):
            return None
        rec = snap.by_lifetime(win_life)
        if rec is None or not snap.is_fresh(rec, now=now):
            return None
        if type(self.target[0]) is not int or rec.address != self.target[0] or rec.address <= 0:
            return None
        binding = IdentityBinding(
            protocol_lifetime=win_life,
            adapter_provider='hyprland',
            adapter_epoch=getattr(self, '_workspace_epoch', 1),
            adapter_window_id=rec.address,
            pid=self.target[2],
            start_time=self.target[3],
            method='hyprland_toplevel_mapping_v1',
        )
        return binding if binding.is_trustworthy() else None

    def _niri_ext_associations(self, now=None):
        """Return exact ext-foreign-toplevel <-> Niri EventStream associations.

        Uses the ordered Niri EventStream (zero polling IPC). Never claims an
        ext handle identifies a WLR handle.
        """
        bridge = self.wayland
        if (bridge is None or not hasattr(bridge, 'toplevel_list')
                or not getattr(self, '_workspace_watch', 0)
                or getattr(self, '_workspace_since', None) is None
                or not self._niri_windows):
            return ()
        return niri_toplevel_associations(
            bridge.toplevel_list(),
            list(self._niri_windows.values()),
            adapter_epoch=getattr(self, '_workspace_epoch', 1),
            now=now,
        )

    def _verified_ext_binding(self, target=None, now=None):
        tgt = self.target if target is None else target
        if not tgt or len(tgt) != 4 or not tgt[3]:
            return None
        for assoc in self._niri_ext_associations(now=now):
            if (assoc.adapter_window_id == tgt[0]
                    and assoc.pid == tgt[2]
                    and (not assoc.app_id or assoc.app_id == tgt[1])):
                return assoc.to_identity_binding(tgt[3])
        return None

    def _refresh_sway_associations(self, tree, now=None):
        """Extract exact Sway foreign_toplevel_identifier associations from a
        GET_TREE snapshot already fetched on demand. Never polls periodically."""
        bridge = self.wayland
        if bridge is None or not hasattr(bridge, 'toplevel_list'):
            self._sway_associations = ()
            return ()
        self._sway_associations = sway_toplevel_associations(
            bridge.toplevel_list(),
            tree,
            adapter_epoch=getattr(self, '_workspace_epoch', 1),
            now=now,
        )
        return self._sway_associations

    def _sway_ext_binding(self, target=None):
        tgt = self.target if target is None else target
        if not tgt or len(tgt) != 4 or not tgt[3] or not self._sway_associations:
            return None
        for assoc in self._sway_associations:
            if (assoc.adapter_window_id == tgt[0]
                    and assoc.pid == tgt[2]
                    and (not assoc.app_id or assoc.app_id == tgt[1])):
                return assoc.to_identity_binding(tgt[3])
        return None

    def reconciled_view(self, now=None):
        """Return the unified immutable ReconciledProviderView across all sources."""
        bridge = self.wayland
        wlr = self.evidence_snapshot(now=now)
        tl = bridge.toplevel_list() if (bridge is not None and hasattr(bridge, 'toplevel_list')) else None
        ws = bridge.workspace_topology() if (bridge is not None and hasattr(bridge, 'workspace_topology')) else None
        assocs = self._niri_ext_associations(now=now) or self._sway_associations
        ext_binding = (self._verified_ext_binding(now=now)
                       or self._hyprland_wlr_binding(now=now)
                       or self._sway_ext_binding())
        return reconcile_all(
            wlr, toplevel_list=tl, workspace_topology=ws,
            toplevel_associations=assocs, verified_binding=ext_binding, now=now,
        )

    def _authorize_reconciled(self, operation, action=None):
        """Capability- and lifetime-based reconciled authorization check.

        Requires no specific compositor name or WLR provider branding. Never
        weakens or replaces live _guard() verification.
        """
        bridge = self.wayland
        require(bridge is not None and hasattr(bridge, 'evidence_snapshot'), 'provider_disconnected')
        snap = bridge.evidence_snapshot()
        require(isinstance(snap, EvidenceSnapshot) and snap.health.connected
                and snap.health.state is EvidenceState.KNOWN, 'provider_disconnected')
        require(self._same_window(self.window, bridge.focused_window()), 'window_changed')
        win_life = getattr(self.window, 'lifetime', None)
        if win_life is not None:
            require(isinstance(win_life, ObjectLifetime) and win_life.epoch == snap.epoch,
                    'handle_changed')
        require(Capability.ACTIVE_WINDOW in snap.capabilities, 'unsupported_provider')
        if action is not None:
            require(Capability.WINDOW_MANAGEMENT in snap.capabilities
                    and action in snap.window_management.supported_actions, 'unsupported_action')
        # A native menu popup may deactivate the retained handle. Only the
        # independent process check in _guard permits that specific exception.
        if (operation in (OperationKind.NATIVE_DBUSMENU, OperationKind.GTK_ACTION)
                and snap.active_window.reason == 'inactive' and self.target
                and self.source_name in ('dbusmenu', 'gtk')):
            require(snap.is_fresh() and snap.active_window.lifetime is not None
                    and win_life is not None
                    and win_life.matches(snap.active_window.lifetime), 'handle_changed')
            return
        perm = authorize_operation(
            operation,
            snap,
            expected_lifetime=win_life,
        )
        require(perm.allowed, perm.reason or 'unauthorized')

    def _capture_compatibility_context(self):
        target = self.target
        if (not target or len(target) != 4 or not target[3]
                or self.wayland is None or self._manual_exporter is not None):
            return None
        try:
            evidence = self.wayland.evidence_snapshot()
            context = (self.generation, target, self.out.tree_seq, evidence)
            return context if self._compatibility_current(context) else None
        except Exception:
            return None

    def _compatibility_current(self, context):
        """Bind approval to the published menu and live protocol revision."""
        token, target, revision, evidence = context
        try:
            return bool(
                not self._stopping and not self._resolve_id
                and not self._empty_workspace and self._manual_exporter is None
                and token == self.generation and target == self.target
                and revision == self.out.tree_seq
                and self.wayland is not None
                and self._same_window(self.window, self.wayland.focused_window())
                and evidence.live_revision is not None and evidence.is_fresh()
                and compatibility._start_time(target[2]) == target[3])
        except Exception:
            return False

    def _emit_compatibility(self, context, data):
        if self._compatibility_current(context):
            data = dict(data, menuId=context[2])
            self._compat_state = data
            self._compat_context = context
            self.out.line({'type': 'compatibility', 'data': data})
        return False

    def resolve(self):
        retained_exporter = self._manual_exporter
        self._cancel_probe_timer()
        self._stop_events()
        self._event_failures = 0
        empty = self._empty_workspace
        if self._discovery is not None:
            self._cancel_discovery('window_changed')
        self.generation += 1
        self.trace('resolve', registrations=len(self.registrar.registrations))
        self.revisions.clear()
        if self.pending is not None:
            self.pending.cancel()
        self.access_busy = False
        self.last_snapshot = None
        self.last_evidence = None
        token = self.generation
        if self.reader:
            self.reader.stop()
        self.reader = None
        self.target = None
        self._target_observed_at = 0.0
        self._sway_associations = ()
        self._compat_state = None
        self._compat_context = None
        self.status = ''
        self.window = self.wayland.focused_window() if self.wayland and not empty else None
        self.app_id, self.app_title = ((self.window.app_id, self.window.title)
                                       if self.window else (None, None))
        self.app_name = self._display_app_name(self.app_id)
        self.mapping = (self.store.match(self._shortcut_identifiers())
                        if self.app_id and self.config['shortcutMenus'] else None)
        if self._ready:
            self._publish_capabilities()
        self.resolve_fallthrough(pending=True)
        if retained_exporter and self._install_manual_exporter(retained_exporter):
            return False
        if retained_exporter:
            self._clear_manual_exporter()
            self.resolve_fallthrough(pending=True)
        self._departed = None
        tracked = bool(self.wayland and self.wayland.has_toplevels())
        if self.app_id or (not tracked and not self._wayland_ready_epoch):
            # Invalidate permissions immediately above; adaptively coalesce only
            # the expensive native/compositor probe across rapid focus changes.
            self._schedule_probe(token, self.app_id, tracked,
                                 delay_ms=self._adaptive_probe_delay())
        return False

    def _probe(self, token, app, snapshot, tracked):
        if token != self.generation:
            return
        target = match = gtk = None
        try:
            for attempt in range(6):
                if token != self.generation:
                    return
                try:
                    target = focus()
                    break
                except Refused:
                    if attempt == 5:
                        raise
                    time.sleep(.05)
                except (OSError, subprocess.SubprocessError, ValueError) as exc:
                    self.trace('probe_ipc_failed', error=type(exc).__name__)
                    break
            if token != self.generation or self._resolve_id:
                return
            require(not target or target[1] == app, 'probe_app_changed')
            GLib.idle_add(self._bind_focus, token, target)
            pid = target[2] if target else None
            if pid and comm(pid).startswith('xwayland-satell'):
                pid = None
            result = supervisor.run(dict(native=dict(app=app, pid=pid, tracked=tracked,
                                                     snapshot=snapshot)),
                                    lambda: token == self.generation and not self._resolve_id)
            match, gtk = result['match'], result['gtk']
            GLib.idle_add(self._cache_probe, token, result['caches'])
        except supervisor.WorkerError as exc:
            self.trace('probe_failed')
        except Exception as exc:
            if token != self.generation:
                return
            self.trace('probe_failed', error=type(exc).__name__)
            match = gtk = None
        GLib.idle_add(self._finish_probe, token, target, match, gtk)

    def _bind_focus(self, token, target):
        if token == self.generation and target and target[1] == self.app_id:
            self.target = target
            self._target_observed_at = time.monotonic()
        return False

    def _cache_probe(self, token, caches):
        if token == self.generation:
            self.registrar.restore_caches(caches)
            # A snapshot can predate NameOwnerChanged, including the helper's
            # own exit. Never resurrect its PID, negative or positive hits.
            for name in self._departed or ():
                self.registrar.registrations_died(name)
        return False

    def _finish_probe(self, token, target, match, gtk):
        if token != self.generation or self._resolve_id:
            return False
        departed, self._departed = self._departed or (), None
        if match and match[0] in departed:
            match = None
        if gtk and gtk['bus_name'] in departed:
            gtk = None
        self.trace('probe_complete', compositor_pid=bool(target), registered_or_exported=bool(match), gtk=bool(gtk))
        self.target = target
        self._target_observed_at = time.monotonic() if target else 0.0
        if target and target[1] != self.app_id:
            self.target = None
            self._target_observed_at = 0.0
            return self.resolve_fallthrough()
        # Without compositor proof allow read-only layouts, never lazy
        # Event(opened) traffic. Prefer configured mappings in this case.
        if not target and (self.mapping or gtk or self.window):
            return self.resolve_fallthrough()
        if target and (match or gtk):
            try:
                require(compatibility._start_time(target[2]) == target[3], 'process_changed')
                self._verify_owner(match[0] if match else gtk['bus_name'])
            except (Refused, OSError, dbus.exceptions.DBusException):
                return self.resolve_fallthrough()
        reader = None
        if match:
            reader = DbusMenuReader(self.session, *match, on_changed=self._reader_changed)
        elif gtk:
            reader = GtkMenuReader(self.session, **gtk, on_changed=self._reader_changed)
        if reader:
            if match:
                reader.allow_lazy = bool(target)
                pin = self.window

                def still_bound():
                    return (not self._resolve_id and self.reader is reader
                            and pin is not None and self._same_window(pin, self.window)
                            and self._same_window(pin, self.wayland.focused_window())
                            and self.target == target)

                reader.lazy_guard = still_bound
            self.reader = reader
            self.native_source = 'dbusmenu' if match else 'gtk'
            try:
                reader.start()
                reader.refresh()
                if not target:
                    # A read-only probe can detect a registrar at startup.
                    # Never publish its commands without a window owner.
                    reader.stop()
                    self.reader = None
                    return self.resolve_fallthrough()
                if not reader.empty():
                    return self._reader_changed_idle()
                GLib.timeout_add(1200, self._late_check, reader)
                return False
            except Exception as exc:
                self.trace('reader_failed', error=type(exc).__name__)
                reader.stop()
                self.reader = None
        return self.resolve_fallthrough()

    def _late_check(self, reader):
        if reader is self.reader and reader.empty():
            return self.resolve_fallthrough()
        return False

    def resolve_fallthrough(self, pending=False):
        self.last_tree, self.shortcut_actions = [], {}
        self.source_name = 'none'
        if self.mapping:
            if not self.mapping.get('blank'):
                self.last_tree, self.shortcut_actions = self.store.build_tree(self.mapping)
                self.source_name = 'shortcut'
        elif self.app_id:
            if self.config['fallbackMenus']:
                self.last_tree, self.fallback.actions = self.fallback.build_tree()
                self.source_name = 'fallback'
            if not pending and self.config['accessibleMenus']:
                self._accessible_menu()
        self.emit_current()
        return False

    def _cache(self):
        return Cache(self.data_dir, self.app_id, compatibility.application_build(self.target))

    def _record(self, cache):
        # Disk locks always take precedence over a live window variant.
        record = cache.read()
        if record and record['status'] == 'Ready' and self.target:
            return self._variants.get((tuple(self.target), cache.build), record)
        return record

    def _remember(self, cache):
        if not self.target or not self.target[3]:
            return
        record = cache.read()
        if not record or record['status'] != 'Ready':
            return
        key = (tuple(self.target), cache.build)
        self._variants.pop(key, None)
        self._variants[key] = record
        while len(self._variants) > 8 or sum(len(json.dumps(v)) for v in
                self._variants.values()) > compatibility.LIMIT:
            self._variants.pop(next(iter(self._variants)))

    def _accessible_menu(self):
        try:
            cache = self._cache()
            record = self._record(cache)
            self.trace('cache_lookup', hit=record is not None)
            if record is None:
                retries, retry_at = self._ipc_retries.get(self.app_id, (0, 0.0))
                if retries and time.monotonic() < retry_at:
                    self.status = 'ipc_unavailable'
                    return
                placement = self._tracked_placement(self.target)
                if not placement:
                    self.status = 'Shield placement unavailable'
                    return
                ws_id, output = placement
                cache.write('Interrupted')
                self.status = 'Setting up'
                self.access_busy = 'learning'
                meta = {
                    'cache': cache,
                    'generation': self.generation,
                    'app': self.app_id or '',
                    'appName': self.app_name or self.app_id or 'Application',
                    # Match emit_menu()'s WaylandBridge windowId space so the
                    # frontend does not self-dismiss on its own "Setting up" update.
                    'windowId': getattr(self.wayland, 'focused_wid', None),
                    'niriWindowId': self.target[0] if self.target else None,
                    'workspaceId': ws_id,
                    'output': output,
                }
                self._discovery = meta
                self._emit_discovery('active', meta, stage='starting',
                                     detail='Preparing menu discovery')
                def expire():
                    if self._discovery is meta and not meta.get('started'):
                        self._access_done(meta['generation'], cache, 'Discovery failed', None)
                    return False
                GLib.timeout_add(3000, expire)
            else:
                self.status = record['status']
                if self.status == 'Ready':
                    self._show_accessible(record['menus'])
                    self._read_states(False, pages=record.get('pages'))
        except Exception:
            self.status = 'Refresh required'

    def _show_accessible(self, menus):
        actions = {}
        tree = accessible.render(menus, actions)
        require(tree)
        self.last_tree, self.shortcut_actions = tree, actions
        self.source_name = 'atspi'
        if any(any(not n.get('label') for n in chain) for chain in actions.values()):
            self.status = 'Load live menu state'

    def _stop_events(self):
        self._objects, self._containers = {}, set()
        if self._events:
            self._events.close()
            self._events = None
        if self._event_refresh:
            GLib.source_remove(self._event_refresh)
            self._event_refresh = 0

    def _watch_states(self, menus):
        self._stop_events()
        if not self.target or not menus or not self.config['accessibleMenus']:
            return
        owner = None

        def index(nodes, tree):
            nonlocal owner
            for node, row in zip(nodes, tree):
                if node.get('separator'):
                    continue
                for field in ('_ref', '_parent'):
                    ref = node.get(field)
                    if ref and len(ref) == 2:
                        owner = owner or ref[0]
                        require(owner == ref[0])
                        if field == '_ref':
                            self._objects[ref[1]] = node, row
                        else:
                            self._containers.add(ref[1])
                index(node['children'], row['children'])

        index(menus, self.last_tree)
        paths = self._objects.keys() | self._containers
        if owner and len(paths) <= 4096 and all(len(path) <= 256 for path in paths):
            token = self.generation
            try:
                self._events = state_events.Watch(self.target, owner, paths,
                    lambda watch, batch: self._apply_events(token, watch, batch),
                    lambda watch: self._events_lost(token, watch))
            except OSError:
                self._events_lost(token, None)

    def _events_lost(self, token, watch):
        if (token != self.generation or self._stopping or watch is not self._events
                or self.source_name != 'atspi' or not self.config['accessibleMenus']):
            return
        self._stop_events()
        self.trace('events_unavailable')
        self._event_failures += 1
        # The last snapshot may have missed a disable or a replacement.
        # Keep the app menu available for explicit recovery, retire old keys.
        self.last_tree, self.shortcut_actions = [], {}
        self.revisions.clear()
        self.status = 'Refresh required'
        self.emit_current()
        if self._event_failures > 2 or self.access_busy:
            return

        def retry():
            if token != self.generation or self._stopping or self._events is not None:
                return False
            self._event_refresh = 0
            if self.source_name == 'atspi' and not self.access_busy:
                try:
                    # Reprove the owner and re-read known routes before
                    # attaching another listener. Never replay an action.
                    self._read_states(False)
                except (OSError, Refused):
                    self.trace('events_unavailable')
            return False

        delay = (500, 2000)[self._event_failures - 1]
        self._event_refresh = GLib.timeout_add(delay, retry)

    def _apply_events(self, token, watch, batch):
        if (watch is not self._events or token != self.generation or
                self.source_name != 'atspi' or not self.config['accessibleMenus']):
            return
        # Only indexed objects enter the helper's bounded batch.
        structural = batch['overflow']
        changed = False
        for path, field, value in batch['changes']:
            if field == 'structure':
                structural |= path in self._containers or path in self._objects
                continue
            if path not in self._objects or field not in state_events.BITS:
                continue
            node, row = self._objects[path]
            bit = state_events.BITS[field]
            state = node.get('_state')
            if state is None or (bit in state) == value:
                continue
            (state.add if value else state.discard)(bit)
            changed = True
            if node['role'] == 37 and field == 'selected':
                structural = True
            if node.get('control_disabled') and field == 'enabled' and value:
                structural = True
            row['enabled'] = bool(node.get('label') and not node.get('control_disabled')
                                  and (row['children'] or row['key'] in self.shortcut_actions)
                                  and {accessible.VISIBLE, accessible.ENABLED} <= state
                                  and ('control_action' not in node or accessible.SHOWING in state))
            if row['toggleType']:
                row['toggleState'] = (accessible.SELECTED if node['role'] == 37 else 4) in state
        if changed:
            self.last_snapshot = None
            self.emit_current()
        if structural and not self._event_refresh:
            def refresh():
                if token != self.generation or watch is not self._events:
                    self._event_refresh = 0
                    return False
                if self.access_busy:
                    return True
                self._event_refresh = 0
                try:
                    self._read_states(False, structural=True)
                except Refused:
                    self.status = 'Refresh required'
                    self.emit_current()
                return False
            self._event_refresh = GLib.timeout_add(450, refresh)

    def _read_states(self, reveal, pages=None, structural=False):
        if self.access_busy or not self.config['accessibleMenus']:
            return
        record = self._record(self._cache())
        require(record and record['status'] == 'Ready')
        self.access_busy = True if reveal else 'passive'
        payload = dict(refresh=record['menus'], reveal=reveal)
        if structural:
            payload['structural'] = True
        cached_pages = pages if pages is not None else record.get('pages')
        if cached_pages:
            payload['pages'] = cached_pages
        self.pending = self.worker.submit(self._access, self.generation, self.target,
                                          None, payload)

    @staticmethod
    def _same_window(a, b):
        """Compare window handles by verified ObjectLifetime when present, else identity."""
        if a is None or b is None:
            return False
        if a is b:
            return True
        la = getattr(a, 'lifetime', None)
        lb = getattr(b, 'lifetime', None)
        if isinstance(la, ObjectLifetime) and isinstance(lb, ObjectLifetime):
            return la.matches(lb)
        return False

    def _guard(self, token, target, native_dispatch=False):
        require(token == self.generation, 'generation_changed')
        window = self.window
        live_window = self.wayland.focused_window()
        require(window and self._same_window(window, live_window) and not self._empty_workspace, 'window_changed')
        win_life = getattr(window, 'lifetime', None)
        live_life = getattr(live_window, 'lifetime', None)
        if win_life is not None:
            require(live_life is not None and win_life.matches(live_life), 'handle_changed')
        # A popup can leave the foreign-toplevel activation bit stale.
        # Only an explicitly requested native D-Bus dispatch can use
        # independent compositor identity instead. Discovery and all
        # keyboard input retain the original activation requirement.
        snapshot = self._workspace_event_snapshot()
        if snapshot and target:
            require(snapshot['active_window_id'] == target[0], 'workspace_changed')
            if getattr(self, '_niri_focus_tracked', False):
                require(self._niri_focused_id == target[0], 'compositor_window_changed')
            niri_win = self._niri_windows.get(target[0])
            if niri_win is not None:
                require((niri_win.get('app_id'), niri_win.get('pid')) == tuple(target[1:3]),
                        'process_changed')
        source = self.source_name
        native_identity = False
        if native_dispatch and source in ('dbusmenu', 'gtk') and target and target[3]:
            name = comm(target[2])
            native_identity = bool(name and not name.startswith(
                ('xwayland-satell', 'xdg-dbus-proxy')))
        require(live_window.activated or native_identity, 'inactive')
        try:
            live = focus()
        except Refused as exc:
            if str(exc) != 'ipc_unavailable':
                raise
            # Single bounded retry on a transient compositor stall; never
            # relax identity matching.
            time.sleep(.08)
            live = focus()
        if target is None:
            require(live is None, 'probe_pending')
        else:
            require(live is not None, 'ipc_unavailable')
            require(live[0] == target[0], 'compositor_window_changed')
            require(live[1] == target[1], 'app_changed')
            require(live[2:] == target[2:], 'process_changed')
        current = self.wayland.focused_window()
        require(token == self.generation and self._same_window(window, self.window)
                and self._same_window(window, current) and not self._empty_workspace
                and (win_life is None or win_life.matches(current.lifetime))
                and (current.activated or (native_identity and source == self.source_name)),
                'focus_changed')

    def _access(self, token, target, cache, entry, request_id=None):
        discovery_meta = self._discovery if (cache and self._discovery and self._discovery['generation'] == token) else None
        expected_ws = discovery_meta.get('workspaceId') if discovery_meta else None

        def guard():
            require(token == self.generation and target and unique_process_window(target),
                    'Ambiguous window')
            self._guard(token, target)
            self._authorize_reconciled(OperationKind.ACCESSIBILITY_ACTION)
            if expected_ws is not None:
                require(self._tracked_placement(target) == (expected_ws, discovery_meta['output'])
                        and self._discovery is discovery_meta, 'workspace_changed')

        def on_progress(info):
            if token != self.generation or not discovery_meta:
                return
            def push():
                if token == self.generation and self._discovery is discovery_meta:
                    self._emit_discovery(
                        'active', discovery_meta,
                        stage=str(info.get('stage') or 'scanning'),
                        detail=str(info.get('detail') or ''),
                        current=info.get('current'),
                        total=info.get('total'),
                    )
                return False
            GLib.idle_add(push)

        # detail keeps the precise refusal code for the command's result
        # (REASONS strings are internal constants, never request data).
        status, menus, detail = 'Discovery failed', None, 'Discovery failed'
        try:
            for _ in range(10):
                if self.window and self.window.activated:
                    break
                time.sleep(.04)
            guard()
            request = dict(access=dict(target=target, learn=bool(cache), entry=entry))
            def cleanup_guard():
                require(target and unique_process_window(target), 'Ambiguous window')
                self._guard(self.generation, target)

            menus = supervisor.run(request, lambda: token == self.generation
                                   and self.window is not None
                                   and self.window is self.wayland.focused_window(), guard,
                                   on_progress=on_progress if discovery_meta else None,
                                   cleanup_guard=cleanup_guard)['menus']
            if cache:
                accessible.render(menus, {})
            if menus is not None:
                guard()
            status = detail = 'Ready'
        except Refused as exc:
            self.trace('access_rejected', reason=str(exc))
            status = str(exc) if str(exc) in accessible_reasons else 'Cancelled'
            detail = str(exc)
        except Exception as exc:
            self.trace('access_error', error=type(exc).__name__)
            status = 'Discovery failed' if cache else 'Refresh required'
            detail = type(exc).__name__
        replace_surface = False
        if not cache and menus and entry:
            if isinstance(entry, (list, tuple)):
                # render() retains tuples until the worker's JSON boundary.
                replace_surface = entry[0].get('surface') in ('tabs', 'strip')
            elif isinstance(entry, dict) and entry.get('refresh'):
                page = accessible.active_ribbon_tab(menus)
                replace_surface = bool(menus[0].pop('_rebuilt', False) or entry.get('structural') or
                    (entry.get('reveal') and any(n.get('surface') for n in menus)) or
                    (page and page not in entry.get('pages', {})))
        GLib.idle_add(self._access_done, token, cache, status, menus, replace_surface, request_id, detail)

    def _access_done(self, token, cache, status, menus, replace_surface=False, request_id=None,
                     detail=None):
        if token != self.generation:
            if request_id is not None:
                self.out.line({'type': 'command-result', 'id': str(request_id),
                               'label': 'Menu action', 'ok': False,
                               'error': 'generation_changed'})
            return False
        discovery_meta = self._discovery if (self._discovery and self._discovery['generation'] == token) else None
        if discovery_meta is not None:
            self._discovery = None
        self.access_busy = False
        self.status = status
        self.trace('access_result', learning=bool(cache), status=status)
        try:
            if cache:
                if status == 'Ready':
                    require(menus and accessible.render(menus, {}))
                if status == 'ipc_unavailable':
                    # Bound transient compositor-stall retries with backoff, then
                    # lock permanently so degraded IPC cannot spin in rediscovery.
                    retries = self._ipc_retries.get(self.app_id, (0, 0.0))[0] + 1
                    if retries >= 3:
                        self._ipc_retries.pop(self.app_id, None)
                        cache.write('ipc_unavailable')
                    else:
                        cooldown = 5.0 if retries == 1 else 30.0
                        self._ipc_retries[self.app_id] = (retries, time.monotonic() + cooldown)
                        if (existing := cache.read()) and existing.get('status') == 'Interrupted':
                            private_state.remove(cache.path)
                else:
                    if status == 'Ready':
                        self._ipc_retries.pop(self.app_id, None)
                    saved = accessible.persistent(menus) if status == 'Ready' else None
                    pages = None
                    if status == 'Ready':
                        tab_key = accessible.active_ribbon_tab(menus)
                        if tab_key:
                            pages = {tab_key: saved}
                    cache.write(status, saved, pages=pages)
            if menus and status == 'Ready':
                if replace_surface:
                    accessible.render(menus, {})
                    saved = accessible.persistent(menus)
                    c = self._cache()
                    existing = self._record(c)
                    pages = dict(existing.get('pages', {})) if existing and existing.get('status') == 'Ready' else {}
                    tab_key = accessible.active_ribbon_tab(menus)
                    if tab_key:
                        # Replacing an existing dict entry does not move it to
                        # the end; explicitly update recency for LRU eviction.
                        pages.pop(tab_key, None)
                        pages[tab_key] = saved
                    c.write('Ready', saved, pages=pages or None)
                if cache:
                    self._remember(cache)
                elif replace_surface:
                    self._remember(c)
                self._show_accessible(menus)
                self._watch_states(menus)
            elif not cache and self.source_name == 'atspi' and status == 'Ready':
                self._read_states(False)
        except Exception:
            self.status = 'Refresh required'
        try:
            self.emit_current()
        except Exception:
            self.status = 'Refresh required'
            self.last_snapshot = None
        if request_id is not None:
            result = {'type': 'command-result', 'id': str(request_id),
                      'label': 'Menu action', 'ok': status == 'Ready'}
            if status != 'Ready':
                result['error'] = detail or self.status
            self.out.line(result)
        if discovery_meta is not None:
            state = {'Ready': 'done', 'Cancelled': 'cancelled'}.get(self.status, 'failed')
            self._emit_discovery(state, discovery_meta, stage=state,
                                 detail=self.status, reason='' if state == 'done' else self.status)
        return False

    def _shortcut_identifiers(self):
        identifiers = [self.app_id, self.app_title]
        if self.app_id and '.' in self.app_id:
            identifiers.append(self.app_id.rsplit('.', 1)[-1])
        return identifiers

    def _reader_changed(self):
        reader = self.reader

        def publish():
            if not self._stopping and reader is self.reader:
                self._reader_changed_idle()
            return False

        GLib.idle_add(publish)

    def _reader_changed_idle(self):
        if self.reader is not None and self.reader.empty() and self.source_name in ('dbusmenu','gtk'):
            manual = self._manual_exporter is not None
            if manual:
                self._clear_manual_exporter()
            result = self.resolve_fallthrough()
            if not manual:
                self._publish_capabilities()
            return result
        if self.reader is not None and not self.reader.empty():
            if self.source_name != self.native_source:
                self._stop_events()
                self._cancel_discovery('native_menu')
                self.generation += 1
                self.access_busy = False
                self.status = ''
            self.source_name = self.native_source
            self.last_tree = self.tree_payload(self.reader)
            self.emit_current()
            if self.source_name in ('dbusmenu', 'gtk'):
                self._publish_capabilities()
        return False

    @staticmethod
    def tree_payload(reader):
        tree = reader.tree
        if tree.root is None:
            return []
        return _node_to_dict_children(tree, tree[tree.root])

    # ------------------------------------------------------------- activate

    def trace(self, event, **fields):
        """Only internal codes and counts. Never request data, titles or keys."""
        if not self.debug:
            return
        # Only static event names and numeric measurements reach disk.
        fields = {k: v for k, v in fields.items() if type(v) in (bool, int, float)}
        identity = hashlib.sha256((self.app_id or '').encode()).hexdigest()[:10]
        record = dict(time=int(time.time()), monotonic_ms=round(time.monotonic()*1000),
                      event=event, app=identity,
                      backend=self.source_name, generation=self.generation,
                      revision=self.out.tree_seq, **fields)
        try:
            path = os.path.join(self.data_dir, 'menu-debug.jsonl')
            with private_state.stream(path, 'a') as stream:
                if os.fstat(stream.fileno()).st_size > 1024 * 1024:
                    stream.seek(0)
                    stream.truncate()
                stream.write(json.dumps(record) + '\n')
        except OSError as exc:
            self.debug = False
            self.out.line(dict(type='diagnostic', error='debug_write', errno=exc.errno))

    def _bindings(self):
        """Compare command identity across display-only changes."""
        if self.source_name in ('gtk', 'dbusmenu') and self.reader:
            reader = self.reader
            owner = (getattr(reader, 'sender', None), getattr(reader, 'menu_path', None),
                     getattr(reader, 'bus_name', None), getattr(reader, 'win_path', None))
            return {key: (owner, value, getattr(reader, 'targets', {}).get(key))
                    for key, value in reader.actions.items()}
        if self.source_name == 'fallback':
            return dict(self.fallback.actions)
        if self.source_name == 'atspi':
            return {key: tuple((n.get('role'), n.get('label'), n.get('digest'), n.get('_page'), n.get('control_action'))
                               for n in chain)
                    for key, chain in self.shortcut_actions.items()}
        return dict(self.shortcut_actions)

    def _revision_error(self, revision, key):
        previous = self.revisions.get(revision)
        if not previous:
            return None if revision == self.out.tree_seq == 0 else 'expired_revision'
        generation, source, bindings = previous
        if generation != self.generation:
            return 'generation_changed'
        if source != self.source_name:
            return 'backend_changed'
        if key not in bindings:
            return 'unknown_key'
        if bindings[key] != self._bindings().get(key):
            return 'action_replaced'
        if not enabled_key(self.last_tree, key):
            return 'disabled_or_hidden'
        return None

    def activate(self, key, request_id=None, label=None):
        def report_failure(reason='activation_failed'):
            # reason is an internal refusal code or exception class name,
            # never request data; it lets the panel say why nothing happened.
            if request_id is None:
                return
            self.out.line({
                'type': 'command-result',
                'id': str(request_id),
                'label': 'Menu action',
                'ok': False,
                'error': reason or 'activation_failed',
            })

        if self.source_name == 'atspi' and self.access_busy == 'passive' and enabled_key(self.last_tree, key):
            self.generation += 1
            # A passive read is displaced by an explicit command; a reader
            # whose submission failed earlier left no future to cancel.
            if self.pending is not None:
                self.pending.cancel()
            self.access_busy = False
            self.revisions.clear()
            self.revisions[self.out.tree_seq] = (self.generation, self.source_name, self._bindings())
        token, revision = self.generation, self.out.tree_seq
        requested_window = self.window
        requested_target = self.target
        if self._manual_exporter is not None:
            reason = self._revision_error(revision, key)
            if reason:
                report_failure(reason)
                if request_id is not None:
                    self._reported_request = str(request_id)
                return False
            try:
                self._dispatch_manual_exporter(key)
                return True
            except Refused as exc:
                report_failure(str(exc))
                if request_id is not None:
                    self._reported_request = str(request_id)
                return False

        def report_success():
            if request_id is not None:
                self.out.line({'type': 'command-result', 'id': str(request_id),
                               'label': 'Menu action', 'ok': True})

        def restored(remaining):
            if token != self.generation:
                self.trace('generation_changed')
                report_failure('generation_changed')
                return False
            if getattr(self.reader, 'layout_dirty', False) is True:
                self.trace('layout_pending' if remaining else 'layout_timeout')
                if remaining:
                    GLib.timeout_add(50, restored, remaining-1)
                else:
                    report_failure('layout_timeout')
                return False
            reason = self._revision_error(revision, key)
            if reason:
                self.trace(reason)
                report_failure(reason)
                return False
            try:
                # Only reversible window requests may address the captured
                # Wayland handle while an application probe is pending.
                # Never use this path for keys, application actions or close.
                if self.source_name == 'fallback' and self.target is None and not self._empty_workspace:
                    action = self.fallback.actions.get(key)
                    if action in (('window', 'maximize'), ('window', 'minimize')):
                        require(self._same_window(self.window, requested_window),
                                'window_changed')
                        require(requested_window.activated, 'inactive')
                        self._authorize_reconciled(OperationKind.WINDOW_MANAGEMENT, action[1])
                        require(self.wayland.window_action(action[1], expected=requested_window),
                                'window_changed')
                        report_success()
                        return False
                require(self._same_window(self.window, requested_window) and
                        (requested_target is None or requested_target == self.target),
                        'window_changed')
                self._guard(token, self.target,
                            native_dispatch=self.source_name in ('dbusmenu', 'gtk'))
            except (Refused, OSError, subprocess.SubprocessError, ValueError) as exc:
                reason = str(exc) if isinstance(exc, Refused) else 'ipc_unavailable'
                self.trace('focus_wait' if remaining else 'focus_timeout', reason=reason)
                if remaining and reason in ('inactive', 'No focused application', 'probe_pending', 'ipc_unavailable'):
                    GLib.timeout_add(50, restored, remaining-1)
                else:
                    report_failure(reason)
                return False
            self.trace('focus_restored', niri=bool(self.target))
            try:
                if request_id is None:
                    self._dispatch(str(key))
                elif self._dispatch(str(key), request_id) is not True:
                    report_success()
            except Refused as exc:
                self.trace('rejected', reason=str(exc))
                report_failure(str(exc))
            except Exception as exc:
                self.trace('dispatch_error', error=type(exc).__name__)
                report_failure(type(exc).__name__)
            return False

        # Nested Niri can take a full second to return activation after
        # the popup closes. Wait for proof, never retry a dispatched command.
        GLib.timeout_add(250 if self.source_name == 'shortcut' else 80, restored,
                         36 if self.source_name in ('shortcut', 'atspi') else 14)
        return True

    def _verify_owner(self, owner):
        target = self.target
        require(not self._resolve_id and target and target[3] and target[1] == self.app_id and
                isinstance(owner, str) and owner.startswith(':') and self.registrar,
                'native_owner_mismatch')
        pid = self.registrar._sender_pid(owner, fresh=True)
        require(matches(self.app_id, target[2], pid), 'native_owner_mismatch')

    def _verify_manual_exporter(self):
        exporter = self._manual_exporter
        reader = self.reader
        require(exporter is not None and reader is not None
                and not getattr(reader, 'stopped', False), 'exporter_changed')
        sender = exporter.get('sender')
        pid = exporter.get('pid')
        started = exporter.get('start_time')
        require(isinstance(sender, str) and sender.startswith(':')
                and type(pid) is int and isinstance(started, str)
                and started.isdecimal(), 'exporter_changed')
        require(self.registrar._sender_pid(sender, fresh=True) == pid
                and compatibility._start_time(pid) == started, 'exporter_changed')
        if exporter['kind'] == 'dbusmenu':
            require(getattr(reader, 'sender', None) == sender
                    and getattr(reader, 'menu_path', None) == exporter.get('menu_path'),
                    'exporter_changed')
        else:
            require(getattr(reader, 'bus_name', None) == sender
                    and getattr(reader, 'app_path', None) == exporter.get('app_path')
                    and getattr(reader, 'menubar_path', None) == exporter.get('menu_path'),
                    'exporter_changed')
        return reader

    def _dispatch_manual_exporter(self, key):
        reader = self._verify_manual_exporter()
        require(not getattr(reader, 'layout_dirty', False), 'layout_pending')
        expected = self._bindings().get(key)
        require(expected is not None and enabled_key(self.tree_payload(reader), key),
                'native_disabled')
        if self._manual_exporter['kind'] == 'gtk':
            action = reader.actions.get(key, '')
            require(action.startswith('app.'), 'manual_window_action_unavailable')
        reader.refresh()
        require(self._verify_manual_exporter() is reader
                and self._bindings().get(key) == expected
                and enabled_key(self.tree_payload(reader), key), 'action_replaced')
        accepted = reader.activate(key)
        require(accepted, 'native_rejected')
        self.trace('native_request', accepted=True)
        GLib.timeout_add(RESEND_AFTER_ACTIVATE_MS, self._reemit_after_activate)

    def _dispatch(self, key, request_id=None):
        source = self.source_name
        if self._manual_exporter is not None:
            self._dispatch_manual_exporter(key)
            return
        if source in ('dbusmenu', 'gtk'):
            reader = self.reader
            owner = reader.sender if source == 'dbusmenu' else reader.bus_name
            self._verify_owner(owner)
            if not unique_process_window(self.target):
                # A scoped application action is independent of a window.
                # A window action must be explicitly active even if only one
                # path was exported for a multi-window process.
                require(source == 'gtk', 'Ambiguous window')
                action = reader.actions.get(key, '')
                require(action.startswith('app.') or (
                    action.startswith('win.') and reader.win_path and
                    self.gtk_probe._find_window_path(owner, reader.app_path, active_only=True)
                    == reader.win_path), 'Ambiguous window')
            self.trace('owner_validated')
            old = reader.actions.get(key)
            require(old is not None, 'missing_native_action')
            require(enabled_key(self.tree_payload(reader), key), 'native_disabled')
            self.trace('action_resolved')
            self._guard(self.generation, self.target, native_dispatch=True)
            self._authorize_reconciled(
                OperationKind.NATIVE_DBUSMENU if source == 'dbusmenu' else OperationKind.GTK_ACTION
            )
            require(self.reader is reader and not self._resolve_id
                    and getattr(reader, 'layout_dirty', False) is not True
                    and getattr(reader, 'stopped', False) is not True, 'reader_changed')
            accepted = reader.activate(key)
            self.trace('native_request', accepted=bool(accepted),
                       error=None if accepted else getattr(reader, 'dispatch_error', 'rejected'))
            require(accepted, 'native_rejected')
            if accepted:
                GLib.timeout_add(RESEND_AFTER_ACTIVATE_MS, self._reemit_after_activate)
        elif source in ('shortcut', 'atspi'):
            entry = self.shortcut_actions.get(key)
            require(entry, 'missing_mapping')
            self.trace('action_resolved')
            token, target = self.generation, self.target

            operation = (OperationKind.ACCESSIBILITY_ACTION if source == 'atspi' or 'accesskit' in entry
                         else OperationKind.GTK_ACTION if entry.get('action') and '.' in self.app_id
                         else OperationKind.KEYBOARD_SHORTCUT)

            def before_input():
                require(target == self.target, 'window_changed')
                self._guard(token, target)
                self._authorize_reconciled(operation)

            if source == 'atspi':
                require(enabled_key(self.last_tree, key))
            self._authorize_reconciled(operation)
            if source == 'atspi' or 'accesskit' in entry:
                require(self.config['accessibleMenus'], 'accessibility_disabled')
                if self.access_busy:
                    # Another discovery or activation owns the worker. The
                    # command did not run; report it rather than let the
                    # synchronous acknowledgement stand as a success.
                    self.trace('access_busy')
                    raise Refused('access_busy')
                if source == 'shortcut':
                    require(self.app_id.lower() in {str(i).lower() for i in self.mapping.get('identifiers', [])})
                self.access_busy = True
                try:
                    self.pending = self.worker.submit(self._access, self.generation, self.target, None, entry,
                                                      request_id=request_id)
                except Exception:
                    self.access_busy = False
                    self.pending = None
                    raise
                # True denotes a deferred completion, not an action result.
                return True
            elif entry.get('action') and '.' in self.app_id:
                owner = str(self.session.get_name_owner(self.app_id))

                def guarded_action():
                    require(str(self.session.get_name_owner(self.app_id)) == owner, 'owner_changed')
                    self._verify_owner(owner)
                    before_input()

                accepted = self.keyer.activate_action(owner, '/' + self.app_id.replace('.', '/'),
                                           entry['action'], target=entry.get('target'), guard=guarded_action)
                self.trace('gtk_mapping_request', accepted=bool(accepted))
                require(accepted, 'gtk_mapping_failed')
            elif entry.get('accel'):
                sent = self.keyer.send(entry['accel'], guard=before_input)
                self.trace('keyboard_request', sent=sent)
                if not sent:
                    self.status = self.keyer.last_error or 'Keyboard input failed'
                    self.emit_current()
                require(sent, 'keyboard_failed')
        elif source == 'fallback':
            action = self.fallback.actions.get(key)
            if action:
                if action[0] == 'window':
                    self._authorize_reconciled(OperationKind.WINDOW_MANAGEMENT, action[1])
                    require(self.wayland.window_action(action[1], pinned=self.window), 'window_changed')
                else:
                    self.fallback.execute(*action)
                GLib.timeout_add(RESEND_AFTER_ACTIVATE_MS, self._reemit_after_activate)
    def _reemit_after_activate(self):
        if self._stopping:
            return False
        if self.reader is not None:
            try:
                self.reader.refresh()
            except Exception:
                pass
            if not self.reader.empty():
                self.last_tree = self.tree_payload(self.reader)
        self.emit_current()
        return False

    # ----------------------------------------------------------------- emit

    def emit_current(self):
        app = self.app_id or ''
        title = self.app_title or ''
        app_name = self.app_name or ''
        window_id = getattr(self.window, 'wid', None)
        if self._manual_exporter:
            app = ''
            title = self._manual_exporter.get('menu_path', '')
            app_name = 'Native exporter ' + self._manual_exporter['sender']
            window_id = None
        source = self.source_name if self.last_tree else 'none'
        if self.last_tree:
            _add_accel_labels(self.last_tree)
        encoded = json.dumps(self.last_tree)
        snapshot = (app, title, source, self.status, window_id, encoded)
        if snapshot == self.last_snapshot:
            return
        self.last_snapshot = snapshot
        self.revisions[self.out.tree_seq + 1] = (self.generation, source, self._bindings())
        if len(self.revisions) > 8:
            del self.revisions[next(iter(self.revisions))]
        self.trace('publish', status=self.status, headings=len(self.last_tree),
                   published=self.out.tree_seq+1)
        # Occupancy is the context a menu is read in. Publishing the window
        # state first means consumers never pair a freshly focused app's menu
        # with the previous desktop flag (the transient "Finder" flash) or a
        # previous window's maximize/restore state. The call is idempotent:
        # it only emits when the state or occupancy actually changed.
        try:
            self._emit_window_state()
        except Exception:
            # A failed snapshot must never suppress the menu itself; the
            # scheduled idle emission still follows from the Wayland update.
            self.log('window state unavailable')
        self.out.emit_menu(app, title, source, self.last_tree,
                           app_name, self.status, window_id,
                           encoded_tree=encoded)

    # ------------------------------------------------------------------ run

    def run(self):
        loop = GLib.MainLoop()

        def stop(_signum, _frame):
            GLib.idle_add(loop.quit)

        signal.signal(signal.SIGINT, stop)
        signal.signal(signal.SIGTERM, stop)

        try:
            loop.run()
        finally:
            self.shutdown()

    def shutdown(self):
        if self._stopping:
            return
        self._stopping = True
        self._cancel_probe_timer()
        self._cancel_workspace_sample_timer()
        self._stop_events()
        self._ready = False
        if self._discovery is not None:
            self._emit_discovery('cancelled', self._discovery, stage='cancelled',
                                 detail='Menu service stopped', reason='shutdown')
            self._discovery = None
        self.trace('shutdown')
        self.generation += 1
        if self.wayland is not None:
            self.wayland.stop()
        self.worker.shutdown(wait=True, cancel_futures=True)
        if self._workspace_socket:
            self._workspace_socket.close()
        for source in (self._workspace_watch, self._workspace_retry, self._workspace_timeout,
                       self._heartbeat_id, self._initial_id, self._watch_id, self._resolve_id):
            if source:
                GLib.source_remove(source)
        if self._death_watch is not None and self.session.get_is_connected():
            self._death_watch.remove()
        if self.reader is not None:
            try:
                self.reader.stop()
            except Exception:
                pass
        if self._http is not None:
            self._http.shutdown()
            self._http.server_close()
            self._http = None
            CommandServer.daemon_ref = None
        self.reader = None
        if self.registrar:
            self.registrar.stop()
        if self.session and self.session.get_is_connected():
            self.session.close()


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--data', required=True,
                        help='persistent data directory')
    parser.add_argument('--shortcuts', required=True,
                        help='directory with built-in shortcut mappings')
    parser.add_argument('--plugin', default='amancode22/global-menu',
                        help='plugin identifier')
    parser.add_argument('--verbose', action='store_true')
    args = parser.parse_args()

    data = Path(args.data)
    try:
        lock_cm = private_state.stream(data / 'daemon.lock', 'a')
        lock = lock_cm.__enter__()
    except (OSError, ValueError) as exc:
        print('global-menu: cannot open state directory %s: %s' % (data, exc), file=sys.stderr)
        return 1
    try:
        # Noctalia sends TERM asynchronously and allows three seconds to exit.
        for attempt in range(41):
            try:
                fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
                break
            except BlockingIOError:
                if attempt == 40:
                    print('global-menu already running', file=sys.stderr)
                    return 1
                time.sleep(.1)
        pid = data / 'daemon.pid'
        daemon = GlobalMenuDaemon(args.data, args.shortcuts, args.verbose)
        private_state.replace(pid, str(os.getpid()).encode())
        try:
            if not daemon.setup():
                return 1
            daemon.run()
        finally:
            try:
                daemon.shutdown()
            finally:
                private_state.remove(pid)
    finally:
        lock_cm.__exit__(None, None, None)
    return 0


def strip_mnemonics(label):
    """'_File' -> 'File', '__' -> '_'.

    dbusmenu and GTK menus mark mnemonics with '_'. Qt converts its own
    '&' markers to '_' when it exports a menu over dbusmenu (and '&&' to
    a plain '&'), so a '&' that reaches us is a literal ampersand and is
    left alone."""
    return label.replace('__', '\0').replace('_', '').replace('\0', '_')


def accel_label(raw):
    """'<Ctrl><Shift>c' -> 'Ctrl+Shift+c': the accelerator as the panel
    and the HUD display it."""
    modifiers = {'primary':'Ctrl','control':'Ctrl','ctrl':'Ctrl',
                 'control_l':'Ctrl','control_r':'Ctrl',
                 'shift':'Shift','shift_l':'Shift','shift_r':'Shift',
                 'alt':'Alt','alt_l':'Alt','alt_r':'Alt',
                 'super':'Super','super_l':'Super','super_r':'Super',
                 'meta':'Meta','meta_l':'Meta','meta_r':'Meta'}
    keysyms = {
        'plus': '+', 'minus': '-', 'equal': '=', 'comma': ',',
        'period': '.', 'slash': '/', 'backslash': '\\',
        'bracketleft': '[', 'bracketright': ']', 'semicolon': ';',
        'apostrophe': "'", 'grave': '`', 'question': '?',
        'ampersand': '&', 'underscore': '_', 'Return': 'Enter',
        'KP_Enter': 'Enter', 'BackSpace': 'Backspace', 'Escape': 'Esc',
        'space': 'Space', 'Prior': 'PgUp', 'Next': 'PgDn',
        # Page_Up/Page_Down name the same keys as Prior/Next (GDK_KEY_Prior
        # == GDK_KEY_Page_Up); show both spellings identically.
        'Page_Up': 'PgUp', 'Page_Down': 'PgDn',
        'ISO_Left_Tab': 'Shift+Tab',
    }
    text = str(raw or '')
    ends_with_mod = text.endswith('>')
    out = re.sub(r'<([^<>]*)>', lambda m: modifiers.get(
        m.group(1).lower(), m.group(1)) + '+', text)
    if ends_with_mod and out.endswith('+'):
        out = out[:-1]
    elif out:
        head, sep, tail = out.rpartition('+')
        if tail == 'ISO_Left_Tab':
            # ISO_Left_Tab is Tab with Shift held; add Shift only when the
            # accelerator does not already name it.
            out = head + sep + ('Tab' if 'Shift' in head.split('+') else 'Shift+Tab')
        elif tail in keysyms:
            out = head + sep + keysyms[tail]
        elif tail.lower() in keysyms and tail not in ('Page_Up', 'Page_Down'):
            out = head + sep + keysyms[tail.lower()]
        elif len(tail) == 1 and tail.isascii() and tail.islower():
            # '<Control>s' and a JSON "Ctrl+s" both name the same key; GTK
            # menus print the letter in upper case, so do the same here.
            out = head + sep + tail.upper()
    return out.replace('_', ' ')


def _add_accel_labels(nodes):
    """Give every item that has an accelerator a display-ready
    'accelLabel', whatever source built the tree."""
    for node in nodes or []:
        if not isinstance(node, dict):
            continue
        if node.get('accel'):
            label = accel_label(node['accel'])
            if label:
                node['accelLabel'] = label
        _add_accel_labels(node.get('children'))


def _node_to_dict_children(tree, node):
    out = []
    current_section = None
    for child in tree.children(node.identifier):
        data = child.data
        if not getattr(data, 'visible', True):
            continue
        if getattr(data, 'separator', False):
            out.append({'separator': True})
            continue
        section = getattr(data, 'section', None)
        if current_section is not None and section != current_section:
            out.append({'separator': True})
        current_section = section

        d = _node_to_dict(tree, child)
        if not d['label'] and 'children' not in d:
            continue
        out.append(d)
    return out


def _node_to_dict(tree, node):
    data = node.data
    d = {
        # display text without mnemonic markers; 'key' keeps the raw
        # path because activation looks items up by it
        'label': strip_mnemonics(str(getattr(data, 'label', '') or
                                     node.tag or '')),
        'key': str(getattr(data, 'text', '') or node.tag or ''),
        # An exporter id shared by several rows stays visible but inert,
        # whatever the exporter's later property updates claim.
        'enabled': bool(getattr(data, 'enabled', True)) and not getattr(data, 'ambiguous', False),
        'toggleType': str(getattr(data, 'toggle_type', '') or ''),
        'toggleState': bool(getattr(data, 'toggle_state', False)),
    }
    accel = str(getattr(data, 'accel', '') or '')
    if accel:
        d['accel'] = accel
    if getattr(data, 'app_menu', False):
        d['appMenu'] = True
    children = _node_to_dict_children(tree, node)
    if children:
        d['children'] = children
    return d


def _report_unhandled(*_):
    # GLib callback exceptions can contain private D-Bus data. Keep the
    # diagnostic useful without forwarding tracebacks to the shell stream.
    sys.stderr.write('[global-menu-daemon] unhandled backend error\n')


if __name__ == '__main__':
    sys.excepthook = _report_unhandled
    threading.excepthook = _report_unhandled
    sys.exit(main())
