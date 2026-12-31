"""Pixel stream server for the desktop widget (`ui.pixelStream`).

The desktop widget cannot draw the Pillow carousel by itself: the plugin
streams the frames of its own renderer into a `ui.pixelStream` node over
Noctalia's companion protocol:

  * the widget (client) connects to an AF_UNIX SOCK_SEQPACKET socket and
    sends HELLO <1, 1>;
  * it asks for a frame with REQUEST <2, 0>;
  * on the first frame the server attaches a sealed memfd with the RGBA
    buffer (ATTACH <1, 0, width, height> + SCM_RIGHTS) and answers with
    REPLY <2, 0>;
  * after that, every REQUEST is answered with REPLY <2, 0> once a new frame
    has been written into the shared memfd.

A REQUEST waits until `present()` has a newer frame, so a song without
changes does not spin and an idle renderer does not wake up. The server
only depends on the standard library; Pillow stays in image_renderer.
"""

from __future__ import annotations

import array
import fcntl
import mmap
import os
import socket
import struct
import threading
import time

# Same bounds the host accepts for a pixel stream frame (see its protocol):
# a 4096 x 4096 buffer is four bytes per pixel, 64 MiB, and the host caps
# the surface at 4096 x 4096 and 4 Mi pixels.
MAX_SIDE = 4096
MAX_PIXELS = 4096 * 1024

# After having served a widget, how long to wait for another connection
# before exiting (the desktop widget closes the stream when it is hidden or
# the plugin is reloaded).
IDLE_EXIT_SECONDS = 15.0
# A companion that never got a client is kept alive while the desktop
# widget entry exists: the entry stops it when the plugin is unloaded.
NEVER_CONNECTED_SECONDS = 300.0


class AlreadyServing(RuntimeError):
    """Another companion already owns the socket (a redundant launch)."""


def _take_lock(path: str):
    """Takes the exclusive lock that marks the single serving companion."""
    lock = open(path + ".lock", "a")
    try:
        fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
    except OSError:
        lock.close()
        raise AlreadyServing(path)
    return lock


