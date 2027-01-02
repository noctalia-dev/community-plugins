"""Supervise pure-data requests without touching dbus-python or GLib."""
import json
import os
import select
import subprocess
import sys
import time

from compatibility import Refused, require


MAX_FRAME = 2 * 1024 * 1024
MAX_OUTPUT = 4 * 1024 * 1024
TERM_TIMEOUT = 1.5


class WorkerError(Exception):
    def __init__(self, result):
        self.details = result


def unpack(node):
    if '_state' in node:
        node['_state'] = set(node['_state'])
    return node


def run(request, current, guard=None, on_progress=None, cleanup_guard=None):
    payload = json.dumps(request, default=list).encode() + b'\n'
    cold = request.get('access', {}).get('learn') is True
    deadline = time.monotonic() + (24 if cold else 16 if guard else 6)
    script = os.path.join(os.path.dirname(__file__), 'bus_worker.py')
    require(current(), 'Cancelled')
    with subprocess.Popen([sys.executable, '-X', 'faulthandler', script],
                          stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL) as child:
        try:
            # A large snapshot can fill a pipe while the interpreter starts.
            # Keep cancellation and the deadline active during the write too.
            fd = child.stdin.fileno()
            os.set_blocking(fd, False)
            remaining = memoryview(payload)
            while remaining:
                require(current(), 'Cancelled')
                if time.monotonic() >= deadline:
                    raise TimeoutError
                if select.select([], [fd], [], .05)[1]:
                    remaining = remaining[os.write(fd, remaining):]
            os.set_blocking(fd, True)
            total = 0
            buffer = bytearray()
            while True:
                require(current(), 'Cancelled')
                if time.monotonic() >= deadline:
                    raise TimeoutError
                if not select.select([child.stdout], [], [], .05)[0]:
                    continue
                chunk = os.read(child.stdout.fileno(), 65536)
                if not chunk:
                    raise ChildProcessError(child.wait(timeout=1))
                total += len(chunk)
                require(total <= MAX_OUTPUT, 'Menu too large')
                buffer.extend(chunk)
                require(len(buffer) <= MAX_FRAME + 65536, 'Menu too large')
                while b'\n' in buffer:
                    raw_line, rest = buffer.split(b'\n', 1)
                    require(len(raw_line) <= MAX_FRAME, 'Menu too large')
                    buffer = bytearray(rest)
                    line = raw_line + b'\n'
                    if line == b'guard\n' and guard:
                        guard()
                        child.stdin.write(b'ok\n')
                        child.stdin.flush()
                        continue
                    result = json.loads(line, object_hook=unpack)
                    if isinstance(result, dict) and set(result.keys()) == {'progress'}:
                        if on_progress and isinstance(result['progress'], dict):
                            on_progress(result['progress'])
                        continue
                    code = child.wait(timeout=1)
                    if code:
                        raise ChildProcessError(code)
                    if 'refused' in result:
                        raise Refused(result['refused'])
                    if 'error' in result:
                        raise WorkerError(result)
                    return result
                require(len(buffer) <= MAX_FRAME, 'Menu too large')
        finally:
            if child.poll() is None:
                _graceful_terminate(child, cleanup_guard if cleanup_guard is not None else guard)


def _graceful_terminate(child, cleanup_guard=None):
    """Send SIGTERM so bus_worker can run session.cleanup(), then escalate to SIGKILL.

    During the bounded grace window, service any cleanup guard handshakes from
    the worker so Escape is sent only if the exact same window is still focused.
    """
    try:
        child.terminate()
    except OSError:
        return
    term_deadline = time.monotonic() + TERM_TIMEOUT
    buf = bytearray()
    stdin_closed = False

    def close_stdin():
        nonlocal stdin_closed
        if not stdin_closed and child.stdin is not None:
            stdin_closed = True
            try:
                child.stdin.close()
            except OSError:
                pass

    try:
        if child.stdout is not None:
            out_fd = child.stdout.fileno()
            while child.poll() is None and time.monotonic() < term_deadline:
                wait = min(0.05, max(0.0, term_deadline - time.monotonic()))
                try:
                    ready = select.select([child.stdout], [], [], wait)[0]
                except (OSError, ValueError):
                    break
                if not ready:
                    continue
                try:
                    chunk = os.read(out_fd, 4096)
                except OSError:
                    break
                if not chunk:
                    break
                buf.extend(chunk)
                while b'\n' in buf:
                    raw_line, rest = buf.split(b'\n', 1)
                    buf = bytearray(rest)
                    if raw_line == b'guard':
                        if cleanup_guard is not None and not stdin_closed:
                            try:
                                cleanup_guard()
                            except Exception:
                                close_stdin()
                            else:
                                try:
                                    child.stdin.write(b'ok\n')
                                    child.stdin.flush()
                                except OSError:
                                    close_stdin()
                        else:
                            close_stdin()
        else:
            try:
                child.wait(timeout=TERM_TIMEOUT)
            except subprocess.TimeoutExpired:
                pass
    finally:
        close_stdin()
        if child.poll() is None:
            remaining = max(0.0, term_deadline - time.monotonic())
            if remaining > 0:
                try:
                    child.wait(timeout=remaining)
                except subprocess.TimeoutExpired:
                    pass
        if child.poll() is None:
            try:
                child.kill()
            except OSError:
                pass
            try:
                child.wait(timeout=1)
            except subprocess.TimeoutExpired:
                pass
