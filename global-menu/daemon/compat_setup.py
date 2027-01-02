"""Generic, reversible per-application compatibility assessment and setup.

Zero hardcoded application names. Never modifies system-owned desktop entries,
never adds --no-sandbox / --disable-setuid-sandbox / unrestricted D-Bus or
filesystem permissions, never executes shell strings, and never silently
terminates applications.
"""
import configparser
import base64
from contextlib import contextmanager
import fcntl
import hashlib
import io
import json
import os
from pathlib import Path
import re
import shutil
import stat
import subprocess
import time

import compatibility
import private_state

DESKTOP_ID_RE = re.compile(r'^[A-Za-z0-9][A-Za-z0-9._-]{0,127}$')
FLATPAK_ID_RE = re.compile(r'^[A-Za-z0-9_-]+(?:\.[A-Za-z0-9_-]+){2,}$')
MAX_DESKTOP_BYTES = 64 * 1024
MAX_DESKTOP_SCAN = 512
MAX_ENVIRON_BYTES = 128 * 1024
MAX_CMDLINE_BYTES = 16 * 1024
COMPAT_SCHEMA = 2
MAX_BACKUP_BYTES = MAX_DESKTOP_BYTES * 3

# Exact flag permitted for Chromium/Electron desktop-entry overrides.
CHROMIUM_A11Y_FLAG = '--force-renderer-accessibility'
# Narrow D-Bus talk permission required by Chromium/Electron Flatpaks to query
# org.a11y.Status alongside the filtered /run/flatpak/at-spi-bus proxy.
FLATPAK_A11Y_TALK = '--talk-name=org.a11y.Bus'

# Explicitly forbidden flags/permissions: never introduced by setup.
FORBIDDEN_FLAGS = frozenset({
    '--no-sandbox',
    '--disable-setuid-sandbox',
    '--disable-seccomp-filter-sandbox',
    '--disable-namespace-sandbox',
})

# Generic toolkit markers checked against executable / package contents (never app names).
_ELECTRON_CHROMIUM_EXE_MARKERS = ('chrome', 'chromium', 'electron')
_QT_LIB_MARKERS = ('libQt5', 'libQt6', 'Qt6Widgets', 'Qt5Widgets')
_GTK_LIB_MARKERS = ('libgtk-3', 'libgtk-4')


def _safe_desktop_id(desktop_id):
    if not isinstance(desktop_id, str):
        return None
    name = desktop_id if desktop_id.endswith('.desktop') else desktop_id + '.desktop'
    if not DESKTOP_ID_RE.fullmatch(name) or '..' in name or '/' in name or '\\' in name:
        return None
    return name


def _safe_flatpak_id(app_id):
    if not isinstance(app_id, str) or not FLATPAK_ID_RE.fullmatch(app_id):
        return None
    if '..' in app_id or '/' in app_id:
        return None
    return app_id


def _is_under(path, root):
    try:
        resolved = Path(path).resolve(strict=False)
        base = Path(root).resolve(strict=False)
        resolved.relative_to(base)
        return True
    except (OSError, ValueError, RuntimeError):
        return False


def _read_bounded_proc(path, limit):
    try:
        with open(path, 'rb') as fh:
            return fh.read(limit + 1)[:limit]
    except OSError:
        return b''


def _read_regular_file(path, limit=MAX_DESKTOP_BYTES):
    """Read a regular file without following a final symlink."""
    flags = os.O_RDONLY | os.O_NOFOLLOW | os.O_CLOEXEC | os.O_NONBLOCK
    try:
        fd = os.open(path, flags)
    except OSError:
        return None
    try:
        info = os.fstat(fd)
        if not stat.S_ISREG(info.st_mode) or info.st_size > limit:
            return None
        data = bytearray()
        while len(data) < limit + 1:
            chunk = os.read(fd, min(16384, limit + 1 - len(data)))
            if not chunk:
                break
            data.extend(chunk)
        if len(data) > limit:
            return None
        return bytes(data)
    except OSError:
        return None
    finally:
        os.close(fd)


def _user_applications_dir(env=None):
    environ = os.environ if env is None else env
    xdg = environ.get('XDG_DATA_HOME')
    if xdg and os.path.isabs(xdg):
        return Path(xdg) / 'applications'
    home = environ.get('HOME')
    if home and os.path.isabs(home):
        return Path(home) / '.local' / 'share' / 'applications'
    return None


def _application_search_dirs(env=None):
    environ = os.environ if env is None else env
    dirs = []
    user_dir = _user_applications_dir(environ)
    if user_dir is not None:
        dirs.append(('user', user_dir))
    raw_dirs = environ.get('XDG_DATA_DIRS', '/usr/local/share:/usr/share')
    home = environ.get('HOME', '')
    extra = []
    if home and os.path.isabs(home):
        extra.append(os.path.join(home, '.local', 'share', 'flatpak', 'exports', 'share'))
    extra.append('/var/lib/flatpak/exports/share')
    for part in list(raw_dirs.split(':')) + extra:
        if part and os.path.isabs(part):
            p = Path(part) / 'applications'
            if p not in [d for _, d in dirs]:
                dirs.append(('system', p))
    return dirs


def detect_packaging(pid, proc=Path('/proc')):
    """Identify packaging format and sandbox details from /proc/<pid>."""
    info = {
        'packaging': 'unknown',
        'flatpak_id': None,
        'flatpak_commit': None,
        'has_flatpak_atspi_bus': None,
        'appimage_path': None,
        'exe_dir': None,
    }
    if type(pid) is not int or pid <= 0:
        return info
    root = proc / str(pid)
    # 1. Flatpak (via .flatpak-info in mount namespace).
    fp_info = root / 'root' / '.flatpak-info'
    fp_bytes = _read_regular_file(fp_info)
    if fp_bytes is not None:
        cfg = configparser.ConfigParser(interpolation=None)
        try:
            cfg.read_string(fp_bytes.decode('utf-8'))
            if cfg.has_section('Application'):
                raw_name = cfg.get('Application', 'name', fallback='')
                fp_id = _safe_flatpak_id(raw_name)
                if fp_id:
                    info['packaging'] = 'flatpak'
                    info['flatpak_id'] = fp_id
                    commit = cfg.get('Instance', 'app-commit', fallback='')
                    if re.fullmatch(r'[a-f0-9]{64}', commit):
                        info['flatpak_commit'] = commit
                    atspi = root / 'root' / 'run' / 'flatpak' / 'at-spi-bus'
                    try:
                        st = atspi.stat()
                        info['has_flatpak_atspi_bus'] = stat.S_ISSOCK(st.st_mode)
                    except OSError:
                        info['has_flatpak_atspi_bus'] = False
                    # Resolve toolkit artifacts inside the process mount namespace.
                    try:
                        exe = os.readlink(root / 'exe')
                        if os.path.isabs(exe) and not exe.endswith(' (deleted)'):
                            info['exe_dir'] = str(root / 'root' / exe.lstrip('/')).rsplit('/', 1)[0]
                    except OSError:
                        pass
                    return info
        except (OSError, UnicodeError, configparser.Error):
            pass

    # 2. AppImage (via APPIMAGE env var or /tmp/.mount_ path).
    environ_raw = _read_bounded_proc(root / 'environ', MAX_ENVIRON_BYTES)
    if environ_raw:
        for entry in environ_raw.split(b'\x00'):
            if entry.startswith(b'APPIMAGE='):
                try:
                    appimage = entry[9:].decode('utf-8')
                    if os.path.isabs(appimage) and '\x00' not in appimage and '\n' not in appimage:
                        info['packaging'] = 'appimage'
                        info['appimage_path'] = appimage
                        return info
                except UnicodeDecodeError:
                    pass

    # 3. Executable path classification.
    try:
        exe = os.readlink(root / 'exe')
    except OSError:
        exe = ''
    if exe:
        info['exe_dir'] = os.path.dirname(exe)
        if exe.startswith('/tmp/.mount_'):
            info['packaging'] = 'appimage'
        elif exe.startswith('/snap/'):
            info['packaging'] = 'snap'
        elif exe.startswith(('/usr/', '/opt/', '/lib/', '/lib64/')):
            info['packaging'] = 'system'
        elif '/.local/' in exe or exe.startswith('/home/'):
            info['packaging'] = 'user'
    return info


def _has_renderer_a11y_flag(args):
    """Detect CHROMIUM_A11Y_FLAG across NUL-separated or space-joined argv[0] forms."""
    for entry in args:
        for token in entry.split():
            if token == '--':
                return False
            if token == CHROMIUM_A11Y_FLAG:
                return True
    return False


