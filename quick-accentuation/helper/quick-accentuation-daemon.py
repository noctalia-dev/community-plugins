#!/usr/bin/env python3
"""
Quick Accentuation helper daemon.

Reads /dev/input/event* WITHOUT grabbing the device, detects the
"hold trigger letter + press Space" gesture, drives the Noctalia selector
panel over IPC, and injects the chosen accent with wtype.

Safety model
------------
- The device is never grabbed: normal typing is never blocked.
- The UI is a Noctalia [[panel]], not a layer. Panels always close with
  Escape or an outside click, so a crashed helper can never trap the
  keyboard.
- Every event batch is processed inside try/except; on any failure the panel
  is closed, state is reset, and the daemon keeps running.
- SIGINT/SIGTERM close the panel before exiting.

Gesture rules (strict)
----------------------
- Trigger down -> HOLDING.
- hold_ms elapsed -> ARMED. The activation window starts now.
- First Space inside the window -> OPEN. The panel appears.
- Space outside the window -> ignored, and the gesture is latched until the
  trigger is released. It cannot be re-armed by pressing Space again.
- Space while OPEN -> cycle (one step per press; key repeats are ignored).
- Trigger release while OPEN -> close panel, wait for focus, inject.
- Escape -> close panel and latch until the trigger is released.

The first Space is seen by the focused application before the panel can open
(the daemon cannot grab the keyboard). Therefore the injector deletes that
leaked Space plus the original trigger character, then types the accent.
Only those two characters are deleted so the replacement never eats into the
word before the trigger.
"""

from __future__ import annotations

import fcntl
import json
import os
import select
import shutil
import signal
import struct
import subprocess
import sys
import time
import tomllib
import traceback
from dataclasses import dataclass, field
from glob import glob
from pathlib import Path
from typing import Protocol

PLUGIN_ID = "fagdev07/quick-accentuation"
PANEL_ID = f"{PLUGIN_ID}:selector"

EV_KEY = 0x01
KEY_DOWN = 1
KEY_UP = 0
KEY_REPEAT = 2

KEY_ESC = 1
KEY_BACKSPACE = 14
KEY_LEFTSHIFT = 42
KEY_RIGHTSHIFT = 54
KEY_SPACE = 57

KEY_CODES = {
    16: "q", 17: "w", 18: "e", 19: "r", 20: "t", 21: "y", 22: "u", 23: "i", 24: "o", 25: "p",
    30: "a", 31: "s", 32: "d", 33: "f", 34: "g", 35: "h", 36: "j", 37: "k", 38: "l",
    44: "z", 45: "x", 46: "c", 47: "v", 48: "b", 49: "n", 50: "m",
    2: "1", 3: "2", 4: "3", 5: "4", 6: "5", 7: "6", 8: "7", 9: "8", 10: "9", 11: "0",
    12: "-", 13: "=", 26: "[", 27: "]", 39: ";", 40: "'", 41: "`", 43: "\\",
    51: ",", 52: ".", 53: "/",
    KEY_SPACE: "space",
    KEY_ESC: "esc", 28: "enter", KEY_BACKSPACE: "backspace",
}

CHAR_TO_CODE = {}
for _code, _char in KEY_CODES.items():
    if _char not in CHAR_TO_CODE:
        CHAR_TO_CODE[_char] = _code

PROJECT_ROOT = Path(__file__).resolve().parent.parent
VARIANTS_PATH = PROJECT_ROOT / "variants.json"

EVENT_FMT = "llHHi"
EVENT_SIZE = struct.calcsize(EVENT_FMT)

DEFAULT_TRIGGERS = ("a", "e", "i", "o", "u", "n")


def log(msg: str) -> None:
    line = f"[quick-accentuation] {msg}"
    print(line, flush=True)
    _append_log_file(line)


LOG_MAX_BYTES = 256 * 1024
_log_file_failed = False
_LOCK_FD: int | None = None


