#!/usr/bin/env python3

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
CONFIG_PANEL_ID = f"{PLUGIN_ID}:config"

EV_KEY = 0x01
KEY_DOWN = 1
KEY_UP = 0
KEY_REPEAT = 2

KEY_ESC = 1
KEY_BACKSPACE = 14
KEY_LEFTSHIFT = 42
KEY_RIGHTSHIFT = 54
KEY_CAPSLOCK = 58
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

EVENT_FMT = "llHHi"
EVENT_SIZE = struct.calcsize(EVENT_FMT)

DEFAULT_TRIGGERS = ("a", "e", "i", "o", "u", "n", "A", "E", "I", "O", "U", "N")

DEFAULT_VARIANTS: dict[str, list[str]] = {
    "a": ["á", "à", "â", "ä", "ã", "å", "ā", "ă", "ą", "æ"],
    "e": ["é", "è", "ê", "ë", "ē", "ĕ", "ė", "ę", "ě"],
    "i": ["í", "ì", "î", "ï", "ī", "ĭ", "į", "ı"],
    "o": ["ó", "ò", "ô", "ö", "õ", "ø", "ō", "ŏ", "ő"],
    "u": ["ú", "ù", "û", "ü", "ū", "ŭ", "ů", "ű", "ų"],
    "n": ["ñ", "ń", "ň", "ņ", "ŋ"],
    "c": ["ç", "ć", "č", "ĉ", "ċ"],
    "s": ["ś", "š", "ş", "ŝ", "ș", "ß"],
    "y": ["ý", "ÿ", "ŷ", "ȳ"],
    "z": ["ž", "ź", "ż"],
    "-": ["–", "—", "−", "•"],
    "=": ["≠", "≈", "≤", "≥", "±"],
    "[": ["«", "‹", "“", "‘"],
    "]": ["»", "›", "”", "’"],
    ";": ["·", "…", "°"],
    "'": ["’", "‘", "”", "“", "´", "`"],
    "`": ["`", "´", "˜", "ˆ"],
    "\\": ["|", "¦", "÷"],
    ",": ["‚", "„", "≤"],
    ".": ["…", "·", "•"],
    "/": ["÷", "¿", "¡"],
}

def log(msg: str) -> None:
    line = f"[quick-accentuation] {msg}"
    print(line, flush=True)
    _append_log_file(line)

LOG_MAX_BYTES = 256 * 1024
_log_file_failed = False
_LOCK_FD: int | None = None

def _append_log_file(line: str) -> None:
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

def triggers_conf_path() -> Path:
    return noctalia_state_home() / "plugins/data" / PLUGIN_ID / "triggers.conf"

def helper_config_path() -> Path:
    env = os.environ.get("QUICK_ACCENTUATION_CONFIG")
    if env:
        return Path(env).expanduser()
    return Path.home() / ".config/quick-accentuation/config.json"

@dataclass
class Settings:
    hold_ms: int = 200
    window_ms: int = 650
    activator_key: str = "space"
    triggers: tuple[str, ...] = DEFAULT_TRIGGERS
    variants: dict[str, list[str]] = field(default_factory=dict)
    backspace: bool = True

def _clamp(value: int, low: int, high: int) -> int:
    return max(low, min(high, int(value)))

def parse_triggers(value) -> tuple[str, ...] | None:
    if isinstance(value, str):
        parts = [part.strip() for part in value.split(",")]
    elif isinstance(value, (list, tuple)):
        parts = [str(part).strip() for part in value]
    else:
        return None
    parsed = tuple(part for part in parts if len(part) == 1 and part.isalpha())
    return parsed or None


def default_variants() -> dict[str, list[str]]:
    return {key: list(values) for key, values in DEFAULT_VARIANTS.items()}

def parse_variant_list(value) -> list[str] | None:
    if isinstance(value, str):
        parts = [p.strip() for p in value.replace("\n", ",").split(",")]
    elif isinstance(value, (list, tuple)):
        parts = [str(p).strip() for p in value]
    else:
        return None
    cleaned = [p for p in parts if p]
    return cleaned or None

def _decode_conf_escapes(s: str) -> str:
    import re
    def repl(m):
        try:
            return chr(int(m.group(1), 16))
        except Exception:
            return m.group(0)
    return re.sub(r"\\u([0-9a-fA-F]{4})", repl, s)

