#!/usr/bin/env python3
"""Bounded, one-shot rivalcfg bridge. Stdout is exactly one JSON document."""

import argparse
import contextlib
import importlib
import json
import math
import os
from pathlib import Path
import re
import shlex
import shutil
import struct
import sys
import time


class DeviceError(Exception):
    def __init__(self, key, detail=""):
        self.key = key
        self.detail = detail
        super().__init__(detail or key)


def rivalcfg_python(command):
    """Honor pipx/venv/custom rivalcfg installs instead of importing system rivalcfg."""
    executable = shutil.which(os.path.expanduser(command))
    if not executable:
        raise DeviceError("errors.missing_rivalcfg")
    try:
        with open(executable, "rb") as stream:
            first = stream.readline(4096).decode("utf-8").strip()
    except (OSError, UnicodeError):
        return None
    if not first.startswith("#!"):
        return None
    parts = shlex.split(first[2:])
    if not parts:
        return None
    if Path(parts[0]).name == "env":
        parts = parts[1:]
        if parts and parts[0] == "-S":
            parts = parts[1:]
        if not parts or parts[0].startswith("-"):
            return None
        interpreter = shutil.which(parts[0])
    else:
        interpreter = parts[0]
    if interpreter and re.fullmatch(r"python(?:\d+(?:\.\d+)*)?", Path(interpreter).name):
        # Do not resolve interpreter symlinks: their directory identifies the venv.
        return interpreter
    return None


def load_rivalcfg(command):
    interpreter = rivalcfg_python(command)
    if interpreter and os.path.abspath(interpreter) != os.path.abspath(sys.executable):
        if os.environ.get("NOCTALIA_RIVALCFG_BOOTSTRAPPED") != "1":
            environment = dict(os.environ, NOCTALIA_RIVALCFG_BOOTSTRAPPED="1")
            os.execve(interpreter, [interpreter, "-B", str(Path(__file__).resolve()), *sys.argv[1:]], environment)
    try:
        rivalcfg = importlib.import_module("rivalcfg")
    except ImportError as exc:
        raise DeviceError("errors.missing_module", str(exc)) from exc
    # PyPI's hidapi wheels include both backends. Prefer sharing the kernel HID
    # interface instead of libusb detaching/reattaching it on every poll.
    if sys.platform.startswith("linux"):
        try:
            rivalcfg.usbhid.hid = importlib.import_module("hidraw")
        except ImportError:
            pass  # Distribution hidapi builds may already use hidraw as "hid".
    return rivalcfg


def device_id(device):
    return f"{device['vendor_id']:04x}:{device['product_id']:04x}"


def dpi_settings(profile):
    """Expose only implemented rivalcfg sensitivity handlers, never guessed HID commands."""
    supported = {"range", "choice", "range_choice", "multidpi_range",
                 "multidpi_range_choice", "multidpi_range_choice_xy"}
    result = []
    for name, setting in profile.get("settings", {}).items():
        kind = setting.get("value_type")
        if not re.fullmatch(r"sensitivity\d*", name) or kind not in supported:
            continue
        choices = sorted(int(value) for value in setting.get("choices", {}) if str(value).isdigit()) if kind == "choice" else []
        bounds = setting.get("input_range")
        if kind == "choice":
            if not choices:
                continue
            minimum, maximum, step = choices[0], choices[-1], 1
        elif not bounds or len(bounds) != 3 or bounds[0] <= 0 or bounds[1] < bounds[0] or bounds[2] <= 0:
            continue
        else:
            minimum, maximum, step = bounds
        multi = kind.startswith("multidpi_")
        result.append({"id": name, "label": setting.get("label", name),
                       "min": minimum, "max": maximum, "step": step, "choices": choices,
                       "multi": multi, "xy": kind.endswith("_xy"),
                       "max_presets": setting.get("max_preset_count", 1) if multi else 1,
                       "default": str(setting.get("default", minimum)).replace(" ", "")})
    return result