class PixelStreamServer:
    """Serves RGBA frames to the Noctalia pixel stream protocol.

    It has the same shape as the kitty GraphicsRenderer (`supported` and
    `present(image, cols, rows)`) so ImageRenderer can use either as its
    sink without knowing which surface it draws on.
    """

    supported = True

    def __init__(
        self,
        path: str,
        width: int,
        height: int,
        idle_exit: float = IDLE_EXIT_SECONDS,
        never_connected: float = NEVER_CONNECTED_SECONDS,
    ):
        try:
            width = int(width)
            height = int(height)
        except (TypeError, ValueError):
            raise ValueError("invalid frame size")
        if (
            width <= 0
            or height <= 0
            or width > MAX_SIDE
            or height > MAX_SIDE
            or width * height > MAX_PIXELS
        ):
            raise ValueError("invalid frame size")
        self.path = path
        self.width = width
        self.height = height
        self.frame_size = width * height * 4
        self.idle_exit = max(0.0, float(idle_exit))
        self.never_connected = max(0.0, float(never_connected))
        self._started_at = time.monotonic()
        self._stop = threading.Event()
        self._condition = threading.Condition()
        self._latest = None
        self._version = 0
        self._clients: set[socket.socket] = set()
        self._clients_lock = threading.Lock()
        self._ever_connected = False
        self._empty_since = None
        self._lock = _take_lock(path)
        self._lock_path = path + ".lock"
        self._descriptor = None
        self._server = None
        self._thread = None
        self._identity = None
        self._exit_when_idle = False

        # The buffer the host maps must not be shrinkable: it seals it
        # against shrink and grow before advertising it (the host rejects
        # an unsealed buffer and reconnects forever).
        descriptor = os.memfd_create("lyrics-carousel", os.MFD_CLOEXEC | os.MFD_ALLOW_SEALING)
        try:
            os.ftruncate(descriptor, self.frame_size)
            fcntl.fcntl(
                descriptor,
                fcntl.F_ADD_SEALS,
                fcntl.F_SEAL_SHRINK | fcntl.F_SEAL_GROW | fcntl.F_SEAL_SEAL,
            )
        except OSError:
            os.close(descriptor)
            self._release_lock()
            raise
        self._descriptor = descriptor

        directory = os.path.dirname(path)
        try:
            if directory:
                os.makedirs(directory, exist_ok=True)
            # A socket left by a companion killed before it could clean up:
            # the lock is ours, so nobody else can be serving it.
            try:
                os.unlink(path)
            except FileNotFoundError:
                pass
            server = socket.socket(socket.AF_UNIX, socket.SOCK_SEQPACKET)
            old_umask = os.umask(0o177)
            try:
                server.bind(path)
            finally:
                os.umask(old_umask)
            self._identity = os.lstat(path)
            server.listen(4)
            server.settimeout(0.25)
        except Exception:
            os.close(self._descriptor)
            self._descriptor = None
            self._release_lock()
            raise
        self._server = server
        self._thread = threading.Thread(target=self._accept_loop, name="pixel-stream", daemon=True)
        self._thread.start()

    # -- frames ---------------------------------------------------------

    def present(self, image, cols: int = 0, rows: int = 0) -> bool:
        """Publishes a new frame (a PIL image, or raw RGBA bytes)."""
        data = image.tobytes() if hasattr(image, "tobytes") else bytes(image)
        if len(data) != self.frame_size:
            raise ValueError(
                "frame is %d bytes, expected %d" % (len(data), self.frame_size)
            )
        with self._condition:
            self._latest = data
            self._version += 1
            self._condition.notify_all()
        return True

    def has_clients(self) -> bool:
        with self._clients_lock:
            return bool(self._clients)

    def should_exit(self) -> bool:
        return self._exit_when_idle or self._stop.is_set()

    # -- protocol -------------------------------------------------------

    def _receive(self, client: socket.socket, deadline: float | None = None):
        """Reads one 8-byte control message, or None on close/timeout."""
        while not self._stop.is_set():
            if deadline is not None and time.monotonic() >= deadline:
                return None
            try:
                data, ancillary, flags, _ = client.recvmsg(
                    8, socket.CMSG_SPACE(16), socket.MSG_CMSG_CLOEXEC
                )
            except socket.timeout:
                continue
            except OSError:
                return None
            for level, kind, value in ancillary:
                if level == socket.SOL_SOCKET and kind == socket.SCM_RIGHTS:
                    descriptors = array.array("i")
                    descriptors.frombytes(
                        value[: len(value) // descriptors.itemsize * descriptors.itemsize]
                    )
                    for descriptor in descriptors:
                        os.close(descriptor)
            if len(data) != 8 or flags & (socket.MSG_TRUNC | socket.MSG_CTRUNC):
                return None
            return struct.unpack("<II", data)
        return None

    def _frame_descriptor(self) -> int:
        descriptor = os.memfd_create(
            "lyrics-carousel-frame", os.MFD_CLOEXEC | os.MFD_ALLOW_SEALING
        )
        try:
            os.ftruncate(descriptor, self.frame_size)
            fcntl.fcntl(
                descriptor,
                fcntl.F_ADD_SEALS,
                fcntl.F_SEAL_SHRINK | fcntl.F_SEAL_GROW | fcntl.F_SEAL_SEAL,
            )
        except OSError:
            os.close(descriptor)
            raise
        return descriptor

    def _serve_client(self, client: socket.socket) -> None:
        descriptor = None
        try:
            with client:
                client.settimeout(0.25)
                if self._receive(client, deadline=time.monotonic() + 2.0) != (1, 1):
                    return
                descriptor = self._frame_descriptor()
                attached = False
                sent = -1
                while not self._stop.is_set():
                    message = self._receive(client)
                    if message != (2, 0):
                        return
                    with self._condition:
                        self._condition.wait_for(
                            lambda: self._stop.is_set()
                            or (self._latest is not None and self._version != sent)
                        )
                        if self._stop.is_set():
                            return
                        frame, sent = self._latest, self._version
                    with mmap.mmap(descriptor, self.frame_size, access=mmap.ACCESS_WRITE) as buffer:
                        buffer[:] = frame
                    if not attached:
                        socket.send_fds(
                            client,
                            [struct.pack("<IIII", 1, 0, self.width, self.height)],
                            [descriptor],
                        )
                        attached = True
                    if client.send(struct.pack("<II", 2, 0)) != 8:
                        return
        except OSError:
            pass
        finally:
            if descriptor is not None:
                os.close(descriptor)
            with self._clients_lock:
                self._clients.discard(client)
                if not self._clients:
                    self._empty_since = time.monotonic()

    def _accept_loop(self) -> None:
        while not self._stop.is_set():
            try:
                client, _ = self._server.accept()
            except socket.timeout:
                if self._check_idle_exit():
                    return
                continue
            except OSError:
                return
            try:
                credentials = client.getsockopt(
                    socket.SOL_SOCKET, socket.SO_PEERCRED, struct.calcsize("3i")
                )
                peer = struct.unpack("3i", credentials)[1]
            except OSError:
                client.close()
                continue
            if peer != os.geteuid():
                client.close()
                continue
            with self._clients_lock:
                self._clients.add(client)
                self._empty_since = None
                self._ever_connected = True
            threading.Thread(
                target=self._serve_client, args=(client,), daemon=True
            ).start()

    def _check_idle_exit(self) -> bool:
        now = time.monotonic()
        with self._clients_lock:
            empty = not self._clients
            ever = self._ever_connected
            empty_since = self._empty_since
        if not empty:
            return False
        if ever:
            if self._empty_since is not None and now - self._empty_since >= self.idle_exit:
                self._exit_when_idle = True
                self._stop.set()
                return True
        elif now - self._started_at >= self.never_connected:
            self._exit_when_idle = True
            self._stop.set()
            return True
        return False

    # -- teardown -------------------------------------------------------

    def stop(self) -> None:
        self._stop.set()
        with self._condition:
            self._condition.notify_all()
        with self._clients_lock:
            clients = list(self._clients)
        for client in clients:
            try:
                client.shutdown(socket.SHUT_RDWR)
            except OSError:
                pass
            try:
                client.close()
            except OSError:
                pass
        if self._server is not None:
            try:
                self._server.close()
            except OSError:
                pass
        if self._thread is not None and self._thread is not threading.current_thread():
            self._thread.join(timeout=2.0)
        if self._descriptor is not None:
            try:
                os.close(self._descriptor)
            except OSError:
                pass
            self._descriptor = None
        try:
            current = os.lstat(self.path)
            if self._identity is not None and (current.st_dev, current.st_ino) == (
                self._identity.st_dev,
                self._identity.st_ino,
            ):
                os.unlink(self.path)
        except FileNotFoundError:
            pass
        except OSError:
            pass
        self._release_lock()

    def _release_lock(self) -> None:
        """Releases the single-companion lock and removes its lock file."""
        lock = getattr(self, "_lock", None)
        if lock is None:
            return
        try:
            held = os.fstat(lock.fileno())
            current = os.lstat(self._lock_path)
            if (held.st_dev, held.st_ino) == (current.st_dev, current.st_ino):
                os.unlink(self._lock_path)
        except OSError:
            pass
        try:
            lock.close()
        except OSError:
            pass
        self._lock = None