def load_triggers_conf(path: Path | None = None) -> tuple[tuple[str, ...], dict[str, list[str]]] | None:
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
        parsed = parse_variant_list(_decode_conf_escapes(rest))
        if not parsed:
            parsed = [char]
        if char not in variants:
            order.append(char)
        variants[char] = parsed

    if not order:
        return None
    expanded_order: list[str] = []
    expanded_variants: dict[str, list[str]] = {}
    for char in order:
        if char not in expanded_variants:
            expanded_order.append(char)
            expanded_variants[char] = variants[char]
        if char.isalpha() and char.lower() == char:
            upper = char.upper()
            if upper not in expanded_variants:
                expanded_order.append(upper)
                expanded_variants[upper] = [v.upper() for v in variants[char]]
    return tuple(expanded_order), expanded_variants

def load_settings(
    settings_path: Path | None = None,
    config_path: Path | None = None,
    triggers_path: Path | None = None,
) -> Settings:
    settings = Settings()
    settings.variants = default_variants()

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
                if "backspace_before_inject" in values:
                    settings.backspace = bool(values["backspace_before_inject"])
                triggers = parse_triggers(values.get("triggers"))
                if triggers:
                    settings.triggers = triggers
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
                if "backspace_before_inject" in data:
                    settings.backspace = bool(data["backspace_before_inject"])
                triggers = parse_triggers(data.get("triggers"))
                if triggers:
                    settings.triggers = triggers
                variants_override = data.get("variants")
                if isinstance(variants_override, dict):
                    for k, v in variants_override.items():
                        parsed = parse_variant_list(v)
                        if parsed:
                            settings.variants[str(k).lower()] = parsed
        except Exception as exc:
            log(f"helper config load error ({override}): {exc}")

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

    settings.hold_ms = _clamp(settings.hold_ms, 50, 5000)
    settings.window_ms = _clamp(settings.window_ms, 50, 10000)
    return settings

def _device_name(event_path: str) -> str:
    name_path = event_path.replace("/dev/input/", "/sys/class/input/") + "/device/name"
    try:
        return Path(name_path).read_text(encoding="utf-8").strip()
    except Exception:
        return ""

def _capability_bit(caps_hex: str, bit: int) -> bool:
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

def read_events(fd: int) -> list[tuple[int, int, int]] | None:
    try:
        data = os.read(fd, EVENT_SIZE * 64)
    except BlockingIOError:
        return []
    except OSError as exc:
        log(f"input device read error: {exc}")
        return None

    events = []
    for offset in range(0, len(data) - EVENT_SIZE + 1, EVENT_SIZE):
        _sec, _usec, etype, code, value = struct.unpack_from(EVENT_FMT, data, offset)
        events.append((etype, code, value))
    return events

class Sink(Protocol):
    def open_panel(self, trigger: str, variants: list[str], index: int) -> None: ...
    def cycle_panel(self, index: int) -> None: ...
    def close_panel(self) -> None: ...
    def inject(self, text: str, backspaces: int) -> None: ...
    def erase_char(self) -> None: ...
    def log(self, msg: str) -> None: ...

class NoctaliaSink:
    def __init__(self):
        self.noctalia = shutil.which("noctalia")
        self.wtype = shutil.which("wtype")
        if not self.noctalia:
            log("warning: 'noctalia' not found in PATH; panel IPC will be skipped")
        if not self.wtype:
            log("warning: 'wtype' not found in PATH; accents cannot be typed")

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
                self.log(f"command failed rc={result.returncode}: {Path(args[0]).name}")
            return result
        except FileNotFoundError:
            self.log(f"command not found: {Path(args[0]).name}")
        except subprocess.TimeoutExpired:
            self.log(f"command timed out: {Path(args[0]).name}")
        except Exception as exc:
            self.log(f"command error ({Path(args[0]).name}): {exc}")
        return None

    def _msg(self, *args: str) -> None:
        if not self.noctalia:
            return
        self._run([self.noctalia, "msg", *args])

    def open_panel(self, trigger: str, variants: list[str], index: int) -> None:
        context = f"{trigger}|{index}|{','.join(variants)}"
        self._msg("panel-open", PANEL_ID, context)

    def cycle_panel(self, index: int) -> None:
        self._msg("plugin", PANEL_ID, "all", "cycle", str(index))

    def close_panel(self) -> None:
        self._msg("panel-close", PANEL_ID)

    def open_config_panel(self) -> None:
        self._msg("panel-open", CONFIG_PANEL_ID)

    def erase_char(self) -> None:
        if not self.wtype:
            return
        self._run([self.wtype, "-k", "BackSpace"])

    def inject(self, text: str, backspaces: int) -> None:
        if not self.wtype:
            self.log("ERROR: wtype not found; nothing was typed")
            return

        args = [self.wtype]
        for _ in range(max(0, int(backspaces))):
            args.extend(["-k", "BackSpace"])
        args.extend(["--", text])
        result = self._run(args)
        if result is None or result.returncode != 0:
            self.log("ERROR: wtype failed; accent not typed (no retry)")

