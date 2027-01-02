"""Window proof and private, crash-locked discovery records."""
import configparser
import hashlib
import json
import os
from pathlib import Path
import re
import socket
import struct
import subprocess
import private_state
import threading
import time

from providers import (
    bounded_output,
    Capability,
    FOCUS_ADAPTER_ENV,
    Refused,
    current_deadline,
    deadline_scope,
    hyprland_address,
    hyprland_ipc_request,
    hyprland_socket_path,
    ipc_timeout,
    is_worker_process,
    niri_ipc_request,
    require,
    select_adapter,
    set_worker_process,
    sway_ipc_request,
    sway_nodes,
)


# Focus providers are supplementary to the standard foreign-toplevel
# bridge. Select one session, never mix window IDs from two compositors.
PROVIDERS = dict(FOCUS_ADAPTER_ENV)


def focus_provider():
    return select_adapter(
        capability=Capability.PROCESS_IDENTITY,
        require_exists=True,
        strict=True,
    )


def _niri_ipc_timeout():
    return ipc_timeout(worker_process=is_worker_process())


def _niri_request_raw(path, request):
    """Bound both total wall time and bytes; return raw Ok payload dict."""
    return niri_ipc_request(
        path,
        request,
        deadline=current_deadline(_niri_ipc_timeout()),
        worker_process=is_worker_process(),
        strict=True,
    )


def _niri_request(path, request):
    return _niri_request_raw(path, request)


def window_placement(target):
    """Return (workspace_id, output_name) for a proven target window, or (None, '')."""
    if not target:
        return None, ''
    try:
        provider = focus_provider()
        if provider == 'niri' and os.getenv('NIRI_SOCKET'):
            path = os.getenv('NIRI_SOCKET')
            with deadline_scope(_niri_ipc_timeout()):
                wins = _niri_request_raw(path, 'Windows')
                if not isinstance(wins, list):
                    return None, ''
                win = next((w for w in wins if isinstance(w, dict) and w.get('id') == target[0]), None)
                if not win or win.get('is_focused') is not True or (
                        win.get('app_id'), win.get('pid')) != tuple(target[1:3]):
                    return None, ''
                ws_id = win.get('workspace_id')
                output = ''
                if type(ws_id) is int:
                    workspaces = _niri_request_raw(path, 'Workspaces')
                    if isinstance(workspaces, list):
                        ws = next((w for w in workspaces if isinstance(w, dict) and w.get('id') == ws_id), None)
                        if ws and ws.get('is_focused') is True and isinstance(ws.get('output'), str):
                            output = ws['output']
                return (ws_id if type(ws_id) is int else None), output
    except (Refused, OSError, ValueError, TypeError):
        pass
    return None, ''


def _read_json(argv):
    # Missing tools leave the protocol-only path available. A broken IPC
    # connection is different: don't substitute a different compositor.
    niri_path = os.getenv('NIRI_SOCKET') if argv[:3] == ['niri', 'msg', '-j'] else None
    sway_path = os.getenv('SWAYSOCK') if argv == ['swaymsg', '-r', '-t', 'get_tree'] else None
    hypr_path = (hyprland_socket_path()
                 if argv[:2] == ['hyprctl', '-j'] and len(argv) == 3
                 and argv[2] in ('activewindow', 'clients')
                 else None)
    try:
        if niri_path:
            request = {'focused-window': 'FocusedWindow', 'windows': 'Windows'}.get(argv[3])
            require(request, 'ipc_unavailable')
            return _niri_request(niri_path, request)
        if sway_path:
            return sway_ipc_request(sway_path, 4, deadline=current_deadline(_niri_ipc_timeout()))
        if hypr_path:
            return hyprland_ipc_request(hypr_path, 'j/' + argv[2], deadline=current_deadline(_niri_ipc_timeout()))
        raw = bounded_output(argv, timeout=.35)
        return json.loads(raw)
    except FileNotFoundError:
        require(not niri_path and not sway_path, 'ipc_unavailable')
        return None
    except (OSError, ValueError, struct.error, subprocess.SubprocessError):
        raise Refused('ipc_unavailable')


def _start_time(pid):
    try:
        value = Path(f'/proc/{pid}/stat').read_text().rsplit(')', 1)[1].split()[19]
        return value if value.isdecimal() else ''
    except (OSError, IndexError, ValueError):
        return ''


def _identity(key, app, pid):
    require(type(key) is int and key > 0 and isinstance(app, str) and app.strip()
            and type(pid) is int and pid > 0, 'No focused application')
    started = _start_time(pid)
    require(started, 'process_changed')
    return key, app, pid, started


