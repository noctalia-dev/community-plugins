#!/usr/bin/env python3
"""Mic Backlight helper: drives an LED (the keyboard backlight by default) while
any application records from a microphone.

Started by service.luau through noctalia.runStream. It reports to the service
with one line per state change on stdout:

    ready <led> <max_brightness>
    live <source name> <application name>
    idle
    paused
    override
    error <message>

What it touches:
  * runs `pactl subscribe` and `pactl -f json list ...` to see which apps record;
  * in "voice" mode, runs `parec` on the same source to measure loudness
    (the audio is only measured, never stored or sent anywhere);
  * sets the LED through systemd-logind's Session.SetBrightness over the system
    D-Bus (no root), or writes /sys/class/leds/<led>/brightness when writable;
  * writes two small files in the plugin data directory: a lock file holding its
    pid, and a restore file holding the LED level to put back after a crash.
"""

import argparse
import array
import ctypes
import fcntl
import json
import math
import os
import select
import signal
import subprocess
import sys
import time

CLIENT_NAME = "noctalia-mic-backlight"
RATE = 16000
BLOCK = 320  # 20 ms of mono s16le at 16 kHz
PR_SET_PDEATHSIG = 1


class Exit(BaseException):
    pass


shutting_down = False


def emit(*parts):
    try:
        print(" ".join(str(p) for p in parts), flush=True)
    except (BrokenPipeError, OSError):
        # The service is gone; stop cleanly so the LED is restored.
        if not shutting_down:
            raise Exit()


def fail(message):
    emit("error", message)
    sys.exit(1)


# ── LED ──────────────────────────────────────────────────────────────────────


class Led:
    def __init__(self, name):
        if "/" in name or name in ("", ".", ".."):
            fail(f"invalid LED name '{name}'")
        self.name = name
        self.dir = f"/sys/class/leds/{name}"
        if not os.path.isdir(self.dir):
            fail(f"LED '{name}' not found under /sys/class/leds")
        self.max = int(self._read("max_brightness")) or 1
        self.direct = os.access(f"{self.dir}/brightness", os.W_OK)
        self.bus = None
        if not self.direct:
            try:
                from gi.repository import Gio, GLib
            except ImportError:
                fail("PyGObject (python3-gi) is required to set the LED through systemd-logind")
            self.GLib = GLib
            try:
                self.bus = Gio.bus_get_sync(Gio.BusType.SYSTEM)
            except Exception as e:
                fail(f"cannot connect to the system D-Bus: {e}")

    def _read(self, attr):
        with open(f"{self.dir}/{attr}") as f:
            return f.read().strip()

    def get(self):
        return int(self._read("brightness"))

    def set(self, value):
        value = max(0, min(self.max, int(value)))
        if self.direct:
            with open(f"{self.dir}/brightness", "w") as f:
                f.write(str(value))
            return
        self.bus.call_sync(
            "org.freedesktop.login1",
            "/org/freedesktop/login1/session/auto",
            "org.freedesktop.login1.Session",
            "SetBrightness",
            self.GLib.Variant("(ssu)", ("leds", self.name, value)),
            None, 0, -1, None)


# ── Recording detection ──────────────────────────────────────────────────────


def pactl_json(*args):
    out = subprocess.run(["pactl", "-f", "json", *args], capture_output=True, text=True)
    try:
        return json.loads(out.stdout or "[]")
    except json.JSONDecodeError:
        return []


def find_recording(ignored):
    """Return (source name, app name) for a mic some other app records from, or None."""
    sources = {s["index"]: s["name"] for s in pactl_json("list", "short", "sources")
               if not s["name"].endswith(".monitor")}
    for o in pactl_json("list", "source-outputs"):
        props = o.get("properties", {})
        app = props.get("application.name", "")
        if app == CLIENT_NAME or o.get("source") not in sources:
            continue
        # Audio plumbing, not an app: e.g. the Asahi mic DSP filter chain reads
        # the raw mics to feed the processed source apps actually record from.
        if props.get("node.passive") == "true" or \
                props.get("node.link-group", "").startswith("filter-chain"):
            continue
        names = {app.lower(), props.get("application.process.binary", "").lower()}
        if names & ignored:
            continue
        return sources[o["source"]], app or "unknown"
    return None


# ── Driving the LED while the mic is live ────────────────────────────────────


