#!/usr/bin/env python3
"""Types the on-screen keyboard's keys through one Wayland virtual keyboard.

The keyboard layer starts this helper when it opens and stops it when it closes.
Keeping one virtual keyboard with one keymap means that a key is sent as soon as
it is clicked, and that every app sees the same keycodes as on a real keyboard.

Noctalia cannot write to a helper's stdin, so the layer writes keys to a file.
The helper prints the file's path first. The file holds the keys that have not
been typed yet, one per line: "<number> <modifier mask> <evdev keycode>". The
helper types the numbers it has not seen, then prints the last one it typed.
"""

import array
import ctypes
import os
import select
import signal
import socket
import struct
import sys
import tempfile
import time

# US ANSI, on the usual evdev keycodes. The compositor and the apps have these
# files; every xkeyboard-config install does.
KEYMAP = b"""xkb_keymap {
  xkb_keycodes { include "evdev+aliases(qwerty)" };
  xkb_types { include "complete" };
  xkb_compatibility { include "complete" };
  xkb_symbols { include "pc+us+inet(evdev)" };
};
\0"""

# Some apps miss a key that is released in the instant it is pressed.
HOLD_SECONDS = 0.002

IN_CLOSE_WRITE = 0x8
PARENT_CHECK_MS = 5000

MANAGER = b"zwp_virtual_keyboard_manager_v1"
# Object ids. The compositor requires them to be created in order, without gaps.
DISPLAY, REGISTRY, GLOBALS_DONE, SEAT, KEYBOARD_MANAGER, KEYBOARD, KEYMAP_DONE = range(1, 8)


class Wayland:
    """The few requests of the Wayland protocol that a virtual keyboard needs."""

    def __init__(self):
        display = os.environ.get("WAYLAND_DISPLAY") or "wayland-0"
        path = os.path.join(os.environ.get("XDG_RUNTIME_DIR", ""), display)
        self.socket = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
        self.socket.connect(path)
        self.pending = b""
        self.globals = {}

        self.send(DISPLAY, 1, struct.pack("=I", REGISTRY))
        self.roundtrip(GLOBALS_DONE)
        if b"wl_seat" not in self.globals:
            raise RuntimeError("the compositor has no seat")
        if MANAGER not in self.globals:
            raise RuntimeError("the compositor has no virtual keyboard protocol")
        self.bind(b"wl_seat", SEAT)
        self.bind(MANAGER, KEYBOARD_MANAGER)
        self.send(KEYBOARD_MANAGER, 0, struct.pack("=II", SEAT, KEYBOARD))
        with tempfile.TemporaryFile() as keymap:
            keymap.write(KEYMAP)
            keymap.flush()
            self.send(KEYBOARD, 0, struct.pack("=II", 1, len(KEYMAP)), keymap.fileno())
        self.roundtrip(KEYMAP_DONE)

    def send(self, target, opcode, body=b"", fd=None):
        message = struct.pack("=II", target, (len(body) + 8) << 16 | opcode) + body
        if fd is None:
            self.socket.sendall(message)
        else:
            rights = array.array("i", [fd])
            self.socket.sendmsg([message], [(socket.SOL_SOCKET, socket.SCM_RIGHTS, rights)])

    def bind(self, interface, new_id):
        name, padded = self.globals[interface]
        self.send(REGISTRY, 0, struct.pack("=I", name) + padded + struct.pack("=II", 1, new_id))

    def receive(self):
        """Handles waiting events. Returns the object ids they came from."""
        data = self.socket.recv(65536)
        if not data:
            raise RuntimeError("the compositor closed the connection")
        self.pending += data
        senders = []
        while len(self.pending) >= 8:
            sender, header = struct.unpack_from("=II", self.pending)
            size = header >> 16
            if len(self.pending) < size:
                break
            body = self.pending[8:size]
            opcode = header & 0xFFFF
            self.pending = self.pending[size:]
            senders.append(sender)
            if sender == DISPLAY and opcode == 0:
                length = struct.unpack_from("=I", body, 8)[0]
                raise RuntimeError(body[12 : 11 + length].decode(errors="replace"))
            if sender == REGISTRY and opcode == 0:
                name, length = struct.unpack_from("=II", body)
                interface = body[8 : 7 + length]
                # Keep the string as sent, length and padding included, for bind().
                self.globals.setdefault(interface, (name, body[4:-4]))
        return senders

    def roundtrip(self, callback):
        self.send(DISPLAY, 0, struct.pack("=I", callback))
        while callback not in self.receive():
            pass

    def modifiers(self, mask):
        self.send(KEYBOARD, 2, struct.pack("=IIII", mask, 0, 0, 0))

    def key(self, code, pressed):
        now = int(time.monotonic() * 1000) & 0xFFFFFFFF
        self.send(KEYBOARD, 1, struct.pack("=III", now, code, pressed))

    def stroke(self, mask, code):
        if mask:
            self.modifiers(mask)
        self.key(code, 1)
        time.sleep(HOLD_SECONDS)
        self.key(code, 0)
        if mask:
            self.modifiers(0)


def watch(path):
    libc = ctypes.CDLL(None, use_errno=True)
    fd = libc.inotify_init1(os.O_CLOEXEC)
    if fd < 0 or libc.inotify_add_watch(fd, os.fsencode(path), IN_CLOSE_WRITE) < 0:
        raise OSError(ctypes.get_errno(), "cannot watch the key file")
    return fd


def new_strokes(path, last):
    """The complete lines numbered after `last`, in order."""
    with open(path, encoding="ascii") as file:
        text = file.read()
    # The layer may be halfway through writing; a later event brings the rest.
    for line in text[: text.rfind("\n") + 1].splitlines():
        number, mask, code = map(int, line.split())
        if number > last:
            last = number
            yield number, mask, code


def run(path):
    wayland = Wayland()
    changes = watch(path)
    print(path, flush=True)
    parent = os.getppid()
    last = 0
    poll = select.poll()
    poll.register(wayland.socket, select.POLLIN)
    poll.register(changes, select.POLLIN)
    while os.getppid() == parent:
        ready = [fd for fd, _ in poll.poll(PARENT_CHECK_MS)]
        if wayland.socket.fileno() in ready:
            wayland.receive()
        if changes in ready:
            os.read(changes, 65536)
            before = last
            for last, mask, code in new_strokes(path, last):
                wayland.stroke(mask, code)
            if last != before:
                print(last, flush=True)


def stop(*_):
    raise RuntimeError("stopped")


def main():
    signal.signal(signal.SIGTERM, stop)
    fd, path = tempfile.mkstemp(prefix="noctalia-keyboard-", dir=os.environ.get("XDG_RUNTIME_DIR"))
    os.close(fd)
    failure = None
    try:
        run(path)
    except (OSError, RuntimeError) as error:
        failure = error
    finally:
        os.unlink(path)
    if failure:
        # The layer starts a new helper for the next key.
        print(f"error: {failure}", flush=True)
        sys.exit(1)


if __name__ == "__main__":
    main()