def detect_toolkit(pid, proc=Path('/proc'), exe_dir=None):
    """Detect generic UI toolkit family from runtime files and flags (never app names)."""
    if type(pid) is not int or pid <= 0:
        return 'unknown', False
    root = proc / str(pid)
    cmdline_raw = _read_bounded_proc(root / 'cmdline', MAX_CMDLINE_BYTES)
    args = [a.decode('utf-8', errors='replace') for a in cmdline_raw.split(b'\x00') if a]
    has_flag = _has_renderer_a11y_flag(args)

    try:
        exe_name = os.path.basename(os.readlink(root / 'exe')).lower()
    except OSError:
        exe_name = ''
    # Check Chromium/Electron runtime artifacts in exe directory or command line.
    if exe_dir:
        d = Path(exe_dir)
        try:
            if (d / 'resources' / 'app.asar').exists() or (d / 'chrome_crashpad_handler').exists() or (d / 'chrome_sandbox').exists():
                return 'chromium_electron', has_flag
        except OSError:
            pass
    if any(m in exe_name for m in _ELECTRON_CHROMIUM_EXE_MARKERS):
        return 'chromium_electron', has_flag
    if any(a.startswith('--type=') for a in args) or '--ozone-platform=' in ' '.join(args):
        return 'chromium_electron', has_flag

    maps_raw = _read_bounded_proc(root / 'maps', 65536).decode('utf-8', errors='ignore')
    if any(m in maps_raw for m in _GTK_LIB_MARKERS):
        return 'gtk', has_flag
    if any(m in maps_raw for m in _QT_LIB_MARKERS):
        return 'qt', has_flag
    if 'libaccesskit' in maps_raw.lower():
        return 'accesskit', has_flag
    return 'unknown', has_flag


def parse_exec_line(exec_line):
    """Parse a freedesktop Desktop Entry Exec= string into structured tokens.

    Rejects control characters and invalid quoting. Never invokes a shell.
    """
    if not isinstance(exec_line, str) or not exec_line.strip():
        return None
    if any(ord(ch) < 0x20 or ord(ch) == 0x7f for ch in exec_line):
        return None
    tokens = []
    cur = []
    in_quote = False
    i = 0
    n = len(exec_line)
    while i < n:
        ch = exec_line[i]
        if in_quote:
            if ch == '\\':
                if i + 1 >= n:
                    return None
                nxt = exec_line[i + 1]
                if nxt in ('"', '`', '$', '\\'):
                    cur.append(nxt)
                    i += 2
                else:
                    cur.append('\\')
                    cur.append(nxt)
                    i += 2
            elif ch == '"':
                in_quote = False
                i += 1
            else:
                cur.append(ch)
                i += 1
        else:
            if ch == '"':
                in_quote = True
                i += 1
            elif ch in (' ', '\t'):
                if cur:
                    tokens.append(''.join(cur))
                    cur = []
                i += 1
            elif ch == '\\':
                if i + 1 >= n:
                    return None
                cur.append(exec_line[i + 1])
                i += 2
            else:
                cur.append(ch)
                i += 1
    if in_quote:
        return None
    if cur:
        tokens.append(''.join(cur))
    if not tokens:
        return None
    return tokens


def format_exec_token(token):
    """Safely format one token according to the Desktop Entry specification."""
    if not token or any(ch in token for ch in (' ', '\t', '"', "'", '\\', '`', '$', '>', '<', '~', '|', '&', ';', '*', '?', '#', '(', ')')):
        escaped = token.replace('\\', '\\\\').replace('"', '\\"').replace('$', '\\$').replace('`', '\\`')
        return '"' + escaped + '"'
    return token


def inject_exec_flag(exec_line, flag, *, allow_env=False):
    """Insert one safe flag into the primary Exec= line while preserving all
    arguments, field codes (%u/%U/%f/%F/%i/%c/%k), and quotes.

    Refuses forbidden sandbox-weakening flags and malformed Exec= lines.
    """
    if flag != CHROMIUM_A11Y_FLAG or flag in FORBIDDEN_FLAGS:
        raise ValueError('forbidden_flag')
    tokens = parse_exec_line(exec_line)
    program_index = _exec_program_index(tokens, allow_env=allow_env)
    if program_index is None:
        raise ValueError('malformed_exec')
    for token in tokens[1:]:
        index = 0
        while index < len(token):
            if token[index] == '%':
                if index + 1 >= len(token) or token[index + 1] not in 'fFuUick%':
                    raise ValueError('unsupported_field_code')
                index += 2
            else:
                index += 1
    arguments = tokens[program_index + 1:]
    if '--' in arguments:
        arguments = arguments[:arguments.index('--')]
    if flag in arguments:
        return exec_line, False
    spans = _exec_token_spans(exec_line)
    if (len(spans) <= program_index
            or parse_exec_line(exec_line[slice(*spans[program_index])])
            != [tokens[program_index]]):
        raise ValueError('malformed_exec')
    end = spans[program_index][1]
    return exec_line[:end] + ' ' + flag + exec_line[end:], True


def rewrite_desktop_entry(raw_bytes, flag, *, allow_env=False):
    """Rewrite only the [Desktop Entry] Exec= line (and desktop action Exec= lines
    launching the same binary) while preserving icons, field codes, MimeType,
    StartupWMClass, comments, and unrelated sections verbatim.
    """
    if not isinstance(raw_bytes, bytes) or len(raw_bytes) > MAX_DESKTOP_BYTES:
        raise ValueError('invalid_desktop_entry')
    text = raw_bytes.decode('utf-8')
    if '\x00' in text:
        raise ValueError('invalid_desktop_entry')
    lines = text.splitlines(keepends=True)
    parser = _desktop_sections(raw_bytes)
    if parser is None:
        raise ValueError('malformed_desktop_entry')
    if _dbus_activatable(parser) is not False:
        raise ValueError('dbus_activatable_unsupported')
    main_program = _exec_program(
        parse_exec_line(parser.get('Desktop Entry', 'Exec', fallback='')),
        allow_env=allow_env)
    if main_program is None:
        raise ValueError('malformed_exec')
    in_relevant = False
    saw_main = False
    primary_exec = None
    changed = False
    out = []
    for line in lines:
        stripped = line.strip()
        if stripped.startswith('[') and stripped.endswith(']'):
            section = stripped[1:-1]
            in_relevant = section == 'Desktop Entry' or section.startswith('Desktop Action ')
            if section == 'Desktop Entry':
                saw_main = True
            out.append(line)
            continue
        if in_relevant and line.startswith('Exec='):
            ending = '\r\n' if line.endswith('\r\n') else ('\n' if line.endswith('\n') else '')
            body = line[5:].rstrip('\r\n')
            if section != 'Desktop Entry':
                action_program = _exec_program(parse_exec_line(body), allow_env=allow_env)
                if not _same_launcher_program(main_program, action_program):
                    out.append(line)
                    continue
            updated_exec, did_change = inject_exec_flag(body, flag, allow_env=allow_env)
            if section == 'Desktop Entry':
                primary_exec = updated_exec
            changed = changed or did_change
            out.append('Exec=' + updated_exec + ending)
            continue
        out.append(line)
    if not saw_main or primary_exec is None:
        raise ValueError('missing_desktop_exec')
    return ''.join(out).encode('utf-8'), changed


def _read_desktop_candidate(path, directory, scope):
    # Flatpak exports are normally symlinks into their own deployment.
    # Permit read-only access to this exact layout, never a user override
    # symlink or an arbitrary target. The launcher identity is checked later.
    if scope == 'system' and directory.parts[-4:] == (
            'flatpak', 'exports', 'share', 'applications') and path.is_symlink():
        try:
            resolved = path.resolve(strict=True)
            install = directory.parents[2].resolve(strict=True)
            relative = resolved.relative_to(install / 'app')
            app_id = _safe_flatpak_id(relative.parts[0])
            if (app_id and relative.parts[-4:] ==
                    ('export', 'share', 'applications', path.name)
                    and (path.name == app_id + '.desktop'
                         or path.name.startswith((app_id + '.', app_id + '-')))):
                return _read_regular_file(resolved)
        except (OSError, ValueError, RuntimeError, IndexError):
            return None
        return None
    return _read_regular_file(path) if _is_under(path, directory) else None


