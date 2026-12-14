"""Corroborate Niri's live config path and reload without switching config files."""
from contextlib import contextmanager
import json
import os
from pathlib import Path
import re
import socket
import struct
import subprocess
import time

from .rollback_session import SessionReplaced, verify_connected

ANSI = re.compile(r"\x1b\[[0-?]*[ -/]*[@-~]")
LOAD_LOG = re.compile(r'\bniri_config: loaded config from (".*")$')
MAX_IPC_LINE = 2 * 1024 * 1024


class ConfigStream:
    def __init__(self, sock):
        self.sock = sock
        self.buffer = bytearray()

    def read(self, deadline):
        while (end := self.buffer.find(b"\n")) < 0:
            remaining = deadline - time.monotonic()
            if remaining <= 0:
                raise TimeoutError("Timed out reading Niri configuration events")
            self.sock.settimeout(remaining)
            chunk = self.sock.recv(16384)
            if not chunk:
                raise ValueError("Niri disconnected from its configuration event stream")
            self.buffer.extend(chunk)
            if len(self.buffer) > MAX_IPC_LINE and b"\n" not in self.buffer[:MAX_IPC_LINE]:
                raise ValueError("Niri sent an oversized configuration event")
        data = json.loads(self.buffer[:end])
        del self.buffer[:end+1]
        return data

    def config_loaded(self, deadline):
        while time.monotonic() < deadline:
            event = self.read(deadline)
            config = event.get("ConfigLoaded") if isinstance(event, dict) else None
            if isinstance(config, dict) and type(config.get("failed")) is bool:
                return not config["failed"]
        raise TimeoutError("Niri did not report a configuration reload")


def peer_pid(sock):
    pid, uid, _ = struct.unpack("3i", sock.getsockopt(socket.SOL_SOCKET, socket.SO_PEERCRED, 12))
    if pid <= 0 or uid != os.getuid():
        raise ValueError("Cannot verify the running Niri instance")
    return pid


@contextmanager
def connected(path):
    with socket.socket(socket.AF_UNIX) as sock:
        sock.settimeout(0.5)
        sock.connect(os.fspath(path))
        verify_connected(sock, path)
        yield sock


@contextmanager
def config_events(path):
    with connected(path) as sock:
        pid = peer_pid(sock)
        stream = ConfigStream(sock)
        deadline = time.monotonic() + 1
        sock.sendall(b'"EventStream"\n')
        if stream.read(deadline) != {"Ok": "Handled"}:
            raise ValueError("Niri did not accept the configuration event subscription")
        # The first ConfigLoaded is existing state, not evidence for a later write.
        if not stream.config_loaded(deadline):
            raise ValueError("The running Niri configuration reports a load error")
        yield pid, stream


def journal_path(pid, configured):
    """Return the newest successful active-path log timestamp, or None if unverifiable."""
    proc = Path("/proc") / str(pid)
    try:
        # /proc PID reuse must not make a previous process's old journal entry authoritative.
        start = int((proc / "stat").read_text().rsplit(")", 1)[1].split()[19])
        boot = next(int(line.split()[1]) for line in Path("/proc/stat").read_text().splitlines()
                    if line.startswith("btime "))
        start_boot_us = start * 1000000 // os.sysconf("SC_CLK_TCK")
        # The proc field counts suspended time; journal monotonic timestamps do not.
        suspend_us = max(0, (time.clock_gettime_ns(time.CLOCK_BOOTTIME) - time.monotonic_ns()) // 1000)
        start_mono_lower = start_boot_us - suspend_us
        start_real_lower = boot * 1000000 + start_boot_us
        result = subprocess.run(
            ["journalctl", "--boot", "--quiet", "--no-pager", "--output=json", "--lines=1",
             "--grep=loaded config from ", f"_PID={pid}", f"_UID={os.getuid()}"],
            capture_output=True, text=True, timeout=0.65, check=False,
        )
        if result.returncode or not result.stdout.strip():
            return None
        entry = json.loads(result.stdout)
        stamp = int(entry["__MONOTONIC_TIMESTAMP"])
        if (stamp < start_mono_lower or stamp > time.monotonic_ns() // 1000
                or int(entry["__REALTIME_TIMESTAMP"]) < start_real_lower):
            return None
        message = entry["MESSAGE"]
        # journalctl can encode ANSI-colored messages as JSON byte arrays.
        if isinstance(message, list):
            if not all(type(byte) is int and 0 <= byte <= 255 for byte in message):
                return None
            message = bytes(message).decode("utf-8")
        match = LOAD_LOG.search(ANSI.sub("", message))
        if not match:
            return None
        advertised = Path(json.loads(match[1]))
        if not advertised.is_absolute():
            advertised = (proc / "cwd").resolve(strict=True) / advertised
        if advertised.resolve(strict=True) != configured:
            return None
        # A peer in a different mount namespace may resolve an identical name differently.
        live = (proc / "root" / advertised.relative_to("/")).stat()
        disk = configured.stat()
        if (live.st_dev, live.st_ino) != (disk.st_dev, disk.st_ino):
            return None
        return stamp
    except (OSError, ValueError, TypeError, KeyError, IndexError, StopIteration, RuntimeError,
            subprocess.SubprocessError):
        return None


def can_verify(path, configured):
    try:
        with connected(path) as sock:
            return journal_path(peer_pid(sock), configured) is not None
    except (OSError, ValueError):
        return False


def reload_current(path, pid):
    """Ask v26.04+ to reload its existing path. Older versions self-reload via the watcher."""
    try:
        with connected(path) as sock:
            if peer_pid(sock) != pid:
                return
            sock.sendall(b'{"Action":{"LoadConfigFile":{"path":null}}}\n')
            ConfigStream(sock).read(time.monotonic() + 0.5)
    except SessionReplaced:
        raise
    except (OSError, ValueError):
        pass


def confirm_reload(stream, pid, configured, after):
    deadline = time.monotonic() + 3
    if not stream.config_loaded(deadline):
        raise ValueError("Niri rejected the updated configuration")
    while time.monotonic() < deadline:
        evidence = journal_path(pid, configured)
        if evidence is not None and evidence >= after:
            return
        time.sleep(.08)
    raise ValueError("Niri did not confirm a fresh reload of the active configuration")