def capabilities(profile):
    settings = profile.get("settings", {})
    zones = [
        {"id": name, "label": setting.get("label", name)}
        for name, setting in settings.items()
        if setting.get("value_type") in ("rgbcolor", "rgbgradient", "rgbgradientv2")
    ]
    effects = [{"id": "static", "label": "Static"}] if zones else []
    effect = settings.get("light_effect", {})
    if zones and effect.get("value_type") == "choice":
        for choice in effect.get("choices", {}):
            if isinstance(choice, str) and choice not in ("steady", "static", "off"):
                effects.append({"id": choice, "label": choice.replace("-", " ").replace("_", " ").capitalize()})
    if zones and "rainbow_effect" in settings:
        effects.append({"id": "rainbow", "label": "Rainbow"})
    return {"zones": zones, "effects": effects, "can_save": bool(profile.get("save_command")), "native_rainbow": "rainbow_effect" in settings,
            "reactive": settings.get("reactive_color", {}).get("value_type") == "reactive_rgbcolor", "dpi": dpi_settings(profile)}


def choose_device(devices, selected):
    if selected != "auto":
        return next((device for device in devices if device_id(device) == selected), None)
    # Prefer the USB connection when a charging mouse also leaves its receiver attached.
    return next((device for device in devices if "wired mode" in device["name"].lower()), devices[0] if devices else None)


def selected_device(rivalcfg, selected):
    """Resolve write requests to the exact USB ID selected in the popup."""
    if not re.fullmatch(r"[0-9a-fA-F]{4}:[0-9a-fA-F]{4}", selected):
        raise DeviceError("errors.device_changed")
    device = choose_device(rivalcfg.devices.list_plugged_devices(), selected.lower())
    if device is None:
        raise DeviceError("errors.device_changed")
    return device


def normalized_battery(raw, supported):
    level = raw.get("level")
    if isinstance(level, bool) or not isinstance(level, (int, float)) or not math.isfinite(level) or not 0 <= level <= 100:
        level = None
    charging = raw.get("is_charging")
    if not isinstance(charging, bool):
        charging = None
    return {"supported": supported, "level": int(level) if level is not None else None, "charging": charging}


def read_gen2_report(target, command, payload=b"", *, response_command=None, timeout_ms=100, min_payload=2):
    if not hasattr(target, "write") or not hasattr(target, "read"):
        return b""
    report = (bytes((0, command)) + payload).ljust(65, b"\0")
    if target.write(report) != len(report):
        return b""
    for _ in range(3):
        reply = bytes(target.read(65, timeout_ms=timeout_ms))
        if not reply:
            break
        # Some HID backends include the zero report ID in the returned buffer.
        offset = 1 if reply[0] == 0 else 0
        if len(reply) > offset + min_payload and reply[offset] in (command, response_command):
            return reply[offset + 1:]
    return b""


GEN2_DPI = {
    "id": "sensitivity", "label": "Sensitivity presets", "min": 50, "max": 26000,
    "step": 50, "choices": [], "multi": True, "xy": True, "max_presets": 5,
}
GEN2_DPI_STAGE = struct.Struct("<HHB")


GEN2_IDS = {"1038:1890", "1038:1892"}


def gen2_hid_target(mouse, device):
    if device_id(device) in GEN2_IDS:
        return getattr(mouse, "_hid_device", None)
    return None


def read_gen2_color_variant(target, wireless):
    # The receiver can report its own finish while the mouse is asleep.
    try:
        reply = read_gen2_report(target, 0xBE)
    except OSError:
        return None
    if len(reply) < 2:
        return None
    mouse, receiver = reply[:2]
    color = receiver if wireless and mouse == 0xFF else mouse
    return {0: "shadow", 1: "ghost", 2: "magenta", 3: "fortnite"}.get(color)


def read_gen2_dpi(target):
    reply = read_gen2_report(target, 0xAD)
    size = 2 + GEN2_DPI_STAGE.size * GEN2_DPI["max_presets"]
    if len(reply) < size or not 0 <= reply[1] < reply[0] <= GEN2_DPI["max_presets"]:
        raise DeviceError("errors.dpi_read")
    return reply[:size]


def gen2_dpi_state(report):
    stages = list(GEN2_DPI_STAGE.iter_unpack(report[2:]))
    values = ",".join(str(x) if x == y else f"{x}:{y}" for x, y, _ in stages[:report[0]])
    return {"values": values, "preset": report[1]}