class Engine:
    IDLE = "idle"
    HOLDING = "holding"
    ARMED = "armed"
    OPEN = "open"
    LATCH = "latch"

    def __init__(self, settings: Settings, sink: Sink):
        self.settings = settings
        self.sink = sink
        self.trigger_chars = set(settings.triggers)
        self.activator_code = self._resolve_activator(settings.activator_key)
        self.shift_keys: set[int] = set()
        self.caps = False
        self._reset()

    @staticmethod
    def _resolve_activator(key: str) -> int:
        k = str(key).strip().lower()
        code = CHAR_TO_CODE.get(k)
        if code is not None:
            return code
        aliases = {" ": KEY_SPACE, "spacebar": KEY_SPACE}
        return aliases.get(k, KEY_SPACE)

    def reset(self) -> None:
        self._reset()

    def update_settings(self, settings: Settings) -> None:
        self.settings = settings
        self.trigger_chars = set(settings.triggers)
        self.activator_code = self._resolve_activator(settings.activator_key)

    def tick(self, now: float) -> None:
        if self.state == self.HOLDING:
            if now - self.hold_start >= self.settings.hold_ms / 1000.0:
                self.state = self.ARMED
                self.armed_at = now
                self.sink.log(
                    f"HOLD OK -> ARMED (window={self.settings.window_ms}ms)"
                )
        elif self.state == self.ARMED:
            if now - self.armed_at > self.settings.window_ms / 1000.0:
                self.state = self.LATCH
                self.sink.log("WINDOW EXPIRED -> gesture latched until trigger release")

    def _char_for_code(self, code: int) -> str | None:
        base = KEY_CODES.get(code)
        if base is None or len(base) != 1:
            return None
        if base.isalpha():
            upper = bool(self.shift_keys) != self.caps
            return base.upper() if upper else base
        return base

    def on_key(self, code: int, value: int, now: float) -> None:
        if code in (KEY_LEFTSHIFT, KEY_RIGHTSHIFT):
            if value == KEY_DOWN:
                self.shift_keys.add(code)
            elif value == KEY_UP:
                self.shift_keys.discard(code)
            return
        if code == KEY_CAPSLOCK:
            if value == KEY_DOWN:
                self.caps = not self.caps
            return

        if self.state != self.IDLE and code == self.trigger_code:
            if value == KEY_REPEAT:
                return
            if value == KEY_UP:
                self._on_trigger_up()
                return
            return

        if self.state == self.OPEN and code == self.activator_code and value == KEY_REPEAT:
            return

        if value != KEY_DOWN:
            return

        if code == KEY_BACKSPACE and self.state == self.OPEN:
            self.sink.close_panel()
            self.sink.open_config_panel()
            self._reset()
            return

        char = self._char_for_code(code)
        if char is not None and char in self.trigger_chars:
            self._on_trigger_down(code, char, now)
        elif code == self.activator_code:
            self._on_activator(now)
        elif code == KEY_ESC:
            self._on_escape()

    def _reset(self) -> None:
        self.state = self.IDLE
        self.trigger_code: int | None = None
        self.trigger_char = ""
        self.hold_start = 0.0
        self.armed_at = 0.0
        self.index = 0
        self.activator_presses = 0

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

    def _on_trigger_down(self, code: int, char: str, now: float) -> None:
        if self.state != self.IDLE:
            return
        self.state = self.HOLDING
        self.trigger_code = code
        self.trigger_char = char
        self.hold_start = now
        self.armed_at = 0.0
        self.index = 0
        self.sink.log("trigger down")

    def _on_activator(self, now: float) -> None:
        if self.state == self.ARMED:
            elapsed = now - self.armed_at
            if elapsed <= self.settings.window_ms / 1000.0:
                self._open()
            else:
                self.state = self.LATCH
                self.sink.log("space outside window -> ignored (latched)")
        elif self.state == self.OPEN:
            self.activator_presses += 1
            variants = self._variants_for(self.trigger_char)
            if len(variants) > 1:
                self.index = (self.index + 1) % len(variants)
                self.sink.cycle_panel(self.index + 1)
                self.sink.log(f"CYCLE -> {self.index + 1}/{len(variants)}")
        elif self.state == self.HOLDING:
            self.state = self.LATCH
            self.sink.log("space before hold threshold -> gesture cancelled")
        elif self.state == self.LATCH:
            self.sink.log("space ignored (gesture latched)")

    def _open(self) -> None:
        variants = self._variants_for(self.trigger_char)
        self.state = self.OPEN
        self.index = 0
        self.activator_presses = 1
        self.sink.open_panel(self.trigger_char, variants, 1)
        self.sink.log(f"OPEN variants={len(variants)}")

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
        backspaces = self.activator_presses + (1 if self.settings.backspace else 0)

        self.sink.log(f"CONFIRM backspaces={backspaces}")
        self._reset()
        try:
            self.sink.inject(chosen, backspaces)
        finally:
            self.sink.close_panel()

    def _on_escape(self) -> None:
        if self.state == self.OPEN:
            self.sink.log("ESC -> cancel")
            self.sink.close_panel()
            self.state = self.LATCH
        elif self.state in (self.HOLDING, self.ARMED):
            self.sink.log("ESC -> gesture cancelled")
            self.state = self.LATCH