def find_desktop_entry(app_id, env=None, *, include_user=True):
    """Locate the effective desktop entry for app_id (user override takes priority).

    Returns (scope, desktop_id, path, raw_bytes) or None.
    """
    if not isinstance(app_id, str) or not app_id.strip():
        return None
    dirs = _application_search_dirs(env)
    if not include_user:
        dirs = [(scope, directory) for scope, directory in dirs if scope != 'user']
    candidate_names = []
    for raw in (app_id, app_id.lower()):
        safe = _safe_desktop_id(raw)
        if safe and safe not in candidate_names:
            candidate_names.append(safe)
    for name in candidate_names:
        for scope, directory in dirs:
            path = directory / name
            data = _read_desktop_candidate(path, directory, scope)
            if data is not None:
                return scope, name, path, data
    # Fallback: match StartupWMClass (bounded scan, no symlinks).
    needle = app_id.lower()
    scanned = 0
    for scope, directory in dirs:
        if not directory.is_dir():
            continue
        try:
            entries = sorted(os.listdir(directory))
        except OSError:
            continue
        for entry in entries:
            if not entry.endswith('.desktop'):
                continue
            safe = _safe_desktop_id(entry)
            if not safe:
                continue
            scanned += 1
            if scanned > MAX_DESKTOP_SCAN:
                return None
            path = directory / safe
            data = _read_desktop_candidate(path, directory, scope)
            if data is None:
                continue
            try:
                text = data.decode('utf-8')
            except UnicodeDecodeError:
                continue
            for line in text.splitlines():
                if line.startswith('StartupWMClass='):
                    if line[15:].strip().lower() == needle:
                        return scope, safe, path, data
                    break
    return None


def _backup_path(data_dir, app_id):
    folder = Path(data_dir) / 'compat'
    with private_state.folder(folder) as fd:
        os.fchmod(fd, 0o700)
    key = hashlib.sha256(app_id.encode('utf-8')).hexdigest() + '.json'
    return folder / key


def _read_backup(data_dir, app_id):
    # Only actual absence permits a new transaction. An unreadable or
    # malformed journal may be the sole copy of the original configuration.
    try:
        path = _backup_path(data_dir, app_id)
        raw = private_state.read(path, MAX_BACKUP_BYTES)
    except FileNotFoundError:
        return None
    data = json.loads(raw)
    if (not isinstance(data, dict) or data.get('schema') not in (1, COMPAT_SCHEMA)
            or data.get('appId') != app_id):
        raise ValueError('invalid_backup')
    return data


def _write_backup(data_dir, app_id, record):
    path = _backup_path(data_dir, app_id)
    raw = json.dumps(record).encode('utf-8')
    if len(raw) > MAX_BACKUP_BYTES:
        raise ValueError('backup_too_large')
    private_state.replace(path, raw)


def _remove_backup(data_dir, app_id):
    try:
        private_state.remove(_backup_path(data_dir, app_id))
    except OSError:
        pass


