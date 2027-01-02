"""Bounded probing on a worker-owned connection. Inspired by Orbit #36."""
import time
import hashlib
from xml.etree import ElementTree
import dbus

from compatibility import Refused, require, _start_time

DBUSMENU = 'com.canonical.dbusmenu'
GTK = 'org.gtk.Menus'
SNI = 'org.kde.StatusNotifierItem'
GTK_ACTIONS = 'org.gtk.Actions'
MAX_EXPORTER_OWNERS = 128


def _interfaces(bus, name, path, deadline):
    require(len(path) <= 1024 and time.monotonic() < deadline, 'Timeout')
    obj = bus.get_object(name, path, introspect=False)
    xml = obj.Introspect(dbus_interface='org.freedesktop.DBus.Introspectable',
                         timeout=min(.35, max(.05, deadline - time.monotonic())))
    require(isinstance(xml, str) and len(xml) < 262144, 'Malformed introspection')
    root = ElementTree.fromstring(xml)
    return obj, {i.get('name') for i in root.findall('interface')}, root


def inspect_exporter_owner(bus, name, deadline):
    """Find explicit native exports for one live unique bus owner.

    Unlike automatic matching, this returns candidates for a user to select.
    A candidate is identified only by its unique sender, object path and
    verified interface; app names, titles and enumeration order are not used.
    """
    pending = ['/']
    seen, tray, menus, action_paths = set(), set(), set(), set()
    while pending:
        path = pending.pop(0)
        if path in seen:
            continue
        require(len(seen) < 64 and time.monotonic() < deadline, 'Timeout')
        seen.add(path)
        try:
            obj, interfaces, root = _interfaces(bus, name, path, deadline)
        except dbus.exceptions.DBusException as exc:
            error_name = exc.get_dbus_name() or ''
            if error_name.endswith(('UnknownObject', 'UnknownMethod', 'InvalidArgs')):
                continue
            if error_name.endswith(('NoReply', 'Timeout', 'NoRoute', 'AccessDenied',
                                    'ServiceUnknown', 'NameHasNoOwner')):
                return []
            raise
        if SNI in interfaces:
            try:
                tray.add(str(obj.Get(SNI, 'Menu', dbus_interface='org.freedesktop.DBus.Properties',
                                     timeout=min(.35, max(.05, deadline - time.monotonic())))))
            except dbus.exceptions.DBusException:
                return []
        if DBUSMENU in interfaces:
            menus.add((path, 'dbusmenu'))
        if GTK in interfaces:
            menus.add((path, 'gtk'))
        if GTK_ACTIONS in interfaces:
            action_paths.add(path)
        for node in root.findall('node'):
            child_name = node.get('name')
            require(isinstance(child_name, str) and child_name.isascii()
                    and child_name and all(c.isalnum() or c == '_' for c in child_name),
                    'Malformed introspection')
            child = path.rstrip('/') + '/' + child_name
            require(len(child) <= 1024 and len(pending) < 64, 'Menu too large')
            pending.append(child)

    out = []
    for path, kind in sorted(menus):
        if path in tray:
            continue
        if kind == 'dbusmenu':
            out.append(dict(sender=name, kind=kind, menu_path=path))
            continue
        ancestors = [p for p in action_paths
                     if p == '/' or path.startswith(p.rstrip('/') + '/') or path == p]
        if not ancestors:
            continue
        app_path = max(ancestors, key=len)
        out.append(dict(sender=name, kind=kind, menu_path=path,
                        app_path=app_path))
    return out


def discover_exporters(bus, deadline=None):
    """Return bounded native exporter candidates without compositor IPC."""
    deadline = deadline or (time.monotonic() + 5.0)
    dbus_obj = bus.get_object('org.freedesktop.DBus', '/org/freedesktop/DBus')
    names = dbus_obj.ListNames(dbus_interface='org.freedesktop.DBus',
                               timeout=min(1.0, max(.05, deadline - time.monotonic())))
    candidates = []
    owners = sorted({str(name) for name in names if str(name).startswith(':')})
    for owner in owners[:MAX_EXPORTER_OWNERS]:
        if time.monotonic() >= deadline:
            break
        try:
            pid = int(dbus_obj.GetConnectionUnixProcessID(
                owner, dbus_interface='org.freedesktop.DBus',
                timeout=min(.25, max(.05, deadline - time.monotonic()))))
            started = _start_time(pid)
            if not started:
                continue
            for candidate in inspect_exporter_owner(bus, owner, deadline):
                identity = '\0'.join((owner, candidate['kind'], candidate['menu_path'],
                                      candidate.get('app_path', '')))
                candidate['id'] = hashlib.sha256(identity.encode()).hexdigest()
                candidate['pid'] = pid
                candidate['start_time'] = started
                candidates.append(candidate)
        except (dbus.exceptions.DBusException, ValueError, TypeError, ElementTree.ParseError, OSError):
            continue
        except Refused:
            if time.monotonic() >= deadline:
                break
            continue
    return candidates


