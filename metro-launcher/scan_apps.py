#!/usr/bin/env python3
"""Scan desktop entries and AppImages, writing the Metro app cache.

Usage: scan_apps.py <cache-path>

Shared by the Metro panel and the /m launcher provider. The scan runs
outside Luau (as a python3 subprocess via noctalia.runAsync) because
enumerating and parsing every .desktop file would exceed the panel
script CPU budget. The result is written atomically (pid-unique temp
file plus os.replace) to the plugin data directory.
"""

import json
import os
import re
import sys


def desktop_dirs(home):
    dirs = [
        "/usr/share/applications",
        "/usr/local/share/applications",
        os.path.join(home, ".local/share/applications"),
        os.path.join(home, "Applications"),
        os.path.join(home, ".local/share/flatpak/exports/share/applications"),
        "/var/lib/flatpak/exports/share/applications",
        "/var/lib/snapd/desktop/applications",
    ]
    # Also include $XDG_DATA_DIRS/<...> entries, de-duplicated.
    xdg = os.environ.get("XDG_DATA_DIRS", "/usr/local/share:/usr/share")
    for base in xdg.split(":"):
        base = base.strip()
        if base:
            path = os.path.join(base, "applications")
            if path not in dirs:
                dirs.append(path)
    return dirs


def parse_desktop_entry(path):
    """Return {'name', 'generic'} or None if not a launchable app."""
    try:
        with open(path, "r", errors="ignore") as handle:
            lines = handle.read().splitlines()
    except OSError:
        return None

    in_entry = False
    name = ""
    generic = ""
    executable = ""
    no_display = False
    hidden = False
    for raw in lines:
        line = raw.strip()
        if line == "[Desktop Entry]":
            in_entry = True
            continue
        if line.startswith("[") and in_entry:
            break
        if not in_entry or not line or line.startswith("#") or "=" not in line:
            continue
        key, value = line.split("=", 1)
        key = key.strip()
        value = value.strip()
        if key == "Name" and not name:
            name = value
        elif key == "GenericName" and not generic:
            generic = value
        elif key == "Exec" and not executable:
            executable = value
        elif key == "NoDisplay":
            no_display = value.lower() == "true"
        elif key == "Hidden":
            hidden = value.lower() == "true"

    if not name or not executable or no_display or hidden:
        return None
    return {"name": name, "generic": generic}


def clean_appimage_name(filename):
    name = re.sub(r"(?i)\.appimage$", "", filename)
    name = re.sub(r"-x86_64.*$", "", name)
    name = re.sub(r"-amd64.*$", "", name)
    name = re.sub(r"[-_][0-9]+(\.[0-9]+).*$", "", name)
    return name.replace("-", " ").replace("_", " ").strip() or filename


def collect_games(home):
    """Games from alexander/game-launcher's scanner cache, if it exists.

    That plugin's launcher provider cannot be queried from another
    plugin (no such API), but its scanner writes a plain JSON cache at
    $XDG_CACHE_HOME/gamelauncher/games.json with run_command protocol
    URLs (steam://rungameid/<id>, lutris:rungame/<slug>,
    heroic://launch/<id>). Metro surfaces those entries alongside
    desktop apps; launch URLs are re-validated in Luau before use.
    """
    cache_home = os.environ.get("XDG_CACHE_HOME") or os.path.join(home, ".cache")
    path = os.path.join(cache_home, "gamelauncher", "games.json")
    try:
        with open(path, "r") as handle:
            raw = json.load(handle)
    except (OSError, ValueError):
        return []
    if not isinstance(raw, list):
        return []

    labels = {"steam": "Steam game", "lutris": "Lutris game", "heroic": "Heroic game"}
    games = []
    for entry in raw:
        if not isinstance(entry, dict):
            continue
        name = str(entry.get("name") or "").strip()
        runner = str(entry.get("runner") or "").strip()
        run_command = str(entry.get("run_command") or "").strip()
        game_id = str(entry.get("id") or "").strip()
        if not name or not runner or not run_command or not game_id:
            continue
        cover = str(entry.get("cover") or "")
        if cover and not os.path.isfile(cover):
            cover = ""
        games.append(
            {
                "id": f"game:{runner}:{game_id}",
                "name": name,
                "generic": labels.get(runner, runner + " game"),
                "url": run_command,
                "icon": cover,
            }
        )
    return games


def collect_apps(home):
    seen = set()
    apps = []

    for directory in desktop_dirs(home):
        try:
            files = os.listdir(directory)
        except OSError:
            continue
        for filename in sorted(files):
            if not filename.endswith(".desktop"):
                continue
            desktop_id = filename[: -len(".desktop")]
            if desktop_id in seen:
                continue
            parsed = parse_desktop_entry(os.path.join(directory, filename))
            if parsed is None:
                continue
            seen.add(desktop_id)
            apps.append(
                {"id": desktop_id, "name": parsed["name"], "generic": parsed["generic"]}
            )

    appimage_dirs = [
        os.path.join(home, "Applications"),
        os.path.join(home, "AppImages"),
        os.path.join(home, ".local/bin"),
    ]
    for directory in appimage_dirs:
        try:
            files = os.listdir(directory)
        except OSError:
            continue
        for filename in sorted(files):
            if not filename.lower().endswith(".appimage"):
                continue
            path = os.path.join(directory, filename)
            if not os.path.isfile(path):
                continue
            app_id = "appimage:" + path
            if app_id in seen:
                continue
            seen.add(app_id)
            apps.append(
                {
                    "id": app_id,
                    "name": clean_appimage_name(filename),
                    "generic": "AppImage",
                    "exec": path,
                }
            )

    for game in collect_games(home):
        if game["id"] not in seen:
            seen.add(game["id"])
            apps.append(game)

    apps.sort(key=lambda app: app["name"].lower())
    return apps


def main():
    if len(sys.argv) != 2:
        print("usage: scan_apps.py <cache-path>", file=sys.stderr)
        return 2
    cache_path = sys.argv[1]
    apps = collect_apps(os.path.expanduser("~"))
    out = {
        "version": 1,
        "pendingIndex": 999999,
        "pendingTotal": len(apps),
        "apps": apps,
    }
    parent = os.path.dirname(cache_path)
    if parent:
        os.makedirs(parent, exist_ok=True)
    tmp_path = f"{cache_path}.tmp.{os.getpid()}"
    with open(tmp_path, "w") as handle:
        json.dump(out, handle)
    os.replace(tmp_path, cache_path)
    print("ok")
    return 0


if __name__ == "__main__":
    sys.exit(main())
