#!/usr/bin/env python3
"""Display mode controller for a Niri laptop session."""
import ctypes
import fcntl
import json
import os
from pathlib import Path
import signal
import socket
import subprocess
import sys
import time

MODES = {"internal", "duplicate", "extend", "external"}
LABELS = {"internal": "PC screen only", "duplicate": "Duplicate", "extend": "Extend", "external": "Second screen only"}
CONFIG = Path(os.environ.get("XDG_CONFIG_HOME", Path.home() / ".config")) / "niri-display-modes" / "config.json"
RUNTIME = Path(os.environ.get("XDG_RUNTIME_DIR", "/tmp")) / "niri-display-modes"
SOCKET = RUNTIME / "control.sock"


class DisplayError(Exception):
    pass


def run(*args, json_output=False):
    try:
        proc = subprocess.run(args, capture_output=True, text=True, timeout=5, check=True)
        return json.loads(proc.stdout) if json_output else proc.stdout
    except (OSError, subprocess.SubprocessError, ValueError) as exc:
        detail = getattr(exc, "stderr", "") or str(exc)
        raise DisplayError(detail.strip()) from exc


def outputs():
    data = run("niri", "msg", "--json", "outputs", json_output=True)
    if not isinstance(data, dict):
        raise DisplayError("Niri returned an invalid output list")
    return data


def identity(name, info):
    return {"connector": name, "make": info.get("make"), "model": info.get("model"), "serial": info.get("serial")}


def match_external(saved, screens):
    if not saved:
        return None
    # A serial is portable across ports; without one, avoid selecting a different monitor on the same port.
    if saved.get("serial"):
        matches = [name for name, info in screens.items() if info.get("serial") == saved["serial"]
                   and info.get("make") == saved.get("make") and info.get("model") == saved.get("model")]
        return matches[0] if len(matches) == 1 else None
    name = saved.get("connector")
    info = screens.get(name)
    return name if info and info.get("make") == saved.get("make") and info.get("model") == saved.get("model") else None


def internal_output(screens):
    candidates = [name for name in screens if name.startswith(("eDP-", "LVDS-", "DSI-"))]
    if len(candidates) != 1:
        raise DisplayError("Expected one built-in laptop display; found " + str(len(candidates)))
    return candidates[0]


def load_config():
    try:
        data = json.loads(CONFIG.read_text())
    except FileNotFoundError:
        return {}
    except (OSError, ValueError) as exc:
        raise DisplayError(f"Cannot read saved display preference: {exc}") from exc
    if not isinstance(data, dict) or data.get("mode") not in MODES or not isinstance(data.get("external"), dict):
        raise DisplayError("Saved display preference is invalid; fix or remove " + str(CONFIG))
    return data


def save_config(data):
    CONFIG.parent.mkdir(parents=True, exist_ok=True)
    tmp = CONFIG.with_suffix(".tmp")
    try:
        tmp.write_text(json.dumps(data, indent=2) + "\n")
        os.replace(tmp, CONFIG)
    except OSError as exc:
        raise DisplayError(f"Could not save display preference: {exc}") from exc


