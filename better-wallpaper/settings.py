"""Write the wallpaper fields that Noctalia's plugin API exposes read-only."""
import fcntl
import json
import os
from pathlib import Path
import re
import subprocess
import sys
import tempfile
import tomllib
from contextlib import contextmanager

import tomlkit

PLUGIN_ID = "zigzag/better-wallpaper"
LEGACY_ID = "noctalia/mpvpaper"
MANIFEST = Path(__file__).with_name("plugin.toml")

FILL_MODES = {"center", "crop", "fit", "stretch", "repeat", "span"}
TRANSITIONS = set("fade wipe disc stripes zoom honeycomb vortex pixel diamond golden melt crt".split())
FIELDS = {
    "enabled": bool,
    "better_enabled": bool,
    "directory": str,
    "directory_light": str,
    "directory_dark": str,
    "per_monitor_directories": bool,
    "fill_mode": str,
    "fill_color": str,
    "transition": list,
    "transition_duration": float,
    "edge_smoothness": float,
    "transition_on_startup": bool,
    "sync_transitions": bool,
    "automation.enabled": bool,
    "automation.interval_seconds": int,
    "automation.order": str,
    "automation.recursive": bool,
    "automation.pause_on_fullscreen": bool,
    "favorite": list,
}


def validate(key, value):
    parts = key.split(".")
    field = key
    if len(parts) == 3 and parts[0] == "monitor":
        if not re.fullmatch(r"[\w-]+", parts[1]) or parts[2] not in {
            "fill_color", "directory", "directory_light", "directory_dark",
        }:
            raise ValueError("Invalid monitor setting")
        field = parts[2]
    kind = FIELDS.get(field)
    if type(value) is not kind and (kind is not float or type(value) is not int):
        raise ValueError(f"Invalid value for {key}")
    if key == "favorite":
        keys = {"path", "theme_mode", "palette_source", "builtin_palette",
                "community_palette", "custom_palette", "wallpaper_scheme"}
        if any(
            not isinstance(entry, dict) or not entry.get("path")
            or not entry.keys() <= keys or not all(isinstance(item, str) for item in entry.values())
            for entry in value
        ):
            raise ValueError("Invalid wallpaper favorite")
    if key == "fill_mode" and value not in FILL_MODES:
        raise ValueError("Invalid fill mode")
    if key == "transition" and (
        not value or any(not isinstance(item, str) or item not in TRANSITIONS for item in value)
    ):
        raise ValueError("Choose one or more transition effects")
    if key == "automation.order" and value not in {"random", "alphabetical"}:
        raise ValueError("Invalid rotation order")
    for field_name, lower, upper in (
        ("edge_smoothness", 0, 1),
        ("transition_duration", 0, 10000),
        ("automation.interval_seconds", 1, 86400),
    ):
        if key == field_name and not lower <= value <= upper:
            raise ValueError(f"{key} must be between {lower} and {upper}")
    return parts


@contextmanager
def edit_settings(path):
    path = path.resolve()
    path.parent.mkdir(parents=True, exist_ok=True)
    with path.with_name(".better-wallpaper.lock").open("a") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        old = path.read_text() if path.exists() else ""
        doc = tomlkit.parse(old)
        yield doc
        updated = tomlkit.dumps(doc)
        if updated == old:
            return
        fd, temporary = tempfile.mkstemp(dir=path.parent)
        try:
            with os.fdopen(fd, "w") as stream:
                stream.write(updated)
                stream.flush()
                os.fsync(stream.fileno())
            if (path.read_text() if path.exists() else "") != old:
                raise RuntimeError("Noctalia changed settings during the write. Try again.")
            os.replace(temporary, path)
        finally:
            Path(temporary).unlink(missing_ok=True)


def plugin_fields():
    data = tomllib.loads(MANIFEST.read_text())
    fields = {entry["key"]: entry for entry in data["setting"]}
    fields.update({
        key: {} for key in ("picker_placement", "picker_position", "picker_layer", "picker_open_near_click")
    })
    return fields


def write_setting(path, key, value):
    if key.startswith("video."):
        name = key.removeprefix("video.")
        field = plugin_fields().get(name)
        if field is None or name == "better_enabled" or name.startswith("picker_"):
            raise ValueError(f"Unknown video setting: {name}")
        kind = {"folder": str, "string": str, "select": str, "bool": bool, "int": int}[field["type"]]
        if type(value) is not kind:
            raise ValueError(f"Invalid value for {name}")
        if field["type"] == "select" and value not in {option["value"] for option in field["options"]}:
            raise ValueError(f"Invalid choice for {name}")
        if kind is int and not field["min"] <= value <= field["max"]:
            raise ValueError(f"{name} must be between {field['min']} and {field['max']}")
        sections, field_name = ["plugin_settings", PLUGIN_ID], name
    elif key == "better_enabled":
        validate(key, value)
        sections, field_name = ["plugin_settings", PLUGIN_ID], key
    else:
        parts = validate(key, value)
        sections, field_name = ["wallpaper", *parts[:-1]], parts[-1]
    with edit_settings(path) as table:
        for name in sections:
            table = table.setdefault(name, tomlkit.table())
        table[field_name] = value


