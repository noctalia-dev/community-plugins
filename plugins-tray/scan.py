#!/usr/bin/env python3
"""Scan enabled Noctalia plugin manifests and report actionable entries as JSON.

Run off the plugin VM thread by Plugins Tray through noctalia.runAsync so
the Luau entry callbacks stay well inside their CPU budget.

Usage:
    scan.py <home> <self_id> <path_roots_json> <enabled_plugin_id>...
"""

import json
import os
import re
import sys


ENTRY_KINDS = {
    "widget",
    "panel",
    "shortcut",
    "service",
    "layer",
    "launcher_provider",
    "desktop_widget",
}


def parse_value(raw):
    raw = raw.strip()
    if raw.startswith('"'):
        out = []
        i = 1
        while i < len(raw):
            c = raw[i]
            if c == '"':
                break
            if c == "\\" and i + 1 < len(raw):
                i += 1
                n = raw[i]
                out.append({"n": "\n", "t": "\t", "r": "\r"}.get(n, n))
            else:
                out.append(c)
            i += 1
        return "".join(out)
    if raw.startswith("'"):
        end = raw.find("'", 1)
        if end != -1:
            return raw[1:end]
    raw = re.sub(r"\s*#.*$", "", raw)
    return raw.strip()


def parse_manifest(text):
    manifest = {"entries": []}
    current = None
    for raw_line in text.splitlines():
        line = raw_line.strip()
        if not line or line.startswith("#"):
            continue
        if line.startswith("[["):
            match = re.match(r"^\[\[([A-Za-z0-9_]+)\]\]", line)
            kind = match.group(1) if match else None
            if kind in ENTRY_KINDS:
                current = {"kind": kind}
                manifest["entries"].append(current)
            else:
                current = None
        elif line.startswith("["):
            current = None
        else:
            match = re.match(r"^([A-Za-z0-9_-]+)\s*=\s*(.+)$", line)
            if not match:
                continue
            key, value = match.group(1), parse_value(match.group(2))
            if current is not None:
                if key == "id":
                    current["id"] = value
                elif key == "entry":
                    current["entry"] = value
            elif key in ("id", "name", "icon", "description"):
                manifest[key] = value
    return manifest


def read_text(path):
    try:
        with open(path, "r", encoding="utf-8", errors="replace") as handle:
            return handle.read()
    except OSError:
        return None


def source_label(name):
    if name == "official":
        return "Official"
    if name == "community":
        return "Community"
    if not name or name == "local":
        return "Local"
    return name[:1].upper() + name[1:]


def scan_root_for_id(root, plugin_id):
    try:
        names = sorted(os.listdir(root))
    except OSError:
        return None, None
    for name in names:
        path = os.path.join(root, name, "plugin.toml")
        text = read_text(path)
        if text is None:
            continue
        try:
            parsed = parse_manifest(text)
        except Exception:
            continue
        if parsed.get("id") == plugin_id:
            return path, text
    return None, None


def find_manifest(home, plugin_id, slug, path_roots):
    materialized = os.path.join(home, ".local", "state", "noctalia", "plugins", "materialized")
    try:
        sources = sorted(os.listdir(materialized))
    except OSError:
        sources = []
    for source in sources:
        path = os.path.join(materialized, source, slug, "plugin.toml")
        text = read_text(path)
        if text is not None:
            return path, text, source_label(source)

    local_root = os.path.join(home, ".local", "share", "noctalia", "plugins")
    path = os.path.join(local_root, slug, "plugin.toml")
    text = read_text(path)
    if text is not None:
        return path, text, "Local"
    path, text = scan_root_for_id(local_root, plugin_id)
    if text is not None:
        return path, text, "Local"

    for root, label in path_roots:
        path = os.path.join(root, slug, "plugin.toml")
        text = read_text(path)
        if text is not None:
            return path, text, label
        path, text = scan_root_for_id(root, plugin_id)
        if text is not None:
            return path, text, label

    return None, None, None


def supports_toggle(directory, entry_file):
    if not entry_file:
        return False
    if entry_file.startswith("./"):
        entry_file = entry_file[2:]
    content = read_text(os.path.join(directory, entry_file))
    if content is None:
        return False
    return "function onIpc" in content and "toggle" in content


def main():
    if len(sys.argv) < 4:
        sys.stderr.write("usage: scan.py <home> <self_id> <path_roots_json> <enabled...>\n")
        return 2

    home = sys.argv[1]
    self_id = sys.argv[2]
    try:
        path_roots = json.loads(sys.argv[3])
    except Exception:
        path_roots = []
    if isinstance(path_roots, dict):
        path_roots = []
    if not isinstance(path_roots, list):
        path_roots = []
    normalized_roots = []
    for item in path_roots:
        if isinstance(item, list) and len(item) >= 2 and isinstance(item[0], str):
            normalized_roots.append((item[0], str(item[1])))

    enabled = sys.argv[4:]
    actions = []
    seen = set()

    for plugin_id in enabled:
        if not isinstance(plugin_id, str) or plugin_id == self_id or plugin_id in seen:
            continue
        seen.add(plugin_id)
        slug = plugin_id.split("/", 1)[1] if "/" in plugin_id else plugin_id
        manifest_path, text, source = find_manifest(home, plugin_id, slug, normalized_roots)
        if text is None:
            continue
        try:
            manifest = parse_manifest(text)
        except Exception:
            continue
        if manifest.get("id") not in (None, plugin_id):
            continue

        directory = os.path.dirname(manifest_path)
        title = manifest.get("name") or plugin_id
        glyph = manifest.get("icon") or "puzzle"
        description = manifest.get("description") or ""

        panels, services, widgets, shortcuts = [], [], [], []
        for entry in manifest["entries"]:
            kind = entry.get("kind")
            if kind == "panel":
                panels.append(entry)
            elif kind == "service":
                services.append(entry)
            elif kind == "widget":
                widgets.append(entry)
            elif kind == "shortcut":
                shortcuts.append(entry)

        chosen_panel = None
        for panel in panels:
            if panel.get("id") == "panel":
                chosen_panel = panel
                break
        if chosen_panel is None and panels:
            chosen_panel = panels[0]

        if chosen_panel is not None and chosen_panel.get("id"):
            entry_file = chosen_panel.get("entry")
            if entry_file is None or os.path.isfile(os.path.join(directory, entry_file.lstrip("./"))):
                actions.append({
                    "id": "panel:" + plugin_id + ":" + chosen_panel["id"],
                    "kind": "panel",
                    "target": plugin_id + ":" + chosen_panel["id"],
                    "title": title,
                    "glyph": glyph,
                    "pluginId": plugin_id,
                    "source": source or "Plugin",
                    "description": description,
                })
        else:
            candidate = None
            for group in (services, widgets, shortcuts):
                for entry in group:
                    if candidate is None and entry.get("id") and supports_toggle(directory, entry.get("entry")):
                        candidate = entry
            if candidate is not None:
                actions.append({
                    "id": "ipc:" + plugin_id + ":" + candidate["id"] + ":toggle",
                    "kind": "ipc",
                    "target": plugin_id + ":" + candidate["id"],
                    "event": "toggle",
                    "title": title,
                    "glyph": glyph,
                    "pluginId": plugin_id,
                    "source": source or "Plugin",
                    "description": description,
                })

    actions.sort(key=lambda action: (str(action.get("title", "")).lower(), str(action.get("id", ""))))
    json.dump({"actions": actions}, sys.stdout, separators=(",", ":"))
    sys.stdout.write("\n")
    return 0


if __name__ == "__main__":
    sys.exit(main())