def _append_log_file(line: str) -> None:
    """Mirror the log into QUICK_ACCENTUATION_LOG_FILE (set by service.luau).

    File logging is opt-in: a manual run keeps stdout only, so tests and ad-hoc
    invocations never touch the Noctalia state directory. The file is truncated
    once it grows past LOG_MAX_BYTES.
    """
    global _log_file_failed
    if _log_file_failed:
        return
    raw = os.environ.get("QUICK_ACCENTUATION_LOG_FILE")
    if not raw:
        return
    try:
        path = Path(raw).expanduser()
        path.parent.mkdir(parents=True, exist_ok=True)
        if path.exists() and path.stat().st_size > LOG_MAX_BYTES:
            path.write_text("", encoding="utf-8")
        with open(path, "a", encoding="utf-8") as handle:
            handle.write(line + "\n")
    except OSError:
        _log_file_failed = True


# --- Paths -----------------------------------------------------------------


def noctalia_state_home() -> Path:
    env = os.environ.get("NOCTALIA_STATE_HOME")
    if env:
        return Path(env).expanduser()
    xdg = os.environ.get("XDG_STATE_HOME")
    if xdg:
        return Path(xdg).expanduser() / "noctalia"
    return Path.home() / ".local/state/noctalia"


def noctalia_settings_path() -> Path:
    return noctalia_state_home() / "settings.toml"


def panel_state_path() -> Path:
    return noctalia_state_home() / "plugins/data" / PLUGIN_ID / "panel-state"


def triggers_conf_path() -> Path:
    return noctalia_state_home() / "plugins/data" / PLUGIN_ID / "triggers.conf"


def helper_config_path() -> Path:
    env = os.environ.get("QUICK_ACCENTUATION_CONFIG")
    if env:
        return Path(env).expanduser()
    return Path.home() / ".config/quick-accentuation/config.json"


# --- Settings ---------------------------------------------------------------


@dataclass
class Settings:
    hold_ms: int = 200
    window_ms: int = 650
    activator_key: str = "space"
    triggers: tuple[str, ...] = DEFAULT_TRIGGERS
    variants: dict[str, list[str]] = field(default_factory=dict)
    backspace: bool = True
    focus_delay_ms: int = 150


def _clamp(value: int, low: int, high: int) -> int:
    return max(low, min(high, int(value)))


def parse_triggers(value) -> tuple[str, ...] | None:
    if isinstance(value, str):
        parts = [part.strip().lower() for part in value.split(",")]
    elif isinstance(value, (list, tuple)):
        parts = [str(part).strip().lower() for part in value]
    else:
        return None
    parsed = tuple(part for part in parts if len(part) == 1 and part.isalpha())
    return parsed or None


def load_variants(path: Path | None = None) -> dict[str, list[str]]:
    target = path or VARIANTS_PATH
    try:
        data = json.loads(target.read_text(encoding="utf-8"))
    except Exception as exc:
        log(f"variants load error ({target}): {exc}")
        return {}

    variants: dict[str, list[str]] = {}
    if isinstance(data, dict):
        for key, values in data.items():
            if isinstance(values, list):
                cleaned = [str(value) for value in values if str(value) != ""]
                if cleaned:
                    variants[str(key).lower()] = cleaned
    if not variants:
        log("variants file is empty or invalid; accents will fall back to the base letter")
    return variants


def parse_variant_list(value) -> list[str] | None:
    """Parse a comma-separated accent list from a setting string."""
    if isinstance(value, str):
        parts = [p.strip() for p in value.replace("\n", ",").split(",")]
    elif isinstance(value, (list, tuple)):
        parts = [str(p).strip() for p in value]
    else:
        return None
    cleaned = [p for p in parts if p]
    return cleaned or None


def _decode_conf_escapes(s: str) -> str:
    """Decode \\uXXXX escapes used to keep triggers.conf ASCII-safe."""
    import re
    def repl(m):
        try:
            return chr(int(m.group(1), 16))
        except Exception:
            return m.group(0)
    return re.sub(r"\\u([0-9a-fA-F]{4})", repl, s)