def notify(message, error=False):
    try:
        subprocess.Popen(["notify-send", "-a", "Display modes", "-u", "critical" if error else "normal", "Display modes", message],
                         stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    except OSError:
        pass


def stop_when_parent_dies():
    # Linux only: prevent an orphaned mirror after the controller crashes.
    libc = ctypes.CDLL(None, use_errno=True)
    parent = os.getppid()
    if libc.prctl(1, signal.SIGTERM) != 0 or os.getppid() != parent:
        os._exit(1)


class Controller:
    def __init__(self):
        self.config = load_config()
        self.mirror = None
        self.mode = None
        self.error = None
        self.topology = None

    def output(self, name, action, *args):
        run("niri", "msg", "output", name, action, *map(str, args))

    def enable(self, name):
        self.output(name, "on")
        for _ in range(20):
            if outputs().get(name, {}).get("logical"):
                return
            time.sleep(0.1)
        raise DisplayError(f"{name} did not turn on; no display was turned off")

    def stop_mirror(self):
        if self.mirror is not None:
            if self.mirror.poll() is None:
                self.mirror.terminate()
                try:
                    self.mirror.wait(timeout=2)
                except subprocess.TimeoutExpired:
                    self.mirror.kill()
                    self.mirror.wait(timeout=2)
            self.mirror = None

    def start_mirror(self, source, target):
        try:
            self.mirror = subprocess.Popen(["wl-mirror", "--fullscreen-output", target, "--title", "niri-display-modes-mirror", source],
                                           stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL,
                                           stderr=subprocess.DEVNULL, preexec_fn=stop_when_parent_dies)
        except OSError as exc:
            raise DisplayError(f"Could not start wl-mirror: {exc}") from exc
        for _ in range(50):
            if self.mirror.poll() is not None:
                self.mirror = None
                raise DisplayError("wl-mirror exited before the mirror was ready")
            windows = run("niri", "msg", "--json", "windows", json_output=True)
            workspaces = run("niri", "msg", "--json", "workspaces", json_output=True)
            ids = {w["id"] for w in workspaces if w.get("output") == target}
            if any(w.get("pid") == self.mirror.pid and w.get("workspace_id") in ids for w in windows):
                return
            time.sleep(0.1)
        self.stop_mirror()
        raise DisplayError(f"Mirror window did not appear on {target}")

    def select(self, mode, target, *, remember=True):
        if mode not in MODES:
            raise DisplayError("Invalid display mode")
        screens = outputs()
        internal = internal_output(screens)
        if target not in screens or target == internal:
            raise DisplayError("Select a connected external display")
        old_layout = dict(self.config.get("layout") or {})
        for name in (internal, target):
            logical = screens[name].get("logical")
            if logical:
                old_layout[name] = {"x": logical["x"], "y": logical["y"]}
        # Make a working display available before disabling either one.
        self.enable(internal if mode in {"internal", "duplicate", "extend"} else target)
        if mode in {"duplicate", "extend"}:
            self.enable(target)
        self.stop_mirror()
        self.mode = None
        if mode in {"extend", "duplicate"}:
            for name in (internal, target):
                position = old_layout.get(name)
                if isinstance(position, dict) and type(position.get("x")) is int and type(position.get("y")) is int:
                    self.output(name, "position", "set", position["x"], position["y"])
        if mode == "duplicate":
            self.start_mirror(internal, target)
        elif mode == "internal":
            self.output(target, "off")
        elif mode == "external":
            self.output(internal, "off")
        # Re-query: IPC success alone does not guarantee that the requested output is active.
        fresh = outputs()
        if mode in {"internal", "duplicate", "extend"} and not fresh.get(internal, {}).get("logical"):
            raise DisplayError("The laptop display is not active")
        if mode in {"external", "duplicate", "extend"} and not fresh.get(target, {}).get("logical"):
            raise DisplayError("The external display is not active")
        if mode == "internal" and fresh.get(target, {}).get("logical"):
            raise DisplayError("The external display did not turn off")
        if mode == "external" and fresh.get(internal, {}).get("logical"):
            raise DisplayError("The laptop display did not turn off")
        new_config = {"mode": mode, "external": identity(target, screens[target]), "layout": old_layout}
        if remember:
            save_config(new_config)
            self.config = new_config
        self.mode = mode
        self.error = None
        notify(LABELS[mode] + (" — screen sharing is active" if mode == "duplicate" else ""))

    def status(self):
        screens = outputs()
        internal = internal_output(screens)
        external = [{"name": name, "make": info.get("make"), "model": info.get("model"),
                     "active": bool(info.get("logical"))} for name, info in screens.items() if name != internal]
        selected = match_external(self.config.get("external"), screens)
        mode = self.mode
        laptop_on = bool(screens[internal].get("logical"))
        target_on = bool(screens.get(selected, {}).get("logical"))
        if mode == "internal" and (not laptop_on or (selected and target_on)):
            mode = None
        elif mode == "external" and (laptop_on or not target_on):
            mode = None
        elif mode in {"extend", "duplicate"} and (not laptop_on or not target_on):
            mode = None
        elif mode == "duplicate" and (self.mirror is None or self.mirror.poll() is not None):
            mode = None
        return {"internal": internal, "outputs": external, "mode": mode,
                "saved_mode": self.config.get("mode"), "selected": selected, "error": self.error}

    def reconcile(self):
        screens = outputs()
        internal = internal_output(screens)
        fingerprint = tuple(sorted((name, info.get("make"), info.get("model"), info.get("serial")) for name, info in screens.items()))
        if fingerprint == self.topology:
            if self.mirror is not None and self.mirror.poll() is not None:
                self.mirror = None
                self.mode = None
                self.error = "Mirror stopped unexpectedly; select Duplicate to retry"
                notify(self.error, True)
            return
        self.topology = fingerprint
        if not self.config:
            return
        target = match_external(self.config.get("external"), screens)
        if target is None:
            self.stop_mirror()
            if not screens[internal].get("logical"):
                self.enable(internal)
            self.mode = "internal"
            self.error = None
            return
        self.select(self.config["mode"], target, remember=False)

    def dispatch(self, request):
        action = request.get("action")
        if action == "status":
            return self.status()
        if action == "select":
            self.select(request.get("mode"), request.get("target"))
            return self.status()
        if action == "recover":
            screens = outputs()
            self.enable(internal_output(screens))
            self.stop_mirror()
            self.mode = None
            self.error = None
            return self.status()
        raise DisplayError("Unknown command")


def serve():
    RUNTIME.mkdir(mode=0o700, parents=True, exist_ok=True)
    os.chmod(RUNTIME, 0o700)
    with (RUNTIME / "lock").open("w") as lock:
        try:
            fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError:
            return
        controller = Controller()
        SOCKET.unlink(missing_ok=True)
        server = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
        server.bind(str(SOCKET))
        os.chmod(SOCKET, 0o600)
        server.listen(8)
        server.settimeout(2)
        stopping = False
        def stop(_signal, _frame):
            nonlocal stopping
            stopping = True
        signal.signal(signal.SIGTERM, stop)
        signal.signal(signal.SIGINT, stop)
        try:
            while not stopping:
                try:
                    controller.reconcile()
                except (DisplayError, OSError) as exc:
                    message = str(exc)
                    if message != controller.error:
                        notify(message, True)
                    controller.error = message
                    controller.mode = None
                try:
                    conn, _ = server.accept()
                except socket.timeout:
                    continue
                with conn:
                    conn.settimeout(2)
                    try:
                        raw = b""
                        while not raw.endswith(b"\n") and len(raw) < 8192:
                            chunk = conn.recv(8192 - len(raw))
                            if not chunk:
                                break
                            raw += chunk
                        request = json.loads(raw)
                        if not isinstance(request, dict):
                            raise DisplayError("Invalid request")
                        reply = {"ok": True, **controller.dispatch(request)}
                    except (DisplayError, OSError, ValueError, TypeError) as exc:
                        controller.error = str(exc)
                        reply = {"ok": False, "error": str(exc)}
                    try:
                        conn.sendall(json.dumps(reply).encode())
                    except OSError:
                        pass
        finally:
            controller.stop_mirror()
            # The Noctalia service may be disabled while the laptop screen is off.
            try:
                screens = outputs()
                laptop = internal_output(screens)
                if not screens[laptop].get("logical"):
                    controller.enable(laptop)
            except (DisplayError, OSError) as exc:
                print(f"Could not restore laptop display on shutdown: {exc}", file=sys.stderr)
            server.close()
            SOCKET.unlink(missing_ok=True)


def request(payload):
    try:
        with socket.socket(socket.AF_UNIX, socket.SOCK_STREAM) as client:
            client.settimeout(15)
            client.connect(str(SOCKET))
            client.sendall(json.dumps(payload).encode() + b"\n")
            chunks = []
            while chunk := client.recv(65536):
                chunks.append(chunk)
            return json.loads(b"".join(chunks))
    except (OSError, ValueError) as exc:
        return {"ok": False, "unavailable": True, "error": f"Display controller unavailable: {exc}"}


def emergency_recover():
    try:
        name = internal_output(outputs())
        run("niri", "msg", "output", name, "on")
        for _ in range(20):
            if outputs().get(name, {}).get("logical"):
                return {"ok": True}
            time.sleep(0.1)
        raise DisplayError(f"{name} did not turn on")
    except DisplayError as exc:
        return {"ok": False, "error": str(exc)}


def main():
    args = sys.argv[1:]
    if args == ["serve"]:
        serve()
        return 0
    if args == ["status"]:
        reply = request({"action": "status"})
    elif len(args) == 3 and args[0] == "select":
        reply = request({"action": "select", "mode": args[1], "target": args[2]})
    elif args == ["recover"]:
        reply = request({"action": "recover"})
        if reply.get("unavailable"):
            reply = emergency_recover()
        notify("Laptop display restored" if reply.get("ok") else reply.get("error", "Recovery failed"), not reply.get("ok"))
    else:
        print("Usage: controller.py serve | status | select MODE OUTPUT | recover", file=sys.stderr)
        return 2
    print(json.dumps(reply))
    return 0 if reply.get("ok") else 1


if __name__ == "__main__":
    sys.exit(main())
