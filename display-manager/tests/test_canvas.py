import array
import json
import os
from pathlib import Path
import socket
import tempfile
import threading
import unittest

try:
    from backend import canvas
except ModuleNotFoundError as error:
    if error.name != "PIL":
        raise
    canvas = None


MODEL = {
    "colors": {
        "background": "#101010", "grid": "#444444", "tile": "#222222",
        "text": "#eeeeee", "selected": "#778899", "selected_text": "#ffffff",
        "primary": "#aabbcc", "error": "#ff0000",
    },
    "items": [
        {"x": 100, "y": 70, "width": 90, "height": 50, "name": "eDP-1", "number": 1, "selected": False},
        {"x": 190, "y": 80, "width": 105, "height": 60, "name": "HDMI-A-1", "number": 2, "selected": True},
    ],
}


@unittest.skipIf(canvas is None, "Pillow is unavailable")
class CanvasTest(unittest.TestCase):
    def test_numbered_tiles_and_invalid_drop_style(self):
        invalid = {**MODEL, "items": [MODEL["items"][0], {**MODEL["items"][1], "invalid": True}]}
        pixels = canvas.frame(invalid)

        def pixel(x, y):
            i = (y * canvas.WIDTH + x) * 4
            return list(pixels[i:i + 4])

        self.assertEqual(pixel(115, 80), [34, 34, 34, 255])
        self.assertEqual(pixel(255, 90), [119, 136, 153, 255])
        self.assertEqual(pixel(255, 80), [255, 0, 0, 255])

    def test_shared_buffer_refreshes_only_after_request(self):
        with tempfile.TemporaryDirectory() as folder:
            data = Path(folder) / "layout.json"
            data.write_text(json.dumps(MODEL))
            producer, client = socket.socketpair(socket.AF_UNIX, socket.SOCK_SEQPACKET)
            with producer, client:
                client.settimeout(2)
                try:
                    client.sendall(canvas.MESSAGE.pack(1, 1))
                    client.sendall(canvas.MESSAGE.pack(2, 0))
                except PermissionError:
                    self.skipTest("the execution sandbox restricts local socket traffic")
                worker = threading.Thread(target=canvas.session, args=(producer, data), daemon=True)
                worker.start()
                message, files, *_ = client.recvmsg(32, socket.CMSG_SPACE(4))
                self.assertEqual(canvas.BUFFER.unpack(message), (1, 0, canvas.WIDTH, canvas.HEIGHT))
                fds = array.array("i")
                fds.frombytes(files[0][2][:4])
                fd = fds[0]
                try:
                    self.assertEqual(canvas.MESSAGE.unpack(client.recv(32)), (2, 0))
                    size = canvas.WIDTH * canvas.HEIGHT * 4
                    self.assertEqual(os.pread(fd, size, 0), canvas.frame(MODEL))
                    updated = {**MODEL, "colors": {**MODEL["colors"], "background": "#ffffff"}}
                    temp = data.with_suffix(".tmp")
                    temp.write_text(json.dumps(updated))
                    temp.replace(data)
                    self.assertEqual(os.pread(fd, 4, 0), b"\x10\x10\x10\xff")
                    client.sendall(canvas.MESSAGE.pack(2, 0))
                    self.assertEqual(canvas.MESSAGE.unpack(client.recv(32)), (2, 0))
                    self.assertEqual(os.pread(fd, 4, 0), b"\xff\xff\xff\xff")
                finally:
                    os.close(fd)
                    client.shutdown(socket.SHUT_RDWR)
                    worker.join(2)