def write_gen2_setting(target, command, payload, readback, expected, error):
    """Write once, then wait for the selected setting to become visible."""
    ack = read_gen2_report(target, command, payload, timeout_ms=300, min_payload=1)
    if ack and ack[0] != 0:
        raise DeviceError(error)
    for delay in (0.1, 0.2, 0.3):
        time.sleep(delay)
        try:
            if readback() == expected:
                return
        except (DeviceError, OSError):
            continue
    raise DeviceError(error)


def apply_gen2_dpi(target, product, values, preset, save, result, expected):
    baseline = read_gen2_dpi(target)
    if expected is not None and gen2_dpi_state(baseline) != expected:
        raise DeviceError("errors.dpi_changed")
    requested = values.split(",")
    # Copy the original slots so editing DPI preserves lift-off distance and unused slots.
    payload = bytearray(baseline)
    payload[:2] = bytes([len(requested), preset])
    for index, stage in enumerate(requested):
        x, _, y = stage.partition(":")
        offset = 2 + index * GEN2_DPI_STAGE.size
        lift_off = baseline[offset + GEN2_DPI_STAGE.size - 1]
        GEN2_DPI_STAGE.pack_into(payload, offset, int(x), int(y or x), lift_off)

    tunnel = 0x40 if product == 0x1890 else 0
    if payload != baseline:
        active_size = 2 + len(requested) * GEN2_DPI_STAGE.size
        write_gen2_setting(target, 0x2D | tunnel, payload, lambda: read_gen2_dpi(target)[:active_size],
                           payload[:active_size], "errors.dpi_verify")
    if save:
        save_gen2(target, tunnel, result)


def save_gen2(target, tunnel, result):
    time.sleep(0.08)
    try:
        ack = read_gen2_report(target, 0x11, b"\0", response_command=0x11 | tunnel, timeout_ms=300, min_payload=1)
    except OSError:
        ack = []
    if not ack or ack[0] != 0:
        result["warning_key"] = "warnings.save_unconfirmed"


def read_battery(mouse, device):
    target = gen2_hid_target(mouse, device)
    if target is None:
        try:
            return mouse.battery
        except OSError:
            return {}
    unknown = {"level": None, "is_charging": None}
    # The Gen 2 firmware also accepts a non-tunneled battery query with a
    # full-length output report on both USB and the wireless receiver.
    try:
        reply = read_gen2_report(target, 0x92)
    except OSError:
        return unknown
    if reply and reply[0] in (0, 1, 2):
        charging, level = reply[:2]
        if level <= 100:
            return {"level": level, "is_charging": charging == 1}
        if charging == 1 and level == 0xFF:
            return {"level": None, "is_charging": True}
        return unknown

    # Older receivers can respond to Rivalcfg's tunneled request. Inspect the
    # raw reply so standby and charge-complete are not shown as active charging.
    # https://github.com/flozz/rivalcfg/issues/276
    class Capture:
        data = []

        def __getattr__(self, name):
            return getattr(target, name)

        def read(self, length, *args, **kwargs):
            self.data = target.read(max(4, length), *args, **kwargs)
            return self.data

    command = mouse.mouse_profile.get("battery_level", {}).get("command")
    if not command:
        return unknown
    capture = Capture()
    mouse._hid_device = capture
    try:
        mouse.battery
    except OSError:
        return unknown
    finally:
        mouse._hid_device = target
    data = capture.data
    expected = command[0]
    if len(data) < 4 or data[0] != expected or data[1] not in (0, 1, 2) or (data[2] > 100 and data[2] != 0xFF):
        return unknown
    return {"level": None if data[2] == 0xFF else data[2], "is_charging": data[1] == 1}


GEN2_POLLING_RATES = (4000, 2000, 1000, 500, 250, 125)


def polling_choices(profile, device):
    if device_id(device) in GEN2_IDS:
        return GEN2_POLLING_RATES[0 if device["product_id"] == 0x1890 else 2:]
    setting = profile.get("settings", {}).get("polling_rate", {})
    if setting.get("value_type") != "choice":
        return []
    # rivalcfg accepts numeric choice keys and their canonical string form.
    return sorted({int(key) for key in setting.get("choices", {}) if re.fullmatch(r"[1-9][0-9]*", str(key))},
                  reverse=True)


def read_gen2_polling(target):
    return tuple(read_gen2_report(target, 0xAB)[:2])