def _address(row):
    return hyprland_address(row)


def _sway_nodes(tree):
    return sway_nodes(tree)


def focus():
    """Return (window ID, app ID, host PID, process start time).

    Only supported, explicitly selected compositor IPC can supply PID proof.
    The foreign-toplevel protocol alone intentionally returns no PID.
    """
    provider = focus_provider()
    if provider == 'niri':
        win = _read_json(['niri', 'msg', '-j', 'focused-window'])
        if win is None:
            # An actual socket reply of null means no focused application.
            # Do not convert that into permission to inject keyboard input.
            require(not os.getenv('NIRI_SOCKET'), 'No focused application')
            return None
        require(isinstance(win, dict), 'No focused application')
        return _identity(win.get('id'), win.get('app_id'), win.get('pid'))
    if provider == 'hyprland':
        win = _read_json(['hyprctl', '-j', 'activewindow'])
        if win is None:
            return None
        require(isinstance(win, dict) and win.get('mapped') and not win.get('hidden'),
                'No focused application')
        if win.get('xwayland'):
            # X11 class/PID metadata is not native client identity proof.
            return None
        return _identity(_address(win), win.get('class') or win.get('initialClass'),
                         win.get('pid'))
    if provider == 'sway':
        tree = _read_json(['swaymsg', '-r', '-t', 'get_tree'])
        if tree is None:
            return None
        rows = [row for row in _sway_nodes(tree) if row.get('focused') is True]
        require(len(rows) == 1, 'No focused application')
        win = rows[0]
        if not win.get('app_id') and win.get('window_properties'):
            return None  # XWayland: retain the protocol-only backend.
        return _identity(win.get('id'), win.get('app_id'), win.get('pid'))
    return None


def comm(pid):
    try:
        return Path(f'/proc/{pid}/comm').read_text().strip()
    except OSError:
        return ''


def sandbox(pid):
    info = configparser.ConfigParser(interpolation=None)
    info.read(f'/proc/{pid}/root/.flatpak-info')
    return (info.get('Application', 'name', fallback=''),
            info.get('Instance', 'instance-id', fallback=''))


def matches(app, pid, owner):
    if not pid or not owner:
        return False
    name = comm(pid)
    if not name or name.startswith(('xwayland-satell', 'xdg-dbus-proxy')):
        return False
    if owner == pid:
        return True
    if comm(owner) == 'xdg-dbus-proxy':
        identity = sandbox(pid)
        return identity[0] == app and bool(identity[1]) and proxy_socket(pid, owner)
    return False


LIMIT = 256 * 1024
MAX_PAGES = 12


def _valid_pages(pages):
    if not isinstance(pages, dict) or len(pages) > MAX_PAGES:
        return False
    return all(isinstance(k, str) and 0 < len(k) <= 64 and k.isprintable()
               and isinstance(v, list) for k, v in pages.items())


def application_build(target):
    """Best-effort immutable deployment or executable identity. Never store paths."""
    if not target or not target[3] or _start_time(target[2]) != target[3]:
        return None
    pid = target[2]
    try:
        info = configparser.ConfigParser(interpolation=None)
        if info.read(f'/proc/{pid}/root/.flatpak-info'):
            commit = info.get('Instance', 'app-commit', fallback='')
            if not re.fullmatch('[a-f0-9]{64}', commit):
                return None
            value = 'flatpak:' + commit
        else:
            exe = Path(f'/proc/{pid}/exe')
            if re.match(r'^(python|bash|sh$|java$|node$|electron)', exe.readlink().name):
                return None
            stat = exe.stat()
            value = f'exe:{stat.st_dev}:{stat.st_ino}:{stat.st_size}:{stat.st_mtime_ns}'
        if _start_time(pid) == target[3]:
            return hashlib.sha256(value.encode()).hexdigest()
    except (OSError, ValueError, configparser.Error):
        pass
    return None