def load_triggers_conf(path: Path | None = None) -> tuple[tuple[str, ...], dict[str, list[str]]] | None:
    """Load triggers from the config panel's triggers.conf.

    Format: one line per trigger, CHAR=variant1,variant2,...
    Values may contain \\uXXXX escapes for non-ASCII safety.
    Returns (triggers_tuple, variants_dict) or None if missing/invalid.
    """
    target = path or triggers_conf_path()
    try:
        raw = target.read_text(encoding="utf-8")
    except FileNotFoundError:
        return None
    except Exception as exc:
        log(f"triggers.conf read error ({target}): {exc}")
        return None

    order: list[str] = []
    variants: dict[str, list[str]] = {}
    for line in raw.splitlines():
        line = line.strip()
        if not line or line.startswith("#"):
            continue
        if "=" not in line:
            continue
        char_part, rest = line.split("=", 1)
        char = _decode_conf_escapes(char_part.strip())
        if len(char) != 1:
            continue
        char = char.lower()
        parsed = parse_variant_list(_decode_conf_escapes(rest))
        if not parsed:
            parsed = [char]
        if char not in variants:
            order.append(char)
        variants[char] = parsed

    if not order:
        return None
    return tuple(order), variants


def load_settings(
    settings_path: Path | None = None,
    config_path: Path | None = None,
    triggers_path: Path | None = None,
) -> Settings:
    settings = Settings()
    settings.variants = load_variants()

    path = settings_path or noctalia_settings_path()
    if path.exists():
        try:
            data = tomllib.loads(path.read_text(encoding="utf-8"))
            plugin_settings = data.get("plugin_settings", {})
            values = plugin_settings.get(PLUGIN_ID, {}) if isinstance(plugin_settings, dict) else {}
            if isinstance(values, dict):
                if "hold_ms" in values:
                    settings.hold_ms = int(values["hold_ms"])
                if "activation_window_ms" in values:
                    settings.window_ms = int(values["activation_window_ms"])
                if "activator_key" in values:
                    ak = str(values["activator_key"]).strip().lower()
                    if ak:
                        settings.activator_key = ak
                if "focus_delay_ms" in values:
                    settings.focus_delay_ms = int(values["focus_delay_ms"])
                if "backspace_before_inject" in values:
                    settings.backspace = bool(values["backspace_before_inject"])
                triggers = parse_triggers(values.get("triggers"))
                if triggers:
                    settings.triggers = triggers
                # Per-trigger variant overrides: variants_a, variants_e, ...
                for k, v in values.items():
                    if isinstance(k, str) and k.startswith("variants_") and len(k) == 10:
                        char = k[-1].lower()
                        if char.isalpha():
                            parsed = parse_variant_list(v)
                            if parsed:
                                settings.variants[char] = parsed
        except Exception as exc:
            log(f"noctalia settings load error ({path}): {exc}")

    override = config_path or helper_config_path()
    if override.exists():
        try:
            data = json.loads(override.read_text(encoding="utf-8"))
            if isinstance(data, dict):
                if "hold_ms" in data:
                    settings.hold_ms = int(data["hold_ms"])
                if "activation_window_ms" in data:
                    settings.window_ms = int(data["activation_window_ms"])
                if "activator_key" in data:
                    ak = str(data["activator_key"]).strip().lower()
                    if ak:
                        settings.activator_key = ak
                if "focus_delay_ms" in data:
                    settings.focus_delay_ms = int(data["focus_delay_ms"])
                if "backspace_before_inject" in data:
                    settings.backspace = bool(data["backspace_before_inject"])
                triggers = parse_triggers(data.get("triggers"))
                if triggers:
                    settings.triggers = triggers
                # Allow variant overrides in helper config too
                variants_override = data.get("variants")
                if isinstance(variants_override, dict):
                    for k, v in variants_override.items():
                        parsed = parse_variant_list(v)
                        if parsed:
                            settings.variants[str(k).lower()] = parsed
        except Exception as exc:
            log(f"helper config load error ({override}): {exc}")

    # Dynamic config panel (triggers.conf) takes precedence for triggers/variants
    conf = load_triggers_conf(triggers_path)
    if conf is not None:
        conf_triggers, conf_variants = conf
        settings.triggers = conf_triggers
        settings.variants.update(conf_variants)

    env_hold = os.environ.get("QUICK_ACCENTUATION_HOLD_MS")
    if env_hold:
        settings.hold_ms = int(env_hold)
    env_window = os.environ.get("QUICK_ACCENTUATION_WINDOW_MS")
    if env_window:
        settings.window_ms = int(env_window)
    env_focus = os.environ.get("QUICK_ACCENTUATION_FOCUS_DELAY_MS")
    if env_focus:
        settings.focus_delay_ms = int(env_focus)

    settings.hold_ms = _clamp(settings.hold_ms, 50, 5000)
    settings.window_ms = _clamp(settings.window_ms, 50, 10000)
    settings.focus_delay_ms = _clamp(settings.focus_delay_ms, 0, 2000)
    return settings