class Levels:
    """The room's noise level and the speaker's loud level, so the LED's range
    fits the mic and the voice instead of fixed dB values.

    The noise floor moves down fast and up slowly, so it settles in the quiet
    gaps between words. The loud level jumps up to loud blocks and sinks
    slowly, so it holds the voice's recent peaks. Kept for the life of the
    helper, so each live period starts from what it learned.
    """

    DOWN, UP = 0.04, 0.004  # noise floor, per 20 ms block: falls in ~0.5 s, rises over ~5 s
    PEAK_UP, PEAK_DOWN = 0.2, 0.0005  # loud level: rises within ~0.1 s, sinks over ~40 s
    LOWEST_DB = -70  # gated mics send digital silence between words; stop there
    MARGIN_DB = 8  # the LED starts rising this far above the noise floor
    HEADROOM_DB = 4  # full brightness this far under the loud level, so loud words reach it
    MIN_SPAN_DB = 16  # and at least this far above where the LED starts rising

    def __init__(self):
        self.noise = -50.0
        self.loud = -20.0

    def thresholds(self, db):
        db = max(db, self.LOWEST_DB)
        self.noise += (db - self.noise) * (self.DOWN if db < self.noise else self.UP)
        self.loud += (db - self.loud) * (self.PEAK_UP if db > self.loud else self.PEAK_DOWN)
        quiet = self.noise + self.MARGIN_DB
        return quiet, max(self.loud - self.HEADROOM_DB, quiet + self.MIN_SPAN_DB)


LEVELS = Levels()