def validate_exporter(bus, candidate):
    """Revalidate a previously listed candidate before installing its reader."""
    if not isinstance(candidate, dict):
        return None
    sender = candidate.get('sender')
    kind, path, pid, started = (candidate.get('kind'), candidate.get('menu_path'),
                                candidate.get('pid'), candidate.get('start_time'))
    if (not isinstance(sender, str) or not sender.startswith(':')
            or kind not in ('dbusmenu', 'gtk') or not isinstance(path, str)
            or not path.startswith('/') or type(pid) is not int
            or not isinstance(started, str) or not started.isdecimal()):
        return None
    try:
        dbus_obj = bus.get_object('org.freedesktop.DBus', '/org/freedesktop/DBus')
        live_pid = int(dbus_obj.GetConnectionUnixProcessID(
            sender, dbus_interface='org.freedesktop.DBus', timeout=.35))
        if live_pid != pid or _start_time(live_pid) != started:
            return None
        deadline = time.monotonic() + 1.0
        _obj, interfaces, _root = _interfaces(bus, sender, path, deadline)
        if (kind == 'dbusmenu' and DBUSMENU not in interfaces) or (
                kind == 'gtk' and (GTK not in interfaces or
                                   not isinstance(candidate.get('app_path'), str))):
            return None
        if kind == 'gtk':
            _obj, action_interfaces, _root = _interfaces(
                bus, sender, candidate['app_path'], deadline)
            if GTK_ACTIONS not in action_interfaces:
                return None
    except (dbus.exceptions.DBusException, ValueError, TypeError, ElementTree.ParseError, OSError):
        return None
    return candidate


def inspect_owner(bus, name, deadline, registered=None):
    pending = ['/', '/MenuBar', '/org/appmenu/gtk/window', '/StatusNotifierItem']
    if registered:
        pending.append(registered)
    seen, tray, candidates = set(), set(), []
    while pending:
        path = pending.pop(0)
        require(len(path) <= 1024, 'Menu too large')
        if path in seen:
            continue
        require(len(seen) < 64 and time.monotonic() < deadline, 'Timeout')
        seen.add(path)
        obj = bus.get_object(name, path, introspect=False)
        try:
            xml = obj.Introspect(dbus_interface='org.freedesktop.DBus.Introspectable',
                                 timeout=.5)
        except dbus.exceptions.DBusException as exc:
            error_name = exc.get_dbus_name() or ''
            if error_name.endswith(('UnknownObject', 'UnknownMethod', 'InvalidArgs')):
                continue
            if error_name.endswith(('NoReply', 'Timeout', 'NoRoute', 'AccessDenied',
                                    'ServiceUnknown', 'NameHasNoOwner')):
                # The owner's tray references may not have been examined yet.
                # Discard partial results from this owner, continue with others.
                return []
            raise
        require(len(xml) < 262144)
        root = ElementTree.fromstring(xml)
        interfaces = {i.get('name') for i in root.findall('interface')}
        if SNI in interfaces:
            tray.add(str(obj.Get(SNI, 'Menu', dbus_interface='org.freedesktop.DBus.Properties',
                                 timeout=.5)))
        if path == registered or path.startswith(('/MenuBar/', '/org/appmenu/gtk/window/')):
            if DBUSMENU in interfaces:
                candidates.append((path, DBUSMENU))
            elif GTK in interfaces and '/menubar' in path:
                candidates.append((path, GTK))
        for node in root.findall('node'):
            child_name = node.get('name')
            if not child_name or '/' in child_name:
                # Same validation as inspect_exporter_owner: a malformed
                # <node/> without a name must not fail the whole probe.
                continue
            child = path.rstrip('/') + '/' + child_name
            if child.startswith(('/MenuBar/', '/org/appmenu/', '/StatusNotifierItem')) or 'StatusNotifierItem' in child:
                require(len(child) <= 1024 and len(pending) < 64, 'Menu too large')
                pending.append(child)
    return [(p,k) for p,k in candidates if p not in tray]