def migrate_video(state, config):
    plugin_settings = config.get("plugin_settings", {})
    legacy = plugin_settings.get(LEGACY_ID, {})
    current = plugin_settings.get(PLUGIN_ID, {})
    official_was_enabled = LEGACY_ID in config.get("plugins", {}).get("enabled", [])
    legacy_state = state / "mpvpaper"
    target_state = state / "better-wallpaper"
    if not legacy and not official_was_enabled and not legacy_state.is_dir():
        return 0

    copied = 0
    fields = plugin_fields()
    with edit_settings(state / "settings.toml") as doc:
        root = doc.setdefault("plugin_settings", tomlkit.table())
        target = root.setdefault(PLUGIN_ID, tomlkit.table())
        for key in sorted(fields.keys() - {"better_enabled"}):
            if key in current or key in target:
                continue
            if key == "video_directory":
                # The official plugin interprets empty as ~/Videos. Better
                # Wallpaper instead uses the shared gallery for empty paths.
                value = legacy.get(key) or "~/Videos"
            elif key in legacy:
                value = legacy[key]
            else:
                continue
            if key == "auto_pause" and type(value) is bool:
                value = "full" if value else "off"
            target[key] = value
            copied += 1

        for name, widget in config.get("widget", {}).items():
            widgets = doc.get("widget", {})
            local_widget = widgets.get(name, {})
            if local_widget.get("type", widget.get("type")) != f"{LEGACY_ID}:mpvpaper":
                continue
            widgets = doc.setdefault("widget", tomlkit.table())
            widgets.setdefault(name, tomlkit.table())["type"] = f"{PLUGIN_ID}:mpvpaper"

        shortcuts = doc.get("control_center", {}).get(
            "shortcuts", config.get("control_center", {}).get("shortcuts", [])
        )
        if any(item.get("type") == f"{LEGACY_ID}:shortcut" for item in shortcuts):
            migrated = []
            for short in shortcuts:
                entry = dict(short)
                if entry.get("type") == f"{LEGACY_ID}:shortcut":
                    entry["type"] = f"{PLUGIN_ID}:shortcut"
                migrated.append(entry)
            doc.setdefault("control_center", tomlkit.table())["shortcuts"] = migrated

    # Keep the current Better Wallpaper assignment if this is an upgrade.
    # Legacy scopes are owned by the old plugin and must never be inherited.
    for filename in ("assignments.json", "slideshow_override.json"):
        source = legacy_state / filename
        destination = target_state / filename
        if not source.is_file() or destination.exists():
            continue
        value = json.loads(source.read_text())
        if filename == "assignments.json" and isinstance(value, dict):
            value.pop("launchedAsSystemd", None)
        target_state.mkdir(mode=0o700, parents=True, exist_ok=True)
        fd, name = tempfile.mkstemp(dir=target_state)
        temporary = Path(name)
        try:
            with os.fdopen(fd, "w") as stream:
                json.dump(value, stream, ensure_ascii=False)
            try:
                os.link(temporary, destination)
            except FileExistsError:
                pass
        finally:
            temporary.unlink(missing_ok=True)
    return copied


def migrate_rotation(state, config):
    """Convert a previously enabled video timer once, retaining explicit automation."""
    old = state / "better-wallpaper" / "slideshow_override.json"
    if not old.is_file():
        return
    interval = json.loads(old.read_text()).get("interval", 0)
    if not isinstance(interval, int) or not 0 < interval <= 86400:
        return
    if not config.get("wallpaper", {}).get("automation", {}).get("enabled"):
        with edit_settings(state / "settings.toml") as doc:
            plugin = doc.setdefault("plugin_settings", tomlkit.table()).setdefault(PLUGIN_ID, tomlkit.table())
            automation = doc.setdefault("wallpaper", tomlkit.table()).setdefault("automation", tomlkit.table())
            if not automation.get("enabled") and "rotation_media" not in plugin:
                plugin["rotation_media"] = "video"
                automation.update(enabled=True, interval_seconds=interval, order="alphabetical")
    old.write_text('{"interval":0}')


def main():
    root = os.environ.get("NOCTALIA_STATE_HOME") or os.environ.get("XDG_STATE_HOME")
    state = Path(root) if root else Path.home() / ".local/state"
    state = state / "noctalia"
    if sys.argv[1:] == ["--migrate-video"]:
        raw = subprocess.check_output(["noctalia", "config", "export", "merged", "--credentials", "omit"], text=True)
        config = tomllib.loads(raw)
        copied = migrate_video(state, config)
        migrate_rotation(state, config)
        print(f"Migrated {copied} Video Wallpaper settings.")
    else:
        key, raw_value = sys.argv[1:]
        write_setting(state / "settings.toml", key, json.loads(raw_value))
    subprocess.run(["noctalia", "msg", "config-reload"], check=True)


if __name__ == "__main__":
    try:
        main()
    except (OSError, ValueError, RuntimeError, subprocess.CalledProcessError) as error:
        sys.exit(str(error))
