#!/usr/bin/env python3
"""Read and write the split tunneling part of Proton VPN's settings.json.

Proton reads the app list from
features.split_tunneling.config_by_mode.<mode>.app_paths (proton-vpn-api-core,
proton/vpn/core/settings/split_tunneling.py). The file is edited with Python's
json so the rest of it is kept as is; noctalia.json.encode would turn every
empty list in the file into {}.

Usage:
  split_settings.py read
  split_settings.py write <true|false> <JSON list of app paths>
Prints {"available", "enabled", "apps"}; "available" is false when the file is
missing or unreadable.
"""
import json
import os
import sys
import tempfile

SETTINGS = os.path.join(
    os.environ.get("XDG_CONFIG_HOME") or os.path.expanduser("~/.config"),
    "Proton", "VPN", "settings.json",
)


def section(data):
    st = data.setdefault("features", {}).setdefault("split_tunneling", {})
    mode = st.get("mode") or "exclude"
    config = st.setdefault("config_by_mode", {}).setdefault(mode, {})
    config.setdefault("mode", mode)
    return st, config


def save(data):
    # Atomic replace with the same permissions, so Proton never reads a half-written file.
    fd, tmp = tempfile.mkstemp(dir=os.path.dirname(SETTINGS), prefix=".settings.", suffix=".json")
    try:
        with os.fdopen(fd, "w", encoding="utf-8") as f:
            json.dump(data, f, indent=4)
        os.chmod(tmp, os.stat(SETTINGS).st_mode & 0o777)
        os.replace(tmp, SETTINGS)
    except BaseException:
        os.unlink(tmp)
        raise


def main():
    try:
        with open(SETTINGS, encoding="utf-8") as f:
            data = json.load(f)
    except (OSError, ValueError):
        print(json.dumps({"available": False, "enabled": False, "apps": []}))
        return
    if not isinstance(data.get("features"), dict):
        print(json.dumps({"available": False, "enabled": False, "apps": []}))
        return
    st, config = section(data)
    if len(sys.argv) == 4 and sys.argv[1] == "write":
        apps = json.loads(sys.argv[3])
        st["enabled"] = sys.argv[2] == "true"
        config["app_paths"] = [str(p) for p in apps] if isinstance(apps, list) else []
        # The plugin used to write the list here; Proton never read it.
        st.pop("apps", None)
        save(data)
    apps = config.get("app_paths") or []
    print(json.dumps({"available": True, "enabled": st.get("enabled") is True, "apps": [str(p) for p in apps]}))


if __name__ == "__main__":
    main()