def read_polling_rate(mouse, device):
    target = gen2_hid_target(mouse, device)
    if target is None:
        return None
    try:
        codes = read_gen2_polling(target)
    except OSError:
        return None
    wireless = device["product_id"] == 0x1890
    if len(codes) == 2:
        code = codes[0 if wireless else 1]
        if (0 if wireless else 2) <= code < len(GEN2_POLLING_RATES):
            return GEN2_POLLING_RATES[code]
    return None


def apply_gen2_polling(target, product, rate, save, result):
    baseline = read_gen2_polling(target)
    if len(baseline) != 2 or baseline[0] not in range(6) or baseline[1] not in range(2, 6):
        raise DeviceError("errors.polling_read")
    wireless = product == 0x1890
    tunnel = 0x40 if wireless else 0
    payload = list(baseline)
    payload[0 if wireless else 1] = GEN2_POLLING_RATES.index(rate)
    if tuple(payload) != baseline:
        write_gen2_setting(target, 0x2B | tunnel, bytes(payload), lambda: read_gen2_polling(target),
                           tuple(payload), "errors.polling_verify")
    if save:
        save_gen2(target, tunnel, result)


def apply_polling(rivalcfg, selected, rate, save=False):
    device = selected_device(rivalcfg, selected)
    product = device["product_id"]
    with rivalcfg.mouse.get_mouse(vendor_id=device["vendor_id"], product_id=product) as mouse:
        choices = polling_choices(mouse.mouse_profile, device)
        if not choices:
            raise DeviceError("errors.unsupported_polling")
        if type(rate) is not int or rate not in choices:
            raise DeviceError("errors.invalid_polling")
        result = {"device": device_id(device), "rate": rate}
        if result["device"] in GEN2_IDS:
            apply_gen2_polling(gen2_hid_target(mouse, device), product, rate, save, result)
        else:
            if save and not mouse.mouse_profile.get("save_command"):
                raise DeviceError("errors.unsupported_save")
            send_setting(mouse, "polling_rate", rate)
            if save:
                save_changes(mouse, result)
        return result


def describe_device(device):
    name = device["name"]
    lower = name.lower()
    connection = "wireless" if "2.4" in lower else "wired" if "wired mode" in lower or "wireless" not in lower else "unknown"
    return {"id": device_id(device), "name": name, "connection": connection}


def snapshot(rivalcfg, selected):
    devices = sorted(list(rivalcfg.devices.list_plugged_devices()), key=device_id)
    # Device IDs are the selection granularity supported by rivalcfg.get_mouse().
    devices = list({device_id(device): device for device in devices}.values())
    result = {"phase": "disconnected", "devices": [describe_device(device) for device in devices], "device": None}
    device = choose_device(devices, selected)
    if device is None:
        return result
    result["device"] = describe_device(device)
    with rivalcfg.mouse.get_mouse(vendor_id=device["vendor_id"], product_id=device["product_id"]) as mouse:
        result.update(capabilities(mouse.mouse_profile))
        supported = "battery_level" in mouse.mouse_profile
        battery = normalized_battery(read_battery(mouse, device) if supported else {}, supported)
        result["battery"] = battery
        polling_rate = read_polling_rate(mouse, device)
        if polling_rate is not None:
            result["polling_rate_hz"] = polling_rate
        target = gen2_hid_target(mouse, device)
        result["polling_rates"] = polling_choices(mouse.mouse_profile, device)
        result["polling_readback"] = device_id(device) in GEN2_IDS
        if target is not None:
            variant = read_gen2_color_variant(target, device["product_id"] == 0x1890)
            if variant is not None:
                result["device"]["color_variant"] = variant
        if target is not None and not result["dpi"]:
            setting = dict(GEN2_DPI, readback=True)
            try:
                setting["current"] = gen2_dpi_state(read_gen2_dpi(target))
            except (DeviceError, OSError):
                pass  # A sleeping mouse may still have a connected receiver.
            result["dpi"] = [setting]
        result["phase"] = "unavailable" if supported and battery["level"] is None and battery["charging"] is None else "connected"
    return result


def scaled_color(color, brightness):
    if not re.fullmatch(r"#[0-9a-fA-F]{6}", color):
        raise DeviceError("errors.invalid_color")
    if not 0 <= brightness <= 100:
        raise DeviceError("errors.invalid_brightness")
    return "#" + "".join(f"{round(int(color[index:index + 2], 16) * brightness / 100):02x}" for index in (1, 3, 5))


