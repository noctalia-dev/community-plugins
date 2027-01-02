"""Signal only the lifetime announced on this plugin's private stdout."""
import os
from pathlib import Path
import select
import signal
import sys

import private_state


def stop(data, pid, started):
    if pid <= 1 or not started.isdecimal():
        return False
    fd = os.pidfd_open(pid)
    try:
        proc = Path('/proc') / str(pid)
        if proc.stat().st_uid != os.geteuid():
            return False
        if private_state.read(Path(data) / 'daemon.pid', 32) != str(pid).encode():
            return False
        argv = (proc / 'cmdline').read_bytes().split(b'\0')
        script = os.fsencode(Path(__file__).with_name('globalmenu_daemon.py'))
        if argv[1:4] != [script, b'--data', os.fsencode(data)]:
            return False
        if (proc / 'stat').read_bytes().rsplit(b')', 1)[1].split()[19] != started.encode():
            return False
        signal.pidfd_send_signal(fd, signal.SIGTERM)
        if not select.select([fd], [], [], 3)[0]:
            signal.pidfd_send_signal(fd, signal.SIGKILL)
        return True
    finally:
        os.close(fd)


if __name__ == '__main__':
    try:
        sys.exit(0 if stop(sys.argv[1], int(sys.argv[2]), sys.argv[3]) else 1)
    except (OSError, AttributeError, ValueError, IndexError):
        sys.exit(1)