class Cache:
    def __init__(self, directory, app, build=None):
        self.build = build
        folder = Path(directory) / 'accessible'
        with private_state.folder(folder) as fd:
            os.fchmod(fd, 0o700)
        self.path = folder / (hashlib.sha256(app.encode()).hexdigest() + '.json')

    def read(self):
        try:
            with private_state.stream(self.path) as stream:
                raw = stream.read(LIMIT + 1)
                require(len(raw) <= LIMIT)
                data = json.loads(raw)
            require(data['schema'] in (1, 2) and data['app'] == self.path.stem)
            require(data['status'] in REASONS and isinstance(data['menus'], list))
            pages = data.get('pages', {})
            require(_valid_pages(pages))
            if 'build' in data:
                require(isinstance(data['build'], str) and re.fullmatch('[a-f0-9]{64}', data['build']))
                if self.build and data['status'] == 'Ready' and self.build != data['build']:
                    return None
            if 'pages' not in data:
                data['pages'] = {}
            return data
        except FileNotFoundError:
            return None
        except Exception:
            return dict(status='Invalid cache', menus=[], pages={})

    def write(self, status, menus=None, pages=None):
        require(status in REASONS)
        saved_pages = {}
        if pages is not None:
            require(isinstance(pages, dict))
            # Retain the most recent MAX_PAGES verified pages only.
            items = list(pages.items())[-MAX_PAGES:]
            saved_pages = {k: v for k, v in items}
            require(_valid_pages(saved_pages))
        # The current menu is mandatory; optional older pages must not make
        # an otherwise valid menu fail the byte budget. Evict in LRU order.
        payload = dict(schema=1, app=self.path.stem, status=status, menus=menus or [])
        if self.build and status == 'Ready':
            payload['build'] = self.build
        raw = json.dumps(payload).encode()
        require(len(raw) <= LIMIT, 'Menu too large')
        while saved_pages:
            candidate = dict(payload, schema=2, pages=saved_pages)
            encoded = json.dumps(candidate).encode()
            if len(encoded) <= LIMIT:
                raw = encoded
                break
            del saved_pages[next(iter(saved_pages))]
        private_state.replace(self.path, raw)


REASONS = {'ipc_unavailable', 'probe_pending', 'inactive', 'process_changed',
           'No accessible root', 'Interrupted', 'Cancelled', 'Discovery failed', 'Accessibility disabled',
           'Ambiguous window', 'No menubar', 'Timeout', 'Menu too large',
           'Refresh required', 'Ready', 'Cleared', 'No focused application',
           # a dispatched tab click whose SELECTED state never appeared
           'Activation unverified'}


def proxy_socket(pid, owner, proc=Path('/proc')):
    """Join an actual listening FD to a bind-mounted Flatpak bus socket.

    The kernel socket inode used by /proc/net/unix is distinct from the
    filesystem inode. Compare the latter through the two mount namespaces.
    """
    import stat
    app = proc / str(pid) / 'root'
    proxy = proc / str(owner)
    try:
        sockets = set()
        for path in ('run/flatpak/at-spi-bus', 'run/flatpak/bus'):
            try:
                info = (app / path).stat()
            except FileNotFoundError:
                continue
            if stat.S_ISSOCK(info.st_mode):
                sockets.add((info.st_dev, info.st_ino))
        if not sockets:
            return False
        owned = set()
        for fd in (proxy / 'fd').iterdir():
            try:
                owned.add(os.readlink(fd))
            except FileNotFoundError:
                continue
        with (proxy / 'net/unix').open() as stream:
            for line in stream:
                fields = line.strip().split(None, 7)
                if len(fields) != 8 or fields[3:6] != ['00010000','0001','01']:
                    continue
                if f'socket:[{fields[6]}]' not in owned:
                    continue
                path = Path(fields[7])
                if not path.is_absolute() or '..' in path.parts:
                    continue
                try:
                    bound = (proxy / 'root' / path.relative_to('/')).stat()
                except FileNotFoundError:
                    continue
                if (bound.st_dev, bound.st_ino) in sockets:
                    return True
    except (OSError, ValueError):
        return False
    return False


def unique_process_window(target):
    """Prove that one live compositor window belongs to the target PID."""
    if not target or not target[3] or comm(target[2]).startswith('xwayland-satell'):
        return False
    if _start_time(target[2]) != target[3]:
        return False
    provider = focus_provider()
    if provider == 'niri':
        rows = _read_json(['niri', 'msg', '-j', 'windows'])
        if not isinstance(rows, list):
            return False
        keys = [row.get('id') for row in rows if isinstance(row, dict)
                and row.get('pid') == target[2]]
    elif provider == 'hyprland':
        rows = _read_json(['hyprctl', '-j', 'clients'])
        if not isinstance(rows, list):
            return False
        keys = [_address(row) for row in rows if isinstance(row, dict)
                and row.get('pid') == target[2]]
    elif provider == 'sway':
        tree = _read_json(['swaymsg', '-r', '-t', 'get_tree'])
        if tree is None:
            return False
        keys = [row.get('id') for row in _sway_nodes(tree)
                if row.get('pid') == target[2] and
                (row.get('app_id') or row.get('window_properties'))]
    else:
        return False
    return keys == [target[0]] and _start_time(target[2]) == target[3]