def reactive_value(profile, color, brightness):
    if color is None:
        return None
    if not capabilities(profile)["reactive"]:
        raise DeviceError("errors.unsupported_reactive")
    if color == "off":
        return "off"
    value = scaled_color(color, brightness)
    return "off" if brightness == 0 else value


def send_setting(mouse, name, *values):
    response = getattr(mouse, "set_" + name)(*values)
    if mouse.mouse_profile["settings"][name].get("readback_length") and not response:
        raise DeviceError("errors.no_reply")


def save_changes(mouse, result):
    # Live settings already succeeded; a missing save ACK must not erase them.
    try:
        response = mouse.save()
        if mouse.mouse_profile["save_command"].get("readback_length") and not response:
            result["warning_key"] = "warnings.save_unconfirmed"
    except Exception:
        result["warning_key"] = "warnings.save_unconfirmed"


def validated_dpi(setting, values, preset):
    if not isinstance(values, str) or len(values) > 1024 or not re.fullmatch(r"\s*\d+(?:\s*:\s*\d+)?(?:\s*,\s*\d+(?:\s*:\s*\d+)?)*\s*", values):
        raise DeviceError("errors.invalid_dpi")
    presets = []
    for item in values.split(","):
        axes = [int(value.strip()) for value in item.split(":")]
        if len(axes) > 1 and not setting["xy"]:
            raise DeviceError("errors.invalid_dpi")
        for value in axes:
            if (not setting["min"] <= value <= setting["max"]
                    or (value - setting["min"]) % setting["step"]
                    or (setting["choices"] and value not in setting["choices"])):
                raise DeviceError("errors.invalid_dpi")
        presets.append(":".join(str(value) for value in axes))
    if not 1 <= len(presets) <= setting["max_presets"]:
        raise DeviceError("errors.invalid_dpi")
    if isinstance(preset, bool) or not isinstance(preset, int) or not 0 <= preset < len(presets):
        raise DeviceError("errors.invalid_dpi_preset")
    return ",".join(presets)


def apply_dpi(rivalcfg, selected, setting_id, values, preset=0, save=False, expected=None):
    device = selected_device(rivalcfg, selected)
    with rivalcfg.mouse.get_mouse(vendor_id=device["vendor_id"], product_id=device["product_id"]) as mouse:
        settings = dpi_settings(mouse.mouse_profile)
        target = gen2_hid_target(mouse, device) if not settings else None
        if target is not None:
            settings = [GEN2_DPI]
        setting = next((item for item in settings if item["id"] == setting_id), None)
        if setting is None:
            raise DeviceError("errors.unsupported_dpi")
        values = validated_dpi(setting, values, preset)
        result = {"device": selected.lower(), "setting": setting_id, "values": values, "preset": preset}
        if target is not None:
            apply_gen2_dpi(target, device["product_id"], values, preset, save, result, expected)
            return result
        if save and not mouse.mouse_profile.get("save_command"):
            raise DeviceError("errors.unsupported_save")
        # The public API takes a zero-based preset, independent of device protocol.
        if setting["multi"]:
            send_setting(mouse, setting_id, values, preset)
        else:
            send_setting(mouse, setting_id, int(values))
        if save:
            save_changes(mouse, result)
    return result


def apply_reactive(rivalcfg, selected, color, brightness):
    device = selected_device(rivalcfg, selected)
    if color is None:
        raise DeviceError("errors.invalid_color")
    if not 0 <= brightness <= 100:
        raise DeviceError("errors.invalid_brightness")
    with rivalcfg.mouse.get_mouse(vendor_id=device["vendor_id"], product_id=device["product_id"]) as mouse:
        value = reactive_value(mouse.mouse_profile, color, brightness)
        send_setting(mouse, "reactive_color", value)
    return {"device": selected, "reactive": color, "brightness": brightness}