@contextmanager
def _setup_lock(data_dir, app_id):
    backup = _backup_path(data_dir, app_id)
    # Different window/app identifiers can resolve to the same launcher or
    # Flatpak override. Serialize all compatibility mutations in this store.
    name = '.setup.lock'
    with private_state.folder(backup.parent) as directory_fd:
        fd = os.open(name, os.O_CREAT | os.O_RDWR | os.O_NOFOLLOW |
                     os.O_CLOEXEC, 0o600, dir_fd=directory_fd)
        try:
            private_state.checked(os.fstat(fd))
            deadline = time.monotonic() + 1.0
            while True:
                try:
                    fcntl.flock(fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
                    break
                except BlockingIOError:
                    if time.monotonic() >= deadline:
                        raise TimeoutError('setup_busy')
                    time.sleep(.025)
            yield
        finally:
            fcntl.flock(fd, fcntl.LOCK_UN)
            os.close(fd)


def _private_file_state(path, limit=MAX_DESKTOP_BYTES):
    path = Path(path)
    with private_state.folder(path.parent, create=False) as directory_fd:
        try:
            info = os.stat(path.name, dir_fd=directory_fd, follow_symlinks=False)
        except FileNotFoundError:
            return False, None
        private_state.checked(info)
        if info.st_size > limit:
            raise ValueError('oversize_config')
        fd = os.open(path.name, os.O_RDONLY | os.O_NOFOLLOW |
                     os.O_CLOEXEC | os.O_NONBLOCK, dir_fd=directory_fd)
        try:
            opened = os.fstat(fd)
            private_state.checked(opened)
            if (opened.st_dev, opened.st_ino) != (info.st_dev, info.st_ino):
                raise PermissionError('config_changed')
            chunks = bytearray()
            while len(chunks) <= limit:
                chunk = os.read(fd, min(16384, limit + 1 - len(chunks)))
                if not chunk:
                    return True, bytes(chunks)
                chunks.extend(chunk)
            raise ValueError('oversize_config')
        finally:
            os.close(fd)


def _read_at(directory_fd, name):
    try:
        info = os.stat(name, dir_fd=directory_fd, follow_symlinks=False)
    except FileNotFoundError:
        return False, None
    private_state.checked(info)
    fd = os.open(name, os.O_RDONLY | os.O_NOFOLLOW | os.O_CLOEXEC |
                 os.O_NONBLOCK, dir_fd=directory_fd)
    try:
        opened = os.fstat(fd)
        private_state.checked(opened)
        if (opened.st_dev, opened.st_ino) != (info.st_dev, info.st_ino):
            raise PermissionError('config_changed')
        if opened.st_size > MAX_DESKTOP_BYTES:
            raise ValueError('oversize_config')
        data = bytearray()
        while len(data) <= MAX_DESKTOP_BYTES:
            chunk = os.read(fd, min(16384, MAX_DESKTOP_BYTES + 1 - len(data)))
            if not chunk:
                return True, bytes(data)
            data.extend(chunk)
        raise ValueError('oversize_config')
    finally:
        os.close(fd)


def _replace_if_unchanged(path, data, expected, authorize=None):
    path = Path(path)
    with private_state.folder(path.parent, create=True) as directory_fd:
        exists, current = _read_at(directory_fd, path.name)
        if current != expected or exists != (expected is not None):
            raise PermissionError('user_modified')
        name = '.gm-' + hashlib.sha256(os.urandom(32)).hexdigest()
        fd = os.open(name, os.O_WRONLY | os.O_CREAT | os.O_EXCL |
                     os.O_NOFOLLOW | os.O_CLOEXEC, 0o600, dir_fd=directory_fd)
        try:
            try:
                view = memoryview(data)
                while view:
                    written = os.write(fd, view)
                    if written <= 0:
                        raise OSError('short write')
                    view = view[written:]
                os.fsync(fd)
            finally:
                os.close(fd)
            if authorize is not None and not authorize():
                raise PermissionError('stale_request')
            exists, current = _read_at(directory_fd, path.name)
            if current != expected or exists != (expected is not None):
                raise PermissionError('user_modified')
            os.replace(name, path.name, src_dir_fd=directory_fd,
                       dst_dir_fd=directory_fd)
            os.fsync(directory_fd)
        finally:
            try:
                os.unlink(name, dir_fd=directory_fd)
            except FileNotFoundError:
                pass


def _remove_if_unchanged(path, expected, authorize=None):
    path = Path(path)
    with private_state.folder(path.parent, create=False) as directory_fd:
        if authorize is not None and not authorize():
            raise PermissionError('stale_request')
        exists, current = _read_at(directory_fd, path.name)
        if not exists or current != expected:
            raise PermissionError('user_modified')
        os.unlink(path.name, dir_fd=directory_fd)
        os.fsync(directory_fd)


def _target_is_current(target, authorize=None):
    if not isinstance(target, (tuple, list)) or len(target) != 4:
        return False
    _window_id, app_id, pid, start_time = target
    if (not isinstance(app_id, str) or not app_id
            or type(pid) is not int or pid <= 0
            or not isinstance(start_time, str) or not start_time.isdecimal()):
        return False
    try:
        return ((authorize is None or authorize())
                and compatibility._start_time(pid) == start_time)
    except Exception:
        return False


def _decode_original(record):
    encoded = record.get('originalBase64')
    if encoded is None and isinstance(record.get('originalText'), str):
        return record['originalText'].encode('utf-8')
    if not isinstance(encoded, str):
        return None
    try:
        return base64.b64decode(encoded, validate=True)
    except (ValueError, TypeError):
        return None


def _restore_snapshot_if_unchanged(path, record):
    try:
        exists, current = _private_file_state(path)
        expected = record.get('appliedSha256')
        if current is None or hashlib.sha256(current).hexdigest() != expected:
            return False
        original = _decode_original(record)
        if record.get('originalExists', record.get('existedBefore', False)):
            if original is None:
                return False
            _replace_if_unchanged(path, original, current)
        else:
            _remove_if_unchanged(path, current)
        return True
    except (OSError, ValueError, TypeError, PermissionError):
        return False


def _flatpak_override_path(fp_id, env=None):
    environ = os.environ if env is None else env
    data_home = environ.get('XDG_DATA_HOME')
    if not data_home or not os.path.isabs(data_home):
        home = environ.get('HOME')
        if not home or not os.path.isabs(home):
            return None
        data_home = os.path.join(home, '.local', 'share')
    return Path(data_home) / 'flatpak' / 'overrides' / fp_id


def _parse_flatpak_policy(text, *, strict=False):
    if not isinstance(text, str) or len(text) > MAX_DESKTOP_BYTES:
        if strict:
            raise ValueError('invalid_flatpak_policy')
        return None
    parser = configparser.RawConfigParser(interpolation=None, strict=True)
    parser.optionxform = str
    try:
        parser.read_string(text)
    except (configparser.Error, ValueError):
        if strict:
            raise ValueError('invalid_flatpak_policy')
        return None
    if not parser.has_section('Session Bus Policy'):
        return None
    value = parser.get('Session Bus Policy', 'org.a11y.Bus', fallback=None)
    if value is None:
        return None
    return value.strip().lower()


def _flatpak_show_policy(runner, fp_id):
    result = runner(['flatpak', 'override', '--user', '--show', fp_id])
    output = getattr(result, 'stdout', b'')
    if isinstance(output, bytes):
        output = output.decode('utf-8', errors='strict')
    if not isinstance(output, str):
        raise ValueError('invalid_flatpak_policy')
    if getattr(result, 'returncode', 0) != 0:
        raise ValueError('flatpak_query_failed')
    return _parse_flatpak_policy(output, strict=True)


FLATPAK_POLICY_SECTION = 'Session Bus Policy'
FLATPAK_A11Y_KEY = 'org.a11y.Bus'
# configparser's own header expression and an option expression with the
# spacing around the delimiter kept as separate groups, so the line editor
# below finds exactly what the validation parse accepted.
_KEY_SECTCRE = re.compile(r'\[(?P<header>.*)\]')
_KEY_OPTCRE = re.compile(
    r'(?P<option>.*?)(?P<gap1>\s*)(?P<vi>[=:])(?P<gap2>\s*)(?P<value>.*)$')


def _keyfile_items(text):
    """Every (section, key) -> value pair of a key file, for equivalence checks."""
    parser = configparser.RawConfigParser(interpolation=None, strict=True)
    parser.optionxform = str
    try:
        parser.read_string(text)
    except (configparser.Error, ValueError):
        raise ValueError('invalid_flatpak_override') from None
    return {(section, key): value for section in parser.sections()
            for key, value in parser.items(section)}


def _split_keyfile_lines(text):
    """Split on LF only and keep terminators; a CR stays part of its line."""
    parts = text.split('\n')
    lines = [part + '\n' for part in parts[:-1]]
    if parts[-1]:
        lines.append(parts[-1])
    return lines


def _policy_span(lines):
    """Locate org.a11y.Bus inside [Session Bus Policy].

    Returns ('replace', start, end) covering the key line and its
    continuation lines, ('insert', index) at the line after a present but
    keyless section header, or None when the section is absent.
    """
    in_policy = False
    header_index = None
    for index, line in enumerate(lines):
        value = line.strip()
        if not value or value[0] in '#;':
            continue
        header = _KEY_SECTCRE.match(value)
        if header:
            in_policy = header.group('header') == FLATPAK_POLICY_SECTION
            if in_policy:
                header_index = index
            continue
        if not in_policy:
            continue
        option = _KEY_OPTCRE.match(value)
        if option is None or option.group('option') != FLATPAK_A11Y_KEY:
            continue
        indent = len(line) - len(line.lstrip())
        end = index + 1
        while end < len(lines):
            follower = lines[end]
            stripped = follower.strip()
            if (not stripped or stripped[0] in '#;'
                    or _KEY_SECTCRE.match(stripped) or _KEY_OPTCRE.match(stripped)
                    or len(follower) - len(follower.lstrip()) <= indent):
                break
            end += 1
        return 'replace', index, end
    return ('insert', header_index + 1) if header_index is not None else None


def _policy_edit(text):
    """Change only the org.a11y.Bus line of [Session Bus Policy]; add the key
    or the section when missing. Every other byte stays as written."""
    lines = _split_keyfile_lines(text)
    newline = '\r\n' if '\r\n' in text else '\n'
    span = _policy_span(lines)
    if span is None:
        body = text if not text or text.endswith('\n') else text + newline
        return body + '[%s]%s%s=talk%s' % (
            FLATPAK_POLICY_SECTION, newline, FLATPAK_A11Y_KEY, newline)
    kind, start = span[0], span[1]
    if kind == 'insert':
        header = lines[start - 1]
        if not header.endswith('\n'):
            lines[start - 1] = header + newline
        lines.insert(start, '%s=talk%s' % (FLATPAK_A11Y_KEY, newline))
    else:
        line = lines[start]
        option = _KEY_OPTCRE.match(line.strip())
        lines[start:span[2]] = [''.join((
            line[:len(line) - len(line.lstrip())], option.group('option'),
            option.group('gap1'), '=', option.group('gap2'), 'talk',
            line[len(line.rstrip('\r\n')):]))]
    return ''.join(lines)


def _flatpak_override_normalized(original):
    """Serialize the whole file through configparser (drops comments)."""
    parser = configparser.RawConfigParser(interpolation=None, strict=True)
    parser.optionxform = str
    if original:
        try:
            parser.read_string(original.decode('utf-8'))
        except (UnicodeDecodeError, configparser.Error, ValueError):
            raise ValueError('invalid_flatpak_override')
    if not parser.has_section(FLATPAK_POLICY_SECTION):
        parser.add_section(FLATPAK_POLICY_SECTION)
    parser.set(FLATPAK_POLICY_SECTION, FLATPAK_A11Y_KEY, 'talk')
    stream = io.StringIO()
    parser.write(stream, space_around_delimiters=False)
    return stream.getvalue().encode('utf-8')


def _flatpak_override_bytes(original, fp_id):
    """Return the override with ``org.a11y.Bus=talk`` set in [Session Bus Policy].

    The file is edited in place so the comments, ordering, spacing and line
    endings the user or ``flatpak override`` wrote survive verbatim, and the
    result is verified to differ from the original in that single key. A
    layout the line editor cannot handle falls back to a normalized rewrite.
    """
    text = ''
    if original:
        try:
            text = original.decode('utf-8')
        except UnicodeDecodeError:
            raise ValueError('invalid_flatpak_override')
    items = _keyfile_items(text)
    if items.get((FLATPAK_POLICY_SECTION, FLATPAK_A11Y_KEY)) == 'talk':
        return original
    updated = _policy_edit(text)
    if updated is not None:
        expected = dict(items)
        expected[(FLATPAK_POLICY_SECTION, FLATPAK_A11Y_KEY)] = 'talk'
        try:
            if _keyfile_items(updated) == expected:
                return updated.encode('utf-8')
        except ValueError:
            pass
    return _flatpak_override_normalized(original)


def _desktop_sections(raw_bytes):
    try:
        text = raw_bytes.decode('utf-8')
        parser = configparser.RawConfigParser(interpolation=None, strict=True)
        parser.optionxform = str
        parser.read_string(text)
        if not parser.has_section('Desktop Entry'):
            return None
        return parser
    except (UnicodeDecodeError, configparser.Error, ValueError):
        return None


def _dbus_activatable(parser):
    value = parser.get('Desktop Entry', 'DBusActivatable',
                       fallback='false').strip().lower()
    return value == 'true' if value in ('true', 'false') else None


def _same_launcher_program(first, second):
    if not first or not second:
        return False
    if first == second:
        return True
    try:
        return os.path.samefile(first, second)
    except OSError:
        return False


def _exec_program_index(tokens, *, allow_env=False):
    if not tokens or not tokens[0] or '%' in tokens[0]:
        return None
    index = 0
    if os.path.basename(tokens[0]) == 'env':
        # Only system env, plain assignments and an absolute executable.
        if (not allow_env or not os.path.isabs(tokens[0])
                or not _same_launcher_program('/usr/bin/env', tokens[0])):
            return None
        index = 1
        if index < len(tokens) and tokens[index] == '--':
            index += 1
        while index < len(tokens) and re.fullmatch(
                r'[A-Za-z_][A-Za-z0-9_]*=.*', tokens[index]):
            index += 1
        if index >= len(tokens):
            return None
    program = tokens[index]
    if not program or '%' in program or not os.path.isabs(program):
        return None
    if os.path.basename(program) in (
            'env', 'flatpak', 'snap', 'sh', 'bash', 'dash', 'zsh',
            'fish', 'python', 'python2', 'python3', 'perl', 'ruby',
            'busybox', 'gtk-launch', 'gio', 'systemd-run'):
        return None
    return index


def _exec_program(tokens, *, allow_env=False):
    index = _exec_program_index(tokens, allow_env=allow_env)
    return tokens[index] if index is not None else None


def _same_process_executable(program, pid, proc):
    if not program or not os.path.isabs(program):
        return False
    try:
        actual = os.stat(proc / str(pid) / 'exe')
        launcher = os.stat(program)
        return (actual.st_dev, actual.st_ino) == (launcher.st_dev, launcher.st_ino)
    except OSError:
        return False


def _flatpak_run_app_index(tokens, env=None):
    if not tokens or os.path.basename(tokens[0]) != 'flatpak':
        return None
    environ = os.environ if env is None else env
    flatpak_path = shutil.which('flatpak', path=environ.get('PATH'))
    if not flatpak_path:
        return None
    cmd = tokens[0]
    if os.path.isabs(cmd):
        resolved_cmd = cmd
    elif '/' not in cmd and os.sep not in cmd and (not os.altsep or os.altsep not in cmd):
        # Accept bare `flatpak run ...` exported by Flathub/Debian/Arch/Ubuntu/Mint.
        resolved_cmd = flatpak_path
    else:
        # Reject relative paths such as `./flatpak`.
        return None
    if os.path.realpath(resolved_cmd) != os.path.realpath(flatpak_path):
        return None
    if len(tokens) < 3 or tokens[1] != 'run':
        return None
    takes_value = {'--branch', '--arch', '--command', '--cwd',
                   '--installation', '--no-talk-name', '--no-system-talk-name'}
    flags = {'--devel', '--die-with-parent', '--no-a11y-bus',
             '--a11y-bus', '--file-forwarding', '--user', '--system'}
    index = 2
    while index < len(tokens):
        token = tokens[index]
        if not token.startswith('-'):
            return index if _safe_flatpak_id(token) else None
        if token == FLATPAK_A11Y_TALK:
            index += 1
            continue
        option = token.split('=', 1)[0]
        if '=' in token:
            if option not in takes_value:
                return None
        elif option in takes_value:
            index += 1
            if index >= len(tokens) or not tokens[index] or tokens[index].startswith('-'):
                return None
        elif option not in flags:
            return None
        index += 1
    return None


def _flatpak_run_app(tokens, env=None):
    index = _flatpak_run_app_index(tokens, env)
    return tokens[index] if index is not None else None


def _exec_token_spans(line):
    """Locate original token boundaries without reserializing arguments."""
    spans = []
    start = None
    quoted = escaped = False
    for index, ch in enumerate(line):
        if start is None:
            if ch in (' ', '\t'):
                continue
            start = index
        if escaped:
            escaped = False
        elif ch == '\\':
            escaped = True
        elif ch == '"':
            quoted = not quoted
        elif not quoted and ch in (' ', '\t'):
            spans.append((start, index))
            start = None
    if quoted or escaped:
        raise ValueError('malformed_exec')
    if start is not None:
        spans.append((start, len(line)))
    return spans


def _flatpak_command(tokens, index):
    for pos, token in enumerate(tokens[2:index], 2):
        if token.startswith('--command='):
            return token.split('=', 1)[1]
        if token == '--command':
            return tokens[pos + 1]
    return None


def _inject_flatpak_accessibility(line, app_id, *, enable_bus, renderer, env):
    tokens = parse_exec_line(line) or []
    index = _flatpak_run_app_index(tokens, env)
    if index is None or tokens[index] != app_id:
        raise ValueError('flatpak_launcher_unverified')
    spans = _exec_token_spans(line)
    if len(spans) <= index or parse_exec_line(line[slice(*spans[index])]) != [app_id]:
        raise ValueError('malformed_exec')
    changes = []
    prefix = tokens[2:index]
    prefix_inserts = []
    if enable_bus:
        for pos in range(2, index):
            if tokens[pos] == '--no-a11y-bus':
                start, end = spans[pos]
                if parse_exec_line(line[start:end]) != ['--no-a11y-bus']:
                    raise ValueError('malformed_exec')
                changes.append((start, end, '--a11y-bus'))
        if '--a11y-bus' not in prefix and '--no-a11y-bus' not in prefix:
            prefix_inserts.append('--a11y-bus')
    if renderer and FLATPAK_A11Y_TALK not in prefix:
        prefix_inserts.append(FLATPAK_A11Y_TALK)
    if prefix_inserts:
        start = spans[index][0]
        changes.append((start, start, ' '.join(prefix_inserts) + ' '))
    tail = tokens[index + 1:]
    if '--' in tail:
        tail = tail[:tail.index('--')]
    if renderer and CHROMIUM_A11Y_FLAG not in tail:
        end = spans[index][1]
        changes.append((end, end, ' ' + CHROMIUM_A11Y_FLAG))
    for start, end, replacement in sorted(changes, reverse=True):
        line = line[:start] + replacement + line[end:]
    return line


def rewrite_flatpak_desktop_entry(raw_bytes, app_id, *, enable_bus, renderer, env=None):
    parser = _desktop_sections(raw_bytes)
    if parser is None or _dbus_activatable(parser) is not False:
        raise ValueError('flatpak_launcher_unverified')
    main = parse_exec_line(parser.get('Desktop Entry', 'Exec', fallback='')) or []
    index = _flatpak_run_app_index(main, env)
    if index is None or main[index] != app_id:
        raise ValueError('flatpak_launcher_unverified')
    main_command = _flatpak_command(main, index)
    out = []
    section = ''
    saw_main = changed = False
    for line in raw_bytes.decode('utf-8').splitlines(keepends=True):
        stripped = line.strip()
        if stripped.startswith('[') and stripped.endswith(']'):
            section = stripped[1:-1]
        if (line.startswith('Exec=') and
                (section == 'Desktop Entry' or section.startswith('Desktop Action '))):
            body = line[5:].rstrip('\r\n')
            ending = line[5 + len(body):]
            tokens = parse_exec_line(body) or []
            pos = _flatpak_run_app_index(tokens, env)
            if pos is None or tokens[pos] != app_id:
                raise ValueError('flatpak_launcher_unverified')
            if section == 'Desktop Entry':
                saw_main = True
            updated = _inject_flatpak_accessibility(
                body, app_id, enable_bus=enable_bus,
                renderer=renderer and _flatpak_command(tokens, pos) == main_command,
                env=env)
            changed = changed or updated != body
            line = 'Exec=' + updated + ending
        out.append(line)
    if not saw_main:
        raise ValueError('missing_desktop_exec')
    return ''.join(out).encode('utf-8'), changed


def _flatpak_desktop_supported(package, toolkit, host_bus):
    socket_available = package.get('has_flatpak_atspi_bus') is True
    return bool((socket_available and toolkit == 'chromium_electron')
                or (not socket_available and host_bus))


def _desktop_launcher_identity(raw_bytes, target, package, proc, env=None):
    parser = _desktop_sections(raw_bytes)
    if parser is None:
        return None
    if _dbus_activatable(parser) is not False:
        return None
    main_exec = parser.get('Desktop Entry', 'Exec', fallback='')
    main_tokens = parse_exec_line(main_exec)
    if not main_tokens:
        return None
    if package.get('packaging') == 'flatpak':
        if _flatpak_run_app(main_tokens, env) != package.get('flatpak_id'):
            return None
        for section in parser.sections():
            if section.startswith('Desktop Action '):
                action = parser.get(section, 'Exec', fallback='')
                if (not action or
                        _flatpak_run_app(parse_exec_line(action) or [], env)
                        != package.get('flatpak_id')):
                    return None
        return 'flatpak'
    program = _exec_program(main_tokens, allow_env=True)
    if not _same_process_executable(program, target[2], proc):
        return None
    return program


def _a11y_status(session_bus):
    """Query AT-SPI bus availability and IsEnabled without mutating anything."""
    if session_bus is None:
        return False, None
    try:
        a11y = session_bus.get_object('org.a11y.Bus', '/org/a11y/bus', introspect=False)
        props = session_bus.get_object('org.a11y.Bus', '/org/a11y/bus', introspect=False)
        import dbus
        addr = dbus.Interface(a11y, 'org.a11y.Bus').GetAddress(timeout=.35)
        if not addr:
            return False, None
        enabled = bool(dbus.Interface(props, 'org.freedesktop.DBus.Properties').Get(
            'org.a11y.Status', 'IsEnabled', timeout=.35))
        return True, enabled
    except Exception:
        return False, None


def try_runtime_a11y_activation(session_bus, authorize=None):
    """Request org.a11y.Status.IsEnabled=True on the session AT-SPI bus.

    Never enables ScreenReaderEnabled and never writes files itself. The
    daemon does not record a prior value: since at-spi2-core 2.54 the launcher
    also saves IsEnabled in org.gnome.desktop.interface toolkit-accessibility
    where that GNOME schema exists, so the result must not promise that the
    change is limited to this session.
    """
    if session_bus is None:
        return {'ok': False, 'error': 'bus_unavailable'}
    try:
        import dbus
        props = session_bus.get_object('org.a11y.Bus', '/org/a11y/bus', introspect=False)
        iface = dbus.Interface(props, 'org.freedesktop.DBus.Properties')
        if authorize is not None and not authorize():
            return {'ok': False, 'error': 'stale_request'}
        try:
            value = dbus.Boolean(True, variant_level=1)
        except TypeError:
            value = dbus.Boolean(True)
        iface.Set('org.a11y.Status', 'IsEnabled', value, signature='ssv', timeout=.5)
        enabled = bool(iface.Get('org.a11y.Status', 'IsEnabled', timeout=.35))
        return {'ok': enabled, 'a11yEnabled': enabled, 'scope': 'all_applications'}
    except Exception:
        return {'ok': False, 'error': 'a11y_activation_failed'}


def _invalid_assessment(reason, has_native_menu=False):
    return {
        'status': 'unknown',
        'reason': reason,
        'packaging': 'unknown',
        'toolkit': 'unknown',
        'nativeMenuAvailable': bool(has_native_menu),
        'a11yBusAvailable': False,
        'a11yEnabled': None,
        'sandboxBlocked': False,
        'runtimeActivatable': False,
        'setupSupported': False,
        'setupMethod': 'none',
        'setupApplied': False,
        'restartRequired': False,
        'userModified': False,
        'functionalityVerified': False,
    }


def _launcher_for_target(target, package, env, proc):
    found = find_desktop_entry(target[1], env=env)
    if found is None and package.get('packaging') == 'flatpak':
        found = find_desktop_entry(package.get('flatpak_id'), env=env)
    if found is None:
        return None
    scope, desktop_id, path, raw = found
    identity = _desktop_launcher_identity(raw, target, package, proc, env)
    if identity is None:
        return None
    return scope, desktop_id, path, raw, identity


def _backup_file_state(data_dir, app_id, backup, env):
    method = backup.get('method')
    if method == 'desktop_entry':
        desktop_id = _safe_desktop_id(backup.get('desktopId'))
        user_dir = _user_applications_dir(env)
        if not desktop_id or user_dir is None:
            return False, False, None
        path = user_dir / desktop_id
    elif method == 'flatpak_override':
        fp_id = _safe_flatpak_id(backup.get('flatpakId'))
        path = _flatpak_override_path(fp_id, env) if fp_id else None
        if path is None:
            return False, False, None
    else:
        return False, False, None
    try:
        exists, current = _private_file_state(path)
    except FileNotFoundError:
        exists, current = False, None
    matches_applied = (
        exists and current is not None
        and hashlib.sha256(current).hexdigest() == backup.get('appliedSha256')
    )
    original = _decode_original(backup)
    matches_original = (
        exists == bool(backup.get(
            'originalExists', backup.get('existedBefore', False)))
        and (not exists or (original is not None and current == original))
    )
    return matches_applied, matches_original, path


def _outdated_launcher(backup, build, env):
    if backup.get('method') != 'desktop_entry':
        return False
    if backup.get('build') and build and backup['build'] != build:
        return True
    if backup.get('sourceScope') == 'system' and backup.get('sourceSha256'):
        found = find_desktop_entry(backup.get('desktopId'), env=env, include_user=False)
        return (not found or found[1] != backup.get('desktopId')
                or hashlib.sha256(found[3]).hexdigest() != backup['sourceSha256'])
    return False


def assess_compatibility(data_dir, target, *, has_native_menu=False, has_menu=False,
                         session_bus=None, env=None, proc=Path('/proc'),
                         flatpak_runner=None):
    """Assess available mechanisms; only a live menu verifies functionality."""
    if not _target_is_current(target):
        return _invalid_assessment('No verified focused application', has_native_menu)
    _wid, app_id, pid, _start_time = target
    build = compatibility.application_build(target)
    pkg = detect_packaging(pid, proc=proc)
    toolkit, has_flag = detect_toolkit(pid, proc=proc, exe_dir=pkg.get('exe_dir'))
    a11y_bus, a11y_enabled = _a11y_status(session_bus)
    try:
        backup = _read_backup(data_dir, app_id) if data_dir else None
    except (OSError, ValueError, TypeError):
        result = _invalid_assessment('Compatibility recovery record is unreadable')
        result.update(appId=app_id, status='recovery_required')
        return result
    launcher = _launcher_for_target(target, pkg, env, proc)
    sandbox_blocked = (
        pkg['packaging'] == 'flatpak'
        and pkg.get('has_flatpak_atspi_bus') is not True
    )
    setup_method = 'none'
    setup_supported = False
    if pkg['packaging'] == 'flatpak' and pkg.get('flatpak_id') and launcher:
        if _flatpak_desktop_supported(pkg, toolkit, a11y_bus):
            setup_method = 'desktop_entry'
            setup_supported = True
        else:
            setup_method = 'flatpak_override'
            setup_supported = bool(
                pkg.get('has_flatpak_atspi_bus') is True
                and (shutil.which('flatpak') or flatpak_runner)
            )
    elif toolkit == 'chromium_electron' and pkg['packaging'] != 'flatpak' and launcher:
        setup_method = 'desktop_entry'
        setup_supported = True

    setup_applied = backup is not None
    user_modified = False
    outdated = False
    recoverable_backup = backup is not None
    if backup is not None:
        setup_method = backup.get('method', setup_method)
        if backup.get('schema') == 1 and backup.get('method') == 'flatpak_override':
            setup_supported = False
            setup_applied = False
            recoverable_backup = False
        else:
            try:
                applied, original, _path = _backup_file_state(data_dir, app_id, backup, env)
            except (OSError, ValueError, TypeError):
                result = _invalid_assessment('Compatibility configuration is unreadable or unsafe')
                result.update(appId=app_id, status='recovery_required')
                return result
            user_modified = not applied and not original
            outdated = applied and _outdated_launcher(backup, build, env)
            if backup.get('state') == 'prepared' and original:
                recoverable_backup = False
            setup_supported = setup_supported and not user_modified

    runtime_activatable = bool(
        not has_menu and a11y_bus and a11y_enabled is False
    )
    restart_required = bool(
        setup_applied and not has_menu
        and ((setup_method == 'flatpak_override'
              and backup.get('targetStartTime', _start_time) == _start_time)
             or (setup_method == 'desktop_entry'
                 and (backup.get('targetStartTime') == _start_time
                      if pkg['packaging'] == 'flatpak' else not has_flag)))
    )
    functionality_verified = bool(has_menu)
    if backup is not None and backup.get('schema') == 1 and backup.get('method') == 'flatpak_override':
        status, reason = 'recovery_required', 'Previous Flatpak setup has no exact restore record'
    elif user_modified:
        status, reason = 'user_modified', 'Configuration changed outside Global Menu'
    elif backup is not None and backup.get('state') == 'prepared':
        status, reason = 'recovery_required', 'Setup was interrupted; restore or retry to recover'
    elif outdated:
        status, reason = 'update_required', 'Application or system launcher changed; restore and reconfigure'
    elif functionality_verified:
        status, reason = 'ready', 'A live application menu was verified'
    elif restart_required:
        status, reason = 'restart_required', 'Restart the application, then verify its live menu'
    elif setup_applied:
        status, reason = 'verification_required', 'Setup is present; menu functionality is not verified'
    elif runtime_activatable:
        status, reason = 'runtime_available', 'Accessibility can be enabled for every application'
    elif (pkg['packaging'] == 'flatpak' and pkg.get('has_flatpak_atspi_bus') is not True
          and not setup_supported):
        status, reason = 'unsupported', (
            'The Flatpak AT-SPI socket is unavailable; bus permission alone is insufficient'
        )
    elif setup_supported and setup_method == 'flatpak_override':
        status, reason = 'setup_available', (
            'Grant app-specific AT-SPI bus access, then verify a live menu after restart'
        )
    elif setup_supported and setup_method == 'desktop_entry':
        status, reason = 'setup_available', (
            'Configure the verified Flatpak launcher for accessibility; restart and verify its menu'
            if pkg['packaging'] == 'flatpak' else
            'Add the accessibility flag to the verified user launcher')
    elif toolkit == 'chromium_electron' and pkg['packaging'] != 'flatpak' and not launcher:
        status, reason = 'unsupported', (
            'Launcher executable could not be matched to the running process '
            '(wrapper scripts, AppImages, and Snaps are not modified automatically)'
        )
    else:
        status, reason = 'unsupported', 'No verified automatic compatibility setup is available'

    return {
        'appId': app_id,
        'build': build or '',
        'packaging': pkg['packaging'],
        'toolkit': toolkit,
        'nativeMenuAvailable': bool(has_native_menu and has_menu),
        'a11yBusAvailable': a11y_bus,
        'a11yEnabled': a11y_enabled,
        'sandboxBlocked': sandbox_blocked,
        'flatpakAtspiSocketAvailable': pkg.get('has_flatpak_atspi_bus'),
        'runtimeActivatable': runtime_activatable,
        'runtimeActivationScope': 'all_applications',
        'setupSupported': setup_supported,
        'setupMethod': setup_method,
        'setupApplied': setup_applied and recoverable_backup,
        'restartRequired': restart_required,
        'userModified': user_modified,
        'outdatedLauncher': outdated,
        'functionalityVerified': functionality_verified,
        'status': status,
        'reason': reason,
    }


def _encode_original(original):
    return base64.b64encode(original or b'').decode('ascii')


def _flatpak_record(app_id, build, fp_id, target_start_time,
                    original_exists, original, applied):
    return {
        'schema': COMPAT_SCHEMA,
        'appId': app_id,
        'build': build,
        'method': 'flatpak_override',
        'flatpakId': fp_id,
        'targetStartTime': target_start_time,
        'originalExists': original_exists,
        'originalBase64': _encode_original(original),
        'appliedSha256': hashlib.sha256(applied).hexdigest(),
        'state': 'prepared',
        'appliedAt': int(time.time()),
    }


def _apply_flatpak(data_dir, target, package, launcher, build, *, env, proc,
                   authorize, runner):
    app_id = target[1]
    fp_id = _safe_flatpak_id(package.get('flatpak_id'))
    if not fp_id or launcher[4] != 'flatpak':
        return {'ok': False, 'error': 'flatpak_launcher_unverified'}
    if package.get('has_flatpak_atspi_bus') is not True:
        return {'ok': False, 'error': 'flatpak_atspi_unavailable'}
    if not runner:
        runner = lambda argv: subprocess.CompletedProcess(
            argv, 0, stdout=compatibility.bounded_output(
                argv, timeout=5.0, limit=MAX_DESKTOP_BYTES))
    try:
        policy = _flatpak_show_policy(runner, fp_id)
        if policy == 'talk':
            return {'ok': True, 'status': 'already_present',
                    'method': 'flatpak_override', 'restartRequired': False}
        path = _flatpak_override_path(fp_id, env)
        if path is None:
            return {'ok': False, 'error': 'unsafe_path'}
        with private_state.folder(path.parent, create=True):
            original_exists, original = _private_file_state(path)
        updated = _flatpak_override_bytes(original or b'', fp_id)
        backup = _read_backup(data_dir, app_id)
        if backup is not None:
            if backup.get('method') != 'flatpak_override':
                return {'ok': False, 'error': 'other_setup_active'}
            if backup.get('schema') == 1:
                return {'ok': False, 'error': 'legacy_backup_unrecoverable'}
            applied, original_state, _ = _backup_file_state(data_dir, app_id, backup, env)
            if applied and backup.get('method') == 'flatpak_override':
                if backup.get('state') == 'prepared':
                    backup['state'] = 'applied'
                    _write_backup(data_dir, app_id, backup)
                return {'ok': True, 'status': 'already_applied',
                        'method': 'flatpak_override', 'restartRequired': True}
            if not original_state:
                return {'ok': False, 'error': 'user_modified'}
            _remove_backup(data_dir, app_id)
        record = _flatpak_record(
            app_id, build, fp_id, target[3], original_exists, original, updated)
        if not _target_is_current(target, authorize):
            return {'ok': False, 'error': 'stale_request'}
        _write_backup(data_dir, app_id, record)
        try:
            latest_package = detect_packaging(target[2], proc=proc)
            if (latest_package.get('packaging') != 'flatpak'
                    or latest_package.get('flatpak_id') != fp_id
                    or latest_package.get('has_flatpak_atspi_bus') is not True):
                _remove_backup(data_dir, app_id)
                return {'ok': False, 'error': 'flatpak_atspi_unavailable'}
            if not _target_is_current(target, authorize):
                _remove_backup(data_dir, app_id)
                return {'ok': False, 'error': 'stale_request'}
            _replace_if_unchanged(
                path, updated, original if original_exists else None,
                authorize=lambda: _target_is_current(target, authorize))
            actual_policy = _flatpak_show_policy(runner, fp_id)
            if actual_policy != 'talk':
                raise ValueError('flatpak_access_unverified')
        except Exception as exc:
            if _restore_snapshot_if_unchanged(path, record):
                _remove_backup(data_dir, app_id)
                return {'ok': False, 'error': (
                    'flatpak_access_unverified' if isinstance(exc, ValueError)
                    else 'flatpak_override_failed'
                )}
            try:
                exists_now, current_now = _private_file_state(path)
                original_matches = (
                    exists_now == original_exists
                    and (not original_exists or current_now == original)
                )
            except (OSError, ValueError):
                original_matches = False
            if original_matches:
                _remove_backup(data_dir, app_id)
                return {'ok': False, 'error': (
                    'stale_request' if str(exc) == 'stale_request'
                    else 'flatpak_override_failed')}
            return {'ok': False, 'error': 'recovery_required'}
        record['state'] = 'applied'
        try:
            _write_backup(data_dir, app_id, record)
        except Exception:
            return {'ok': False, 'error': 'recovery_required'}
        return {'ok': True, 'status': 'applied', 'method': 'flatpak_override',
                'restartRequired': True, 'functionalityVerified': False}
    except (OSError, subprocess.SubprocessError, ValueError, configparser.Error,
            compatibility.Refused):
        return {'ok': False, 'error': 'flatpak_override_failed'}


def apply_setup(data_dir, target, *, env=None, proc=Path('/proc'),
                flatpak_runner=None, authorize=None, session_bus=None):
    """Apply a user-approved setup only for the still-authorized process."""
    if not _target_is_current(target, authorize):
        return {'ok': False, 'error': 'no_verified_target'}
    _wid, app_id, pid, _start = target
    try:
        with _setup_lock(data_dir, app_id):
            if not _target_is_current(target, authorize):
                return {'ok': False, 'error': 'stale_request'}
            build = compatibility.application_build(target) or ''
            package = detect_packaging(pid, proc=proc)
            toolkit, _has_flag = detect_toolkit(pid, proc=proc,
                                                exe_dir=package.get('exe_dir'))
            launcher = _launcher_for_target(target, package, env, proc)
            if launcher is None:
                return {'ok': False, 'error': 'launcher_identity_unverified'}
            flatpak_desktop = False
            if package['packaging'] == 'flatpak':
                previous = _read_backup(data_dir, app_id)
                flatpak_desktop = (
                    (not previous or previous.get('method') == 'desktop_entry')
                    and _flatpak_desktop_supported(
                        package, toolkit, _a11y_status(session_bus)[0]))
                if not flatpak_desktop:
                    return _apply_flatpak(
                        data_dir, target, package, launcher, build,
                        env=env, proc=proc, authorize=authorize,
                        runner=flatpak_runner)
            elif toolkit != 'chromium_electron':
                return {'ok': False, 'error': 'setup_unsupported'}

            scope, desktop_id, source_path, raw_bytes, _identity = launcher
            user_dir = _user_applications_dir(env)
            if user_dir is None:
                return {'ok': False, 'error': 'missing_user_data_dir'}
            override_path = user_dir / desktop_id
            with private_state.folder(user_dir, create=True):
                original_exists, original = _private_file_state(override_path)
            existing = _read_backup(data_dir, app_id)
            if existing is not None:
                if existing.get('method') != 'desktop_entry':
                    return {'ok': False, 'error': 'other_setup_active'}
                if (existing.get('schema') == 1
                        and existing.get('method') == 'desktop_entry'):
                    old = _read_regular_file(override_path)
                    if old is not None and hashlib.sha256(old).hexdigest() == existing.get('appliedSha256'):
                        return {'ok': True, 'status': 'already_applied',
                                'method': 'desktop_entry', 'restartRequired': True}
                    return {'ok': False, 'error': 'user_modified'}
                else:
                    applied, original_state, _ = _backup_file_state(
                        data_dir, app_id, existing, env)
                    if applied and existing.get('method') == 'desktop_entry':
                        if existing.get('state') == 'prepared':
                            existing['state'] = 'applied'
                            _write_backup(data_dir, app_id, existing)
                        return {'ok': True, 'status': 'already_applied',
                                'method': 'desktop_entry', 'restartRequired': True}
                    if not original_state:
                        return {'ok': False, 'error': 'user_modified'}
                    _remove_backup(data_dir, app_id)
            if flatpak_desktop:
                rewritten, changed = rewrite_flatpak_desktop_entry(
                    raw_bytes, package['flatpak_id'],
                    enable_bus=package.get('has_flatpak_atspi_bus') is not True,
                    renderer=toolkit == 'chromium_electron', env=env)
            else:
                rewritten, changed = rewrite_desktop_entry(
                    raw_bytes, CHROMIUM_A11Y_FLAG, allow_env=True)
            if not changed:
                return {'ok': True, 'status': 'already_present',
                        'method': 'desktop_entry', 'restartRequired': False}
            original = original if original_exists else None
            record = {
                'schema': COMPAT_SCHEMA,
                'appId': app_id,
                'build': build,
                'method': 'desktop_entry',
                'desktopId': desktop_id,
                'sourceScope': scope,
                'sourceSha256': hashlib.sha256(raw_bytes).hexdigest(),
                'flatpakId': package.get('flatpak_id') if flatpak_desktop else None,
                'targetStartTime': target[3],
                'originalExists': original_exists,
                'originalBase64': _encode_original(original),
                'appliedSha256': hashlib.sha256(rewritten).hexdigest(),
                'state': 'prepared',
                'appliedAt': int(time.time()),
            }
            if not _target_is_current(target, authorize):
                return {'ok': False, 'error': 'stale_request'}
            _write_backup(data_dir, app_id, record)
            try:
                latest_package = detect_packaging(pid, proc=proc)
                latest = _launcher_for_target(target, latest_package, env, proc)
                if (not latest or latest[2] != source_path
                        or latest[3] != raw_bytes or latest[4] != launcher[4]
                        or latest_package.get('flatpak_id') != package.get('flatpak_id')):
                    raise PermissionError('launcher_changed')
                if not _target_is_current(target, authorize):
                    raise PermissionError('stale_request')
                _replace_if_unchanged(
                    override_path, rewritten, original,
                    authorize=lambda: _target_is_current(target, authorize))
            except Exception as exc:
                if _restore_snapshot_if_unchanged(override_path, record):
                    _remove_backup(data_dir, app_id)
                else:
                    try:
                        exists_now, current_now = _private_file_state(override_path)
                        original_matches = (
                            exists_now == original_exists
                            and (not original_exists or current_now == original)
                        )
                    except (OSError, ValueError):
                        original_matches = False
                    if original_matches:
                        _remove_backup(data_dir, app_id)
                    else:
                        return {'ok': False, 'error': 'recovery_required'}
                return {'ok': False, 'error': (
                    'stale_request' if str(exc) == 'stale_request'
                    else 'user_modified' if str(exc) == 'user_modified'
                    else 'write_failed'
                )}
            record['state'] = 'applied'
            try:
                _write_backup(data_dir, app_id, record)
            except Exception:
                return {'ok': False, 'error': 'recovery_required'}
            return {'ok': True, 'status': 'applied', 'method': 'desktop_entry',
                    'restartRequired': True, 'functionalityVerified': False}
    except PermissionError as exc:
        return {'ok': False, 'error': str(exc) if str(exc) in
                ('user_modified', 'stale_request') else 'unsafe_path'}
    except (OSError, ValueError, TypeError, configparser.Error) as exc:
        return {'ok': False, 'error': str(exc) if str(exc) in
                ('setup_busy', 'malformed_exec', 'unsupported_field_code',
                 'dbus_activatable_unsupported', 'unsupported_desktop_action')
                else 'setup_failed'}


def restore_setup(data_dir, target, *, env=None, proc=Path('/proc'),
                  authorize=None):
    """Restore exact prior bytes only while the target and applied state match."""
    if not _target_is_current(target, authorize):
        return {'ok': False, 'error': 'no_verified_target'}
    app_id = target[1]
    try:
        with _setup_lock(data_dir, app_id):
            if not _target_is_current(target, authorize):
                return {'ok': False, 'error': 'stale_request'}
            backup = _read_backup(data_dir, app_id)
            if backup is None:
                return {'ok': False, 'error': 'no_backup'}
            if backup.get('schema') == 1 and backup.get('method') == 'flatpak_override':
                return {'ok': False, 'error': 'legacy_backup_unrecoverable'}
            package = detect_packaging(target[2], proc=proc)
            launcher = _launcher_for_target(target, package, env, proc)
            if (launcher is None and backup.get('method') == 'desktop_entry'
                    and backup.get('sourceScope') == 'system'):
                found = find_desktop_entry(backup.get('desktopId'), env=env, include_user=False)
                if found and found[1] == backup.get('desktopId'):
                    identity = _desktop_launcher_identity(found[3], target, package, proc, env)
                    if identity is not None:
                        launcher = (*found, identity)
            if launcher is None:
                return {'ok': False, 'error': 'launcher_identity_unverified'}
            if backup.get('method') == 'flatpak_override':
                if (package.get('packaging') != 'flatpak'
                        or package.get('flatpak_id') != backup.get('flatpakId')):
                    return {'ok': False, 'error': 'target_mismatch'}
                path = _flatpak_override_path(backup['flatpakId'], env)
            elif backup.get('method') == 'desktop_entry':
                if (launcher[1] != backup.get('desktopId')
                        or package.get('flatpak_id') != backup.get('flatpakId')):
                    return {'ok': False, 'error': 'target_mismatch'}
                user_dir = _user_applications_dir(env)
                if user_dir is None:
                    return {'ok': False, 'error': 'unsafe_path'}
                path = user_dir / backup['desktopId']
            else:
                return {'ok': False, 'error': 'unknown_method'}
            applied, original_state, _ = _backup_file_state(
                data_dir, app_id, backup, env)
            if not applied and original_state:
                _remove_backup(data_dir, app_id)
                return {'ok': True, 'status': 'already_restored',
                        'method': backup.get('method')}
            if not applied:
                return {'ok': False, 'error': 'user_modified'}
            current_exists, current = _private_file_state(path)
            if (not current_exists or current is None
                    or hashlib.sha256(current).hexdigest() != backup.get('appliedSha256')):
                return {'ok': False, 'error': 'user_modified'}
            original = _decode_original(backup)
            if backup.get('originalExists', backup.get('existedBefore', False)):
                if original is None:
                    return {'ok': False, 'error': 'invalid_backup'}
            if not _target_is_current(target, authorize):
                return {'ok': False, 'error': 'stale_request'}
            if backup.get('originalExists', backup.get('existedBefore', False)):
                _replace_if_unchanged(
                    path, original, current,
                    authorize=lambda: _target_is_current(target, authorize))
            else:
                _remove_if_unchanged(
                    path, current,
                    authorize=lambda: _target_is_current(target, authorize))
            _remove_backup(data_dir, app_id)
            return {'ok': True, 'status': 'restored',
                    'method': backup.get('method')}
    except PermissionError as exc:
        return {'ok': False, 'error': str(exc) if str(exc) in
                ('user_modified', 'stale_request') else 'unsafe_path'}
    except (OSError, ValueError, TypeError) as exc:
        return {'ok': False, 'error': (
            'setup_busy' if str(exc) == 'setup_busy' else 'restore_failed')}
