"""Checked subprocess and socket budgets shared by the adapters."""
from contextlib import contextmanager
from contextvars import ContextVar
import socket
import subprocess
import time


_PREVIEW_DEADLINE = ContextVar("preview_deadline", default=None)


class PreviewDeadlineExpired(subprocess.SubprocessError):
    """The preview cannot make any more changes before confirmation expires."""


@contextmanager
def preview_deadline(deadline):
    token = _PREVIEW_DEADLINE.set(deadline)
    try:
        yield
    finally:
        _PREVIEW_DEADLINE.reset(token)


def check_deadline():
    deadline = _PREVIEW_DEADLINE.get()
    if deadline is None:
        return None
    remaining = deadline - time.monotonic()
    if remaining <= 0:
        raise PreviewDeadlineExpired("Display preview timed out before it could finish applying")
    return remaining


def available_timeout(max_seconds):
    remaining = check_deadline()
    return max_seconds if remaining is None else min(max_seconds, remaining)


def preview_active():
    return _PREVIEW_DEADLINE.get() is not None


class SocketBudget:
    """Bound connect, send and all receive calls by the same request deadline."""

    def __init__(self, connection, timeout):
        self.connection = connection
        self.deadline = time.monotonic() + timeout

    def refresh(self):
        remaining = self.deadline - time.monotonic()
        # Check the shared deadline first: callers must not suppress its expiry as
        # an ordinary optional IPC failure.
        timeout = available_timeout(remaining)
        if timeout <= 0:
            raise socket.timeout("Compositor IPC request timed out")
        self.connection.settimeout(timeout)

    def call(self, op, value):
        self.refresh()
        try:
            return op(value)
        except socket.timeout:
            check_deadline()
            raise

    def connect(self, path):
        return self.call(self.connection.connect, path)

    def sendall(self, data):
        return self.call(self.connection.sendall, data)

    def recv(self, size):
        return self.call(self.connection.recv, size)

    def read_all(self):
        chunks = []
        while chunk := self.recv(65536):
            chunks.append(chunk)
        check_deadline()
        return b"".join(chunks)

    def readline(self, limit):
        line = bytearray()
        while len(line) < limit:
            chunk = self.recv(min(16384, limit - len(line)))
            if not chunk:
                break
            end = chunk.find(b"\n")
            line.extend(chunk if end < 0 else chunk[:end + 1])
            if end >= 0:
                break
        check_deadline()
        return bytes(line)


def command(*args):
    timeout = available_timeout(5)
    try:
        result = subprocess.run(args, capture_output=True, text=True, timeout=timeout)
    except subprocess.TimeoutExpired:
        check_deadline()
        raise
    check_deadline()
    if result.returncode:
        raise ValueError(result.stderr.strip() or result.stdout.strip() or f"{args[0]} failed")
    return result.stdout
