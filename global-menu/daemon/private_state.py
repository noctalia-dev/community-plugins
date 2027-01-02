"""Linux-only, descriptor-relative storage for plugin-owned state."""
from contextlib import contextmanager
import os
from pathlib import Path
import secrets
import stat

DIR = os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW
SAFE = os.O_NOFOLLOW | os.O_NONBLOCK | os.O_CLOEXEC


def checked(info, directory=False):
    if info.st_uid != os.geteuid() or info.st_mode & 0o022:
        raise PermissionError('unsafe state ownership or mode')
    if not directory and (not stat.S_ISREG(info.st_mode) or info.st_nlink != 1):
        raise PermissionError('unsafe state file')


@contextmanager
def folder(path, create=True):
    raw = Path(path).absolute()
    if '..' in raw.parts or len(raw.parts) < 2:
        raise PermissionError('unsafe state directory')
    # Resolve symlinks on ancestor directories (e.g. symlinked /home, $HOME,
    # or XDG_DATA_HOME) while keeping O_NOFOLLOW + owner/mode checks on the
    # final private directory itself.
    resolved_parent = raw.parent.resolve()
    if '..' in resolved_parent.parts:
        raise PermissionError('unsafe state directory')
    parts = list(resolved_parent.parts[1:]) + [raw.name]
    if not parts:
        raise PermissionError('unsafe state directory')
    fd = os.open('/', DIR)
    try:
        for part in parts:
            if create:
                try:
                    os.mkdir(part, 0o700, dir_fd=fd)
                except FileExistsError:
                    pass
            child = os.open(part, DIR, dir_fd=fd)
            os.close(fd)
            fd = child
            info = os.fstat(fd)
            # Permit system ancestors such as /tmp, never shared final dirs.
            if info.st_uid not in (0, os.geteuid()) or (
                    info.st_mode & 0o022 and not (info.st_uid == 0 and info.st_mode & stat.S_ISVTX)):
                raise PermissionError('unsafe state ancestor')
        checked(os.fstat(fd), True)
        yield fd
    finally:
        os.close(fd)


def _existing(fd, name):
    try:
        info = os.stat(name, dir_fd=fd, follow_symlinks=False)
    except FileNotFoundError:
        return False
    checked(info)
    return True


@contextmanager
def stream(path, mode='rb'):
    path = Path(path)
    if mode not in ('rb', 'a'):
        raise ValueError('invalid state file mode')
    with folder(path.parent, create=mode == 'a') as fd:
        _existing(fd, path.name)
        flags = os.O_RDONLY if mode == 'rb' else os.O_CREAT | os.O_WRONLY | os.O_APPEND
        file_fd = os.open(path.name, flags | SAFE, 0o600, dir_fd=fd)
        try:
            checked(os.fstat(file_fd))
            if mode == 'a':
                os.fchmod(file_fd, 0o600)
            with os.fdopen(file_fd, mode, closefd=False) as handle:
                yield handle
        finally:
            os.close(file_fd)


def read(path, limit):
    with stream(path) as handle:
        data = handle.read(limit + 1)
        if len(data) > limit:
            raise ValueError('oversize state')
        return data


def replace(path, data):
    path = Path(path)
    with folder(path.parent) as fd:
        _existing(fd, path.name)
        name = '.tmp-' + secrets.token_hex(16)
        tmp = os.open(name, SAFE | os.O_WRONLY | os.O_EXCL | os.O_CREAT, 0o600, dir_fd=fd)
        try:
            with os.fdopen(tmp, 'wb') as handle:
                handle.write(data)
                handle.flush()
                os.fsync(tmp)
            os.replace(name, path.name, src_dir_fd=fd, dst_dir_fd=fd)
            os.fsync(fd)
        finally:
            try:
                os.unlink(name, dir_fd=fd)
            except FileNotFoundError:
                pass


def remove(path):
    path = Path(path)
    try:
        with folder(path.parent, create=False) as fd:
            if _existing(fd, path.name):
                os.unlink(path.name, dir_fd=fd)
                os.fsync(fd)
    except FileNotFoundError:
        pass