def run_daemon() -> int:
    settings = load_settings()
    sink = NoctaliaSink()
    engine = Engine(settings, sink)

    log(
        f"starting daemon (triggers={len(settings.triggers)}, "
        f"activator={settings.activator_key!r}, "
        f"hold={settings.hold_ms}ms, window={settings.window_ms}ms)"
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
                        engine.update_settings(new_settings)
                        log(
                            f"settings reloaded (hold={new_settings.hold_ms}ms, "
                            f"window={new_settings.window_ms}ms, "
                            f"activator={new_settings.activator_key!r}, "
                            f"triggers={len(new_settings.triggers)})"
                        )
                    except Exception:
                        log("settings reload failed; keeping previous settings")
                        traceback.print_exc()

            try:
                engine.tick(now)
                for fd in list(ready):
                    events = read_events(fd)
                    if events is None:
                        fds.remove(fd)
                        try:
                            os.close(fd)
                        except OSError:
                            pass
                        continue
                    for etype, code, value in events:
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

            if not fds:
                log("all keyboard devices are gone; waiting for keyboard")
                time.sleep(2)
                devices = open_keyboard_devices()
                if devices:
                    settings = load_settings()
                    triggers = load_triggers()
                    engine = GestureEngine(settings, sink, debug=debug, triggers=triggers)
                    last_mtimes = watched_mtimes()
                    last_settings_check = time.monotonic()
                    for fd, name in devices:
                        fds.append(fd)
                        name_by_fd[fd] = name
                        log(f"listening: {name}")
                continue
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

def acquire_single_instance_lock(path: Path | None = None, timeout_s: float = 0.0) -> bool:
    global _LOCK_FD
    target = path or lock_file_path()
    try:
        target.parent.mkdir(parents=True, exist_ok=True)
        fd = os.open(str(target), os.O_RDWR | os.O_CREAT, 0o644)
    except OSError as exc:
        log(f"lock open error ({target}): {exc}; starting without a lock")
        return True

    deadline = time.monotonic() + max(0.0, timeout_s)
    while True:
        try:
            fcntl.flock(fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
            break
        except OSError:
            if time.monotonic() >= deadline:
                os.close(fd)
                return False
            time.sleep(0.05)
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
    if not acquire_single_instance_lock(timeout_s=3.0):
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