def apply_lighting(rivalcfg, selected, zone, color, brightness, effect, save, reactive=None):
    # All validation happens before sending the first setting to hardware.
    device = selected_device(rivalcfg, selected)
    output_color = scaled_color(color, brightness)
    result = {"device": selected, "color": color.lower(), "brightness": brightness, "zone": zone, "effect": effect}
    with rivalcfg.mouse.get_mouse(vendor_id=device["vendor_id"], product_id=device["product_id"]) as mouse:
        profile = mouse.mouse_profile
        caps = capabilities(profile)
        zones = [item["id"] for item in caps["zones"]]
        if not zones or (zone != "all" and zone not in zones):
            raise DeviceError("errors.unsupported_zone")
        if effect not in {item["id"] for item in caps["effects"]}:
            raise DeviceError("errors.unsupported_effect")
        if save and not caps["can_save"]:
            raise DeviceError("errors.unsupported_save")
        settings = profile["settings"]
        click_color = reactive_value(profile, reactive, brightness)

        # Black disables the LEDs even if a previously selected effect was animated.
        if effect == "rainbow" and brightness > 0 and "rainbow_effect" in settings:
            send_setting(mouse, "rainbow_effect")
        else:
            for name in zones if zone == "all" else [zone]:
                send_setting(mouse, name, output_color)
            if "light_effect" in settings:
                choices = settings["light_effect"].get("choices", {})
                target = effect if effect != "static" and brightness > 0 else "steady"
                if target in choices:
                    send_setting(mouse, "light_effect", target)
                elif target == "steady" and "static" in choices:
                    send_setting(mouse, "light_effect", "static")
        if click_color is not None:
            send_setting(mouse, "reactive_color", click_color)
        if save:
            save_changes(mouse, result)
    return result


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("action", choices=("status", "apply", "reactive", "dpi", "polling"))
    parser.add_argument("--rivalcfg", default="rivalcfg")
    parser.add_argument("--device", default="auto")
    parser.add_argument("--zone", default="all")
    parser.add_argument("--color", default="#ffffff")
    parser.add_argument("--brightness", type=int, default=100)
    parser.add_argument("--effect", default="static")
    parser.add_argument("--reactive", help="Click-light color or 'off'; omitted leaves the device setting unchanged")
    parser.add_argument("--setting", default="sensitivity")
    parser.add_argument("--dpi", help="DPI value or comma-separated presets (X:Y on profiles with separate axes)")
    parser.add_argument("--preset", type=int, default=0, help="Zero-based DPI preset to activate")
    parser.add_argument("--expected-dpi", help="Gen 2 presets at the start of this edit")
    parser.add_argument("--expected-preset", type=int, help="Active Gen 2 preset at the start of this edit")
    parser.add_argument("--rate", type=int, help="Polling rate in Hz for the selected connection")
    parser.add_argument("--save", action="store_true")
    args = parser.parse_args(argv)
    try:
        # Rivalcfg debug output must never contaminate the JSON protocol.
        with contextlib.redirect_stdout(sys.stderr):
            if any(key in os.environ for key in ("RIVALCFG_PROFILE", "RIVALCFG_DRY")):
                raise DeviceError("errors.debug_environment")
            rivalcfg = load_rivalcfg(args.rivalcfg)
            if args.action == "status":
                value = snapshot(rivalcfg, args.device)
            elif args.action == "reactive":
                value = apply_reactive(rivalcfg, args.device, args.reactive, args.brightness)
            elif args.action == "dpi":
                expected = None
                if args.expected_dpi is not None or args.expected_preset is not None:
                    if args.expected_dpi is None or args.expected_preset is None:
                        raise DeviceError("errors.invalid_dpi")
                    expected = {"values": args.expected_dpi, "preset": args.expected_preset}
                value = apply_dpi(rivalcfg, args.device, args.setting, args.dpi, args.preset, args.save, expected)
            elif args.action == "polling":
                value = apply_polling(rivalcfg, args.device, args.rate, args.save)
            else:
                value = apply_lighting(rivalcfg, args.device, args.zone, args.color, args.brightness, args.effect, args.save, args.reactive)
        result = {"ok": True, "value": value}
    except DeviceError as exc:
        result = {"ok": False, "error": exc.key, "detail": exc.detail}
    except (PermissionError, OSError) as exc:
        result = {"ok": False, "error": "errors.device_access", "detail": str(exc)}
    except Exception as exc:
        result = {"ok": False, "error": "errors.device", "detail": str(exc)}
    print(json.dumps(result, allow_nan=False))
    return 0 if result["ok"] else 1


if __name__ == "__main__":
    sys.exit(main())