class Session:
    """One live period: remembers the LED level, drives it, then restores it."""

    def __init__(self, args, led, source):
        self.args, self.led = args, led
        self.saved = led.get()
        self.sent = None
        self.overridden = False
        self.proc = None
        self.buf = b""
        self.step = max(1, led.max // 128)  # smallest change worth writing
        self.tolerance = led.max // 128  # readback slack before assuming a user change
        self.write_failed = False
        self.floor = led.max * args.floor / 100
        self.peak = led.max * args.peak / 100
        self.level = 0.0  # smoothed brightness, 0..1 in apparent brightness
        write_restore(args.restore_file, led.name, self.saved)
        if args.mode == "voice":
            self.open(source)
        else:
            self.drive(self.peak)

    def open(self, source):
        self.source = source
        self.opened_at = time.monotonic()
        self.proc = subprocess.Popen(
            ["parec", "-d", source, "--client-name", CLIENT_NAME, "--raw",
             "--format=s16le", f"--rate={RATE}", "--channels=1", "--latency-msec=20"],
            stdout=subprocess.PIPE, stderr=subprocess.DEVNULL)

    def retarget(self, source):
        if self.args.mode != "voice":
            return
        if self.proc and source == self.source:
            return
        if self.proc is None and time.monotonic() - self.opened_at < 1:
            return  # parec just failed; do not spin
        self.stop_meter()
        self.buf = b""
        self.open(source)

    def fileno(self):
        return self.proc.stdout.fileno()

    GAMMA = 2.2  # eyes see low LED levels as much brighter than they are

    def perceived(self, t):
        """LED value for t in 0..1, evenly spaced in apparent brightness."""
        lo, hi = ((v / self.led.max) ** (1 / self.GAMMA) for v in (self.floor, self.peak))
        return self.led.max * (lo + (hi - lo) * t) ** self.GAMMA

    def drive(self, value):
        if self.overridden:
            return
        value = round(value)
        if self.sent is not None and abs(value - self.sent) < self.step:
            return
        # Someone else (the backlight keys, another daemon) changed the LED since
        # our last write: hand control back and leave their level in place.
        if self.sent is not None and abs(self.led.get() - self.sent) > self.tolerance:
            self.overridden = True
            remove_restore(self.args.restore_file)
            emit("override")
            return
        try:
            self.led.set(value)
        except Exception as e:
            # e.g. logind refuses an inactive session after a VT switch: skip this
            # write and keep running instead of killing the service.
            if not self.write_failed:
                self.write_failed = True
                emit("error", f"could not set LED: {e}")
            return
        self.sent = value

    def feed(self):
        """Read meter audio; returns False when parec has exited."""
        data = os.read(self.fileno(), 4096)
        if not data:
            return False
        self.buf += data
        a = self.args
        while len(self.buf) >= BLOCK * 2:
            chunk, self.buf = self.buf[:BLOCK * 2], self.buf[BLOCK * 2:]
            s = array.array("h", chunk)
            rms = math.sqrt(sum(x * x for x in s) / len(s)) or 1e-9
            db = 20 * math.log10(rms / 32768)
            quiet, loud = LEVELS.thresholds(db) if a.adaptive else (a.quiet_db, a.loud_db)
            t = min(max((db - quiet) / (loud - quiet), 0.0), 1.0)
            k = a.attack if t > self.level else a.release
            self.level += (t - self.level) * k  # smooth in apparent brightness so fades look even
            self.drive(self.perceived(self.level))
        return True

    def stop_meter(self):
        if self.proc:
            self.proc.terminate()
            try:
                self.proc.wait(timeout=2)
            except subprocess.TimeoutExpired:
                self.proc.kill()
            self.proc = None

    def close(self):
        self.stop_meter()
        if not self.overridden and self.sent is not None:
            # Catch a change made since our last write (steady mode writes only once).
            self.overridden = abs(self.led.get() - self.sent) > self.tolerance
        if not self.overridden:
            try:
                self.led.set(self.saved)
            except Exception as e:  # keep shutting down even if D-Bus is gone
                emit("error", f"could not restore LED: {e}")
                return
        remove_restore(self.args.restore_file)


# ── Files in the plugin data directory ───────────────────────────────────────


def write_restore(path, led, value):
    if path:
        tmp = path + ".tmp"
        with open(tmp, "w") as f:
            f.write(f"{led} {value}\n")
        os.replace(tmp, path)


def remove_restore(path):
    if path:
        try:
            os.remove(path)
        except FileNotFoundError:
            pass


def recover(path, led):
    """A previous helper died while live (SIGKILL, crash): put its LED back."""
    if not path or not os.path.exists(path):
        return
    try:
        with open(path) as f:
            name, value = f.read().split()
        if name == led.name:
            led.set(int(value))
    except Exception:
        pass
    remove_restore(path)


def start_keeper(restore_file, lock_file):
    """Fork a tiny process that puts the LED back if this helper dies uncleanly.

    Noctalia may follow SIGTERM with SIGKILL to the helper's process group within
    milliseconds, so in-process cleanup is not guaranteed. The keeper runs in its
    own session (outside that group), blocks on a pipe this process holds open,
    and when the pipe closes (this process exited, however it died) restores the
    level saved in the restore file, if one is left. A clean exit removes that
    file first, so the keeper then has nothing to do. Returns the pipe's write
    end, which must stay open for the life of the helper.
    """
    if not restore_file:
        return None
    r, w = os.pipe()
    if os.fork():
        os.close(r)
        return w
    try:
        os.close(w)
        os.setsid()
        devnull = os.open(os.devnull, os.O_RDWR)
        for fd in (0, 1, 2):  # do not hold the service's output pipe open
            os.dup2(devnull, fd)
        signal.signal(signal.SIGTERM, signal.SIG_DFL)
        signal.signal(signal.SIGINT, signal.SIG_IGN)
        signal.signal(signal.SIGHUP, signal.SIG_IGN)
        while os.read(r, 64):
            pass
        # Hold the helper lock while restoring, so a helper starting right now
        # waits for us instead of racing on the restore file.
        if lock_file:
            fcntl.flock(os.open(lock_file, os.O_RDWR | os.O_CREAT, 0o600), fcntl.LOCK_EX)
        if os.path.exists(restore_file):
            with open(restore_file) as f:
                name = f.read().split()[0]
            recover(restore_file, Led(name))
    except BaseException:
        pass
    finally:
        os._exit(0)


def take_lock(path):
    """Become the only helper: stop an older one (e.g. left over from a reload)."""
    fd = os.open(path, os.O_RDWR | os.O_CREAT, 0o600)
    try:
        fcntl.flock(fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
    except BlockingIOError:
        try:
            pid = int(os.pread(fd, 32, 0).decode().strip() or 0)
            with open(f"/proc/{pid}/cmdline", "rb") as f:
                if os.path.basename(__file__).encode() in f.read():
                    os.kill(pid, signal.SIGTERM)
        except (ValueError, OSError):
            pass
        deadline = time.monotonic() + 5
        while True:
            try:
                fcntl.flock(fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
                break
            except BlockingIOError:
                if time.monotonic() > deadline:
                    fail("another mic-backlight helper is still running")
                time.sleep(0.1)
    os.ftruncate(fd, 0)
    os.pwrite(fd, str(os.getpid()).encode(), 0)
    return fd  # kept open for the life of the process


# ── Main loop ────────────────────────────────────────────────────────────────


def parse_args():
    p = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    p.add_argument("--led", default="kbd_backlight")
    p.add_argument("--mode", choices=("voice", "steady"), default="voice")
    p.add_argument("--floor", type=float, default=3, help="percent while live and silent")
    p.add_argument("--peak", type=float, default=100, help="percent at loud speech")
    p.add_argument("--adaptive", action="store_true",
                   help="set thresholds from the room's noise and the voice's loud level instead of --quiet-db/--loud-db")
    p.add_argument("--quiet-db", type=float, default=-41)
    p.add_argument("--loud-db", type=float, default=-30)
    p.add_argument("--attack", type=float, default=0.25)
    p.add_argument("--release", type=float, default=0.08)
    p.add_argument("--ignore", action="append", default=[], help="app name to ignore")
    p.add_argument("--pause-file", default="")
    p.add_argument("--restore-file", default="")
    p.add_argument("--lock-file", default="")
    a = p.parse_args()
    a.floor = min(max(a.floor, 0), 100)
    a.peak = min(max(a.peak, a.floor), 100)
    if a.loud_db <= a.quiet_db:
        a.loud_db = a.quiet_db + 1
    a.attack = min(max(a.attack, 0.01), 1)
    a.release = min(max(a.release, 0.01), 1)
    a.ignore = {n.strip().lower() for n in a.ignore if n.strip()}
    return a


def main():
    global shutting_down
    args = parse_args()
    # Get SIGTERM if the process that started us goes away, so the LED is restored.
    try:
        ctypes.CDLL(None, use_errno=True).prctl(PR_SET_PDEATHSIG, signal.SIGTERM)
    except (OSError, AttributeError):
        pass

    def on_signal(*_):
        # The host signals us and our shell parent dies right after (PDEATHSIG),
        # so a second SIGTERM can land mid-cleanup: only the first one counts.
        global shutting_down
        if shutting_down:
            return
        shutting_down = True
        raise Exit()

    signal.signal(signal.SIGTERM, on_signal)
    signal.signal(signal.SIGINT, on_signal)
    signal.signal(signal.SIGHUP, on_signal)

    keeper = start_keeper(args.restore_file, args.lock_file)  # noqa: F841
    lock = take_lock(args.lock_file) if args.lock_file else None  # noqa: F841
    led = Led(args.led)
    recover(args.restore_file, led)
    emit("ready", led.name, led.max)

    session = None
    sub = None
    paused = None
    dirty = True
    try:
        while True:
            if sub is None:
                sub = subprocess.Popen(["pactl", "subscribe"], stdout=subprocess.PIPE,
                                       stderr=subprocess.DEVNULL, bufsize=0)
                dirty = True

            now_paused = bool(args.pause_file) and os.path.exists(args.pause_file)
            if now_paused != paused:
                paused, dirty = now_paused, True
                emit("paused" if paused else "idle")

            if dirty:
                dirty = False
                found = None if paused else find_recording(args.ignore)
                if found and session is None:
                    session = Session(args, led, found[0])
                    emit("live", found[0], found[1])
                elif found:
                    session.retarget(found[0])
                elif session:
                    session.close()
                    session = None
                    if not paused:
                        emit("idle")

            fds = [sub.stdout] + ([session] if session and session.proc else [])
            ready, _, _ = select.select(fds, [], [], 1.0)

            if sub.stdout in ready:
                data = os.read(sub.stdout.fileno(), 4096)
                if not data:
                    # PipeWire went away (restart, logout): wait and reconnect.
                    sub.wait()
                    sub = None
                    if session:
                        session.close()
                        session = None
                        emit("idle")
                    time.sleep(2)
                    continue
                if b"source" in data:
                    dirty = True

            if session and session.proc and session in ready and not session.feed():
                session.stop_meter()
                dirty = True
            elif session and session.proc is None and args.mode == "voice":
                dirty = True  # meter died while the app still records: retry (rate-limited)
    except Exit:
        pass
    finally:
        shutting_down = True
        if session:
            session.close()
        if sub:
            sub.terminate()


if __name__ == "__main__":
    main()
