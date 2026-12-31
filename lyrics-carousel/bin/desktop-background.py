#!/usr/bin/env python3
"""Controls the host card behind the Lyrics Carousel desktop widgets.

Usage: desktop-background.py <read|toggle|set <true|false>>

Noctalia's desktop widget editor owns the card around every widget and
defaults `background` to true. This helper changes that leaf only for the
placements of this plugin, through `noctalia msg config-set` (the supported
way to write the host configuration without racing the shell), leaving the
other settings of the widget and every other plugin's widgets untouched.
`read` prints true when at least one placement has the card enabled.
"""

from __future__ import annotations

import subprocess
import sys

# The plugin directory must stay clean: importing the sibling `paths` module
# would leave a bin/__pycache__ inside the deployed copy.
sys.dont_write_bytecode = True

try:
    import tomllib
except ImportError:  # pragma: no cover - python < 3.11
    tomllib = None

from paths import settings_path

WIDGET_TYPE = "faminec/lyrics-carousel:desktop"


def load_settings() -> dict:
    """Reads Noctalia's settings.toml, or an empty table if it cannot be read."""
    if tomllib is None:
        return {}
    try:
        with open(settings_path(), "rb") as handle:
            data = tomllib.load(handle)
    except (OSError, tomllib.TOMLDecodeError):
        return {}
    return data if isinstance(data, dict) else {}


def widgets_table(data: dict) -> dict:
    """The desktop widget table, without trusting the file's structure."""
    desktop = data.get("desktop_widgets")
    if not isinstance(desktop, dict):
        return {}
    widgets = desktop.get("widget")
    return widgets if isinstance(widgets, dict) else {}


def target_ids(data: dict) -> list[str]:
    """Ids of this plugin's desktop widget placements, in a stable order."""
    widgets = widgets_table(data)
    return sorted(
        str(widget_id)
        for widget_id, widget in widgets.items()
        if isinstance(widget, dict) and widget.get("type") == WIDGET_TYPE
    )


def background_enabled(data: dict) -> bool:
    """True when any placement has the host card on.

    A placement with no explicit `background` shows the card: Noctalia's
    default is true. With no placement at all the card is effectively off.
    """
    widgets = widgets_table(data)
    for widget_id in target_ids(data):
        widget = widgets.get(widget_id) or {}
        settings = widget.get("settings") or {}
        if not isinstance(settings, dict):
            settings = {}
        if settings.get("background", True) is not False:
            return True
    return False


def toml_key(value: str) -> str:
    """Quotes a widget id as a TOML basic string (ids can contain quotes)."""
    escaped = (
        value.replace("\\", "\\\\")
        .replace('"', '\\"')
        .replace("\n", "\\n")
        .replace("\r", "\\r")
        .replace("\t", "\\t")
    )
    return f'"{escaped}"'


def config_set_value(ids: list[str], enabled: bool) -> str:
    """The inline table passed to `noctalia msg config-set`."""
    flag = "true" if enabled else "false"
    entries = ", ".join(
        f"{toml_key(widget_id)} = {{ settings = {{ background = {flag} }} }}"
        for widget_id in ids
    )
    return "{ " + entries + " }"


def call_config_set(value: str, runner=subprocess.run) -> int:
    """Writes the widget table through Noctalia's IPC."""
    try:
        result = runner(
            ["noctalia", "msg", "config-set", "desktop_widgets.widget", value],
            capture_output=True,
            text=True,
            timeout=10,
        )
    except (OSError, subprocess.SubprocessError) as error:
        print(f"noctalia config-set failed: {error}", file=sys.stderr)
        return 1
    if result.returncode != 0 or (result.stdout or "").strip() != "ok":
        detail = ((result.stderr or "") + (result.stdout or "")).strip()
        print(f"noctalia config-set failed: {detail or result.returncode}", file=sys.stderr)
        return 1
    return 0


def apply_background(enabled: bool, data: dict | None = None, runner=subprocess.run) -> int:
    """Sets the host card of every placement; succeeds trivially without any."""
    if data is None:
        data = load_settings()
    ids = target_ids(data)
    if not ids:
        return 0
    return call_config_set(config_set_value(ids, enabled), runner=runner)


def main(argv: list[str]) -> int:
    if len(argv) == 2 and argv[1] == "read":
        print("true" if background_enabled(load_settings()) else "false")
        return 0
    if len(argv) == 2 and argv[1] == "toggle":
        data = load_settings()
        enabled = not background_enabled(data)
        code = apply_background(enabled, data)
        if code == 0:
            print("true" if enabled else "false")
        return code
    if len(argv) == 3 and argv[1] == "set":
        text = argv[2].strip().lower()
        if text in ("true", "1", "yes", "on"):
            enabled = True
        elif text in ("false", "0", "no", "off"):
            enabled = False
        else:
            print("usage: desktop-background.py set <true|false>", file=sys.stderr)
            return 2
        code = apply_background(enabled)
        if code == 0:
            print("true" if enabled else "false")
        return code
    print("usage: desktop-background.py <read|toggle|set <true|false>>", file=sys.stderr)
    return 2


if __name__ == "__main__":
    raise SystemExit(main(sys.argv))