# --- Device discovery -------------------------------------------------------


def _device_name(event_path: str) -> str:
    name_path = event_path.replace("/dev/input/", "/sys/class/input/") + "/device/name"
    try:
        return Path(name_path).read_text(encoding="utf-8").strip()
    except Exception:
        return ""


def _capability_bit(caps_hex: str, bit: int) -> bool:
    """Check a KEY_* bit in sysfs capabilities/key (64-bit words, MSW first)."""
    words = caps_hex.split()
    index = len(words) - 1 - (bit // 64)
    if index < 0:
        return False
    try:
        return bool(int(words[index], 16) & (1 << (bit % 64)))
    except ValueError:
        return False


def _is_keyboard_device(event_path: str) -> bool:
    name = _device_name(event_path).lower()
    skip_tokens = [
        "power button", "sleep button", "lid switch", "video bus", "hdmi",
        "headphone", "mic", "speaker", "hda", "ydotoold", "ydotool",
        "dotool", "wtype", "uinput", "virtual",
    ]
    if any(token in name for token in skip_tokens):
        return False

    cap_path = event_path.replace("/dev/input/", "/sys/class/input/") + "/device/capabilities/key"
    try:
        caps_hex = Path(cap_path).read_text(encoding="utf-8").strip()
    except Exception:
        return False
    if not caps_hex:
        return False

    # A real keyboard has letters and Space. This excludes mice, touchpads,
    # power buttons, and other event devices.
    return all(_capability_bit(caps_hex, bit) for bit in (30, 44, KEY_SPACE))


def open_keyboard_devices() -> list[tuple[int, str]]:
    devices: list[tuple[int, str]] = []
    for path in sorted(glob("/dev/input/event*")):
        try:
            if not _is_keyboard_device(path):
                continue
            fd = os.open(path, os.O_RDONLY | os.O_NONBLOCK)
        except OSError as exc:
            log(f"cannot open {path}: {exc}")
            continue
        name = _device_name(path) or path
        devices.append((fd, name))
        log(f"listening: {path} ({name})")
    return devices


def read_events(fd: int):
    try:
        data = os.read(fd, EVENT_SIZE * 64)
    except (BlockingIOError, OSError):
        return
    for offset in range(0, len(data) - EVENT_SIZE + 1, EVENT_SIZE):
        _sec, _usec, etype, code, value = struct.unpack_from(EVENT_FMT, data, offset)
        yield etype, code, value


# --- Sink interface ---------------------------------------------------------


class Sink(Protocol):
    def open_panel(self, trigger: str, variants: list[str], index: int) -> None: ...
    def cycle_panel(self, index: int) -> None: ...
    def close_panel(self) -> None: ...
    def inject(self, text: str, backspaces: int) -> None: ...
    def read_panel_state(self) -> str: ...
    def write_panel_state(self, value: str) -> None: ...
    def log(self, msg: str) -> None: ...


class NoctaliaSink:
    """Real side effects: Noctalia IPC, panel-state file, wtype injection."""

    def __init__(self, focus_delay_ms: int = 150, state_path: Path | None = None):
        self.focus_delay_ms = focus_delay_ms
        self.state_path = state_path or panel_state_path()
        self.noctalia = shutil.which("noctalia")
        self.wtype = shutil.which("wtype")
        self.ydotool = shutil.which("ydotool")
        self.dotool = shutil.which("dotool")
        self.wl_copy = shutil.which("wl-copy")
        if not self.noctalia:
            log("warning: 'noctalia' not found in PATH; panel IPC will be skipped")

    def log(self, msg: str) -> None:
        log(msg)

    def _run(self, args: list[str], timeout: float = 2.0):
        try:
            result = subprocess.run(
                args,
                stdout=subprocess.PIPE,
                stderr=subprocess.PIPE,
                text=True,
                timeout=timeout,
            )
            if result.returncode != 0:
                self.log(
                    f"command failed rc={result.returncode}: {' '.join(args)} "
                    f"stderr={result.stderr.strip()!r}"
                )
            return result
        except FileNotFoundError:
            self.log(f"command not found: {args[0]}")
        except subprocess.TimeoutExpired:
            self.log(f"command timed out: {' '.join(args)}")
        except Exception as exc:
            self.log(f"command error ({args[0]}): {exc}")
        return None

    # --- panel-state file ---

    def read_panel_state(self) -> str:
        try:
            return self.state_path.read_text(encoding="utf-8").strip()
        except FileNotFoundError:
            return ""
        except Exception as exc:
            self.log(f"panel-state read error: {exc}")
            return ""

    def write_panel_state(self, value: str) -> None:
        try:
            self.state_path.parent.mkdir(parents=True, exist_ok=True)
            tmp = self.state_path.with_suffix(".tmp")
            tmp.write_text(value, encoding="utf-8")
            os.replace(tmp, self.state_path)
        except Exception as exc:
            self.log(f"panel-state write error: {exc}")

    # --- Noctalia IPC ---

    def _msg(self, *args: str) -> None:
        if not self.noctalia:
            return
        self._run([self.noctalia, "msg", *args])

    def open_panel(self, trigger: str, variants: list[str], index: int) -> None:
        # The panel runtime in Noctalia 5.6.0 has no JSON decoder, so the
        # context is a simple delimited string: char|index|v1,v2,...
        context = f"{trigger}|{index}|{','.join(variants)}"
        self._msg("panel-open", PANEL_ID, context)

    def cycle_panel(self, index: int) -> None:
        self._msg("plugin", PANEL_ID, "all", "cycle", str(index))

    def close_panel(self) -> None:
        self._msg("panel-close", PANEL_ID)
        self.write_panel_state("closed")

    # --- Injection ---

    def inject(self, text: str, backspaces: int) -> None:
        # The panel must be gone and focus must be back on the application.
        if self.focus_delay_ms > 0:
            time.sleep(self.focus_delay_ms / 1000.0)
        # Safety: never type into our own panel if the close raced with focus.
        self.close_panel()
        time.sleep(0.03)

        backspaces = max(0, int(backspaces))
        if self.wtype and self._inject_wtype(text, backspaces):
            return
        if self.ydotool and self._inject_ydotool(text, backspaces):
            return
        if self.dotool and self._inject_dotool(text, backspaces):
            return
        if self.wl_copy:
            self._run([self.wl_copy, "--", text])
            self.log("no key injector available; accent copied to clipboard instead")
            return
        self.log("ERROR: no key injector (wtype/ydotool/dotool/wl-copy) available")

    def _inject_wtype(self, text: str, backspaces: int) -> bool:
        for _ in range(backspaces):
            result = self._run([self.wtype, "-P", "backspace", "-p", "backspace"])
            if result is None or result.returncode != 0:
                return False
        result = self._run([self.wtype, text])
        return result is not None and result.returncode == 0

    def _inject_ydotool(self, text: str, backspaces: int) -> bool:
        if backspaces:
            keys = ["14:1", "14:0"] * backspaces
            result = self._run([self.ydotool, "key", *keys])
            if result is None or result.returncode != 0:
                return False
        result = self._run([self.ydotool, "type", "--", text])
        return result is not None and result.returncode == 0

    def _inject_dotool(self, text: str, backspaces: int) -> bool:
        commands = "key backspace\n" * backspaces + f"type {text}\n"
        try:
            result = subprocess.run(
                [self.dotool],
                input=commands,
                stdout=subprocess.PIPE,
                stderr=subprocess.PIPE,
                text=True,
                timeout=3.0,
            )
            if result.returncode != 0:
                self.log(f"dotool failed rc={result.returncode} stderr={result.stderr.strip()!r}")
                return False
            return True
        except Exception as exc:
            self.log(f"dotool error: {exc}")
            return False


# --- Gesture engine ---------------------------------------------------------


class Engine:
    """Pure state machine. Call tick() and on_key(); it drives the Sink."""

    IDLE = "idle"
    HOLDING = "holding"
    ARMED = "armed"
    OPEN = "open"
    LATCH = "latch"

    def __init__(self, settings: Settings, sink: Sink):
        self.settings = settings
        self.sink = sink
        self.trigger_codes = {
            CHAR_TO_CODE[trigger]: trigger
            for trigger in settings.triggers
            if trigger in CHAR_TO_CODE
        }
        self.activator_code = self._resolve_activator(settings.activator_key)
        self.shift_keys: set[int] = set()
        self._reset()

    @staticmethod
    def _resolve_activator(key: str) -> int:
        k = str(key).strip().lower()
        code = CHAR_TO_CODE.get(k)
        if code is not None:
            return code
        # Accept common aliases
        aliases = {" ": KEY_SPACE, "spacebar": KEY_SPACE}
        return aliases.get(k, KEY_SPACE)

    # --- public API ---

    def reset(self) -> None:
        self._reset()

    def update_settings(self, settings: Settings) -> None:
        """Apply new settings without interrupting an in-flight gesture."""
        self.settings = settings
        self.trigger_codes = {
            CHAR_TO_CODE[trigger]: trigger
            for trigger in settings.triggers
            if trigger in CHAR_TO_CODE
        }
        self.activator_code = self._resolve_activator(settings.activator_key)

    def tick(self, now: float) -> None:
        if self.state == self.HOLDING:
            if now - self.hold_start >= self.settings.hold_ms / 1000.0:
                self.state = self.ARMED
                self.armed_at = now
                self.sink.log(
                    f"HOLD OK trigger={self.trigger_char!r} -> ARMED "
                    f"(window={self.settings.window_ms}ms)"
                )
        elif self.state == self.ARMED:
            if now - self.armed_at > self.settings.window_ms / 1000.0:
                self.state = self.LATCH
                self.sink.log("WINDOW EXPIRED -> gesture latched until trigger release")
        elif self.state == self.OPEN:
            self._sync_panel_state()

    def on_key(self, code: int, value: int, now: float) -> None:
        if code in (KEY_LEFTSHIFT, KEY_RIGHTSHIFT):
            if value == KEY_DOWN:
                self.shift_keys.add(code)
            elif value == KEY_UP:
                self.shift_keys.discard(code)
            return

        if self.state != self.IDLE and code == self.trigger_code:
            if value == KEY_REPEAT:
                if self.state in (self.HOLDING, self.ARMED):
                    self.pre_open_repeats += 1
                return
            if value == KEY_UP:
                self._on_trigger_up()
                return
            return

        if value != KEY_DOWN:
            return

        if code in self.trigger_codes:
            self._on_trigger_down(code, now)
        elif code == self.activator_code:
            self._on_activator(now)
        elif code == KEY_ESC:
            self._on_escape()

    # --- internals ---

    def _reset(self) -> None:
        self.state = self.IDLE
        self.trigger_code: int | None = None
        self.trigger_char = ""
        self.hold_start = 0.0
        self.armed_at = 0.0
        self.index = 0
        self.pre_open_repeats = 0
        self.panel_seen_open = False

    def _shift(self) -> bool:
        return bool(self.shift_keys)

    def _variants_for(self, char: str) -> list[str]:
        lower = char.lower()
        variants = self.settings.variants.get(lower)
        if not variants:
            variants = [lower]
        if char != lower:
            return [value.upper() for value in variants]
        return list(variants)

    def _on_trigger_down(self, code: int, now: float) -> None:
        if self.state != self.IDLE:
            return
        base = self.trigger_codes[code]
        char = base.upper() if self._shift() else base
        self.state = self.HOLDING
        self.trigger_code = code
        self.trigger_char = char
        self.hold_start = now
        self.armed_at = 0.0
        self.index = 0
        self.pre_open_repeats = 0
        self.panel_seen_open = False
        self.sink.log(f"TRIGGER {char!r} down")

    def _on_activator(self, now: float) -> None:
        if self.state == self.ARMED:
            elapsed = now - self.armed_at
            if elapsed <= self.settings.window_ms / 1000.0:
                self._open()
            else:
                self.state = self.LATCH
                self.sink.log("space outside window -> ignored (latched)")
        elif self.state == self.OPEN:
            variants = self._variants_for(self.trigger_char)
            if len(variants) > 1:
                self.index = (self.index + 1) % len(variants)
                self.sink.cycle_panel(self.index + 1)
                self.sink.log(
                    f"CYCLE -> {self.index + 1}/{len(variants)} ({variants[self.index]!r})"
                )
        elif self.state == self.HOLDING:
            self.state = self.LATCH
            self.sink.log("space before hold threshold -> gesture cancelled")
        elif self.state == self.LATCH:
            self.sink.log("space ignored (gesture latched)")

    def _open(self) -> None:
        variants = self._variants_for(self.trigger_char)
        self.state = self.OPEN
        self.index = 0
        self.panel_seen_open = False
        self.sink.write_panel_state("opening")
        self.sink.open_panel(self.trigger_char, variants, 1)
        self.sink.log(
            f"OPEN trigger={self.trigger_char!r} variants={len(variants)} "
            f"repeats={self.pre_open_repeats}"
        )

    def _on_trigger_up(self) -> None:
        if self.state == self.OPEN:
            self._confirm()
            return
        if self.state in (self.HOLDING, self.ARMED, self.LATCH):
            self.sink.log(f"trigger released in {self.state} -> no action")
        self._reset()

    def _confirm(self) -> None:
        variants = self._variants_for(self.trigger_char)
        chosen = variants[self.index] if variants else self.trigger_char

        external_cancel = self.panel_seen_open and self.sink.read_panel_state() != "open"
        if external_cancel:
            self.sink.log("panel closed externally (Escape/outside click) -> no injection")
            self.sink.close_panel()
            self._reset()
            return

        backspaces = 2 if self.settings.backspace else 0

        self.sink.log(
            f"CONFIRM trigger={self.trigger_char!r} chosen={chosen!r} "
            f"repeats={self.pre_open_repeats} backspaces={backspaces}"
        )
        self.sink.close_panel()
        self._reset()
        self.sink.inject(chosen, backspaces)

    def _on_escape(self) -> None:
        if self.state == self.OPEN:
            self.sink.log("ESC -> cancel")
            self.sink.close_panel()
            self.state = self.LATCH
            self.panel_seen_open = False
        elif self.state in (self.HOLDING, self.ARMED):
            self.sink.log("ESC -> gesture cancelled")
            self.state = self.LATCH

    def _sync_panel_state(self) -> None:
        panel_state = self.sink.read_panel_state()
        if panel_state == "open":
            self.panel_seen_open = True
            return
        if self.panel_seen_open and panel_state == "closed":
            self.sink.log("panel was dismissed externally -> gesture cancelled")
            self._reset()


# --- Daemon -----------------------------------------------------------------


def run_daemon() -> int:
    settings = load_settings()
    sink = NoctaliaSink(focus_delay_ms=settings.focus_delay_ms)
    engine = Engine(settings, sink)

    log(
        f"starting daemon (triggers={','.join(settings.triggers)}, "
        f"activator={settings.activator_key!r}, "
        f"hold={settings.hold_ms}ms, window={settings.window_ms}ms, "
        f"focus_delay={settings.focus_delay_ms}ms)"
    )

    devices = open_keyboard_devices()
    if not devices:
        log("no keyboard /dev/input/event* devices opened. Are you in the 'input' group?")
        return 1

    fds = [fd for fd, _name in devices]
    stopping = False

    def handle_signal(_signum, _frame):
        nonlocal stopping
        stopping = True

    signal.signal(signal.SIGINT, handle_signal)
    signal.signal(signal.SIGTERM, handle_signal)

    def watched_mtimes() -> tuple:
        result = []
        for path in (noctalia_settings_path(), helper_config_path(), triggers_conf_path()):
            try:
                result.append(path.stat().st_mtime_ns)
            except OSError:
                result.append(None)
        return tuple(result)

    last_mtimes = watched_mtimes()
    last_settings_check = 0.0

    try:
        while not stopping:
            try:
                ready, _, _ = select.select(fds, [], [], 0.05)
            except OSError as exc:
                log(f"select error: {exc}")
                time.sleep(0.1)
                continue

            now = time.monotonic()
            if now - last_settings_check >= 2.0:
                last_settings_check = now
                mtimes = watched_mtimes()
                if mtimes != last_mtimes:
                    last_mtimes = mtimes
                    try:
                        new_settings = load_settings()
                        sink.focus_delay_ms = new_settings.focus_delay_ms
                        engine.update_settings(new_settings)
                        log(
                            f"settings reloaded (hold={new_settings.hold_ms}ms, "
                            f"window={new_settings.window_ms}ms, "
                            f"activator={new_settings.activator_key!r}, "
                            f"triggers={','.join(new_settings.triggers)})"
                        )
                    except Exception:
                        log("settings reload failed; keeping previous settings")
                        traceback.print_exc()

            try:
                engine.tick(now)
                for fd in ready:
                    for etype, code, value in read_events(fd):
                        if etype == EV_KEY:
                            engine.on_key(code, value, now)
            except Exception:
                log("event processing crashed; resetting safely")
                traceback.print_exc()
                try:
                    sink.close_panel()
                except Exception:
                    traceback.print_exc()
                engine.reset()
    finally:
        log("shutting down; closing selector panel")
        try:
            sink.close_panel()
        except Exception:
            traceback.print_exc()
        for fd in fds:
            try:
                os.close(fd)
            except OSError:
                pass
    return 0


def lock_file_path() -> Path:
    return noctalia_state_home() / "plugins/data" / PLUGIN_ID / "helper.lock"


def acquire_single_instance_lock(path: Path | None = None) -> bool:
    """Take an exclusive, non-blocking flock on the helper lock file.

    Returns True when this process owns the lock (or when the lock file cannot
    be opened, in which case starting is still better than not running). The
    file descriptor stays open for the process lifetime, so the lock is released
    on any exit, including SIGKILL.
    """
    global _LOCK_FD
    target = path or lock_file_path()
    try:
        target.parent.mkdir(parents=True, exist_ok=True)
        fd = os.open(str(target), os.O_RDWR | os.O_CREAT, 0o644)
    except OSError as exc:
        log(f"lock open error ({target}): {exc}; starting without a lock")
        return True
    try:
        fcntl.flock(fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
    except OSError:
        os.close(fd)
        return False
    _LOCK_FD = fd
    return True


def release_single_instance_lock() -> None:
    global _LOCK_FD
    if _LOCK_FD is None:
        return
    try:
        fcntl.flock(_LOCK_FD, fcntl.LOCK_UN)
        os.close(_LOCK_FD)
    except OSError:
        pass
    _LOCK_FD = None


def main() -> int:
    if not acquire_single_instance_lock():
        log("another helper instance is already running; exiting")
        return 0
    try:
        return run_daemon()
    except KeyboardInterrupt:
        return 0
    except Exception:
        traceback.print_exc()
        return 1
    finally:
        release_single_instance_lock()


if __name__ == "__main__":
    sys.exit(main())
