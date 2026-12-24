#!/usr/bin/env python3
"""Export and import backup helper for Status Window (state.json).

Uses standard desktop file choosers only (no custom UI windows):
  1. xdg-desktop-portal FileChooser (SaveFile / OpenFile) via GLib/Gio D-Bus
  2. zenity --file-selection
  3. kdialog --getsavefilename / --getopenfilename
"""

import argparse
import datetime
import json
import os
import shutil
import subprocess
import sys
import time
import urllib.parse


def emit(payload: dict, exit_code: int = 0):
    sys.stdout.write(json.dumps(payload) + "\n")
    sys.stdout.flush()
    sys.exit(exit_code)


def default_backup_dir() -> str:
    for cand in ("~/Documents", "~/Downloads", "~"):
        p = os.path.expanduser(cand)
        if os.path.isdir(p):
            return p
    return os.path.expanduser("~")


def default_backup_name() -> str:
    today = datetime.date.today().isoformat()
    return f"status-window-backup-{today}.json"


def portal_choose(mode: str) -> tuple[bool, str | None, bool]:
    """mode: 'save' | 'open'. Returns (supported, path, cancelled)."""
    try:
        from gi.repository import Gio, GLib
    except Exception:
        return (False, None, False)

    try:
        bus = Gio.bus_get_sync(Gio.BusType.SESSION, None)
    except Exception:
        return (False, None, False)

    unique_name = bus.get_unique_name()
    if not unique_name:
        return (False, None, False)

    sender = unique_name.lstrip(":").replace(".", "_")
    token = f"sw_backup_{os.getpid()}_{int(time.time() * 1000)}"
    req_path = f"/org/freedesktop/portal/desktop/request/{sender}/{token}"

    result = {"done": False, "path": None, "cancelled": False}
    loop = GLib.MainLoop()

    def on_response(_conn, _sender, _obj_path, _iface, _signal, params):
        try:
            response_code, results = params.unpack()
            if response_code == 0:
                uris = results.get("uris") or []
                if uris:
                    parsed = urllib.parse.urlparse(uris[0])
                    if parsed.scheme == "file":
                        result["path"] = urllib.parse.unquote(parsed.path)
            else:
                result["cancelled"] = True
        except Exception:
            result["cancelled"] = True
        result["done"] = True
        loop.quit()

    sub_id = bus.signal_subscribe(
        "org.freedesktop.portal.Desktop",
        "org.freedesktop.portal.Request",
        "Response",
        req_path,
        None,
        Gio.DBusSignalFlags.NONE,
        on_response,
    )

    try:
        json_filter = ("JSON Backup", [(0, "*.json"), (0, "*.JSON")])
        all_filter = ("All Files", [(0, "*")])
        options = {
            "handle_token": GLib.Variant("s", token),
            "filters": GLib.Variant("a(sa(us))", [json_filter, all_filter]),
            "current_folder": GLib.Variant.new_bytestring(
                os.fsencode(default_backup_dir())
            ),
        }

        if mode == "save":
            method = "SaveFile"
            title = "Export Status Window Backup"
            options["accept_label"] = GLib.Variant("s", "Export")
            options["current_name"] = GLib.Variant("s", default_backup_name())
        else:
            method = "OpenFile"
            title = "Import Status Window Backup"
            options["accept_label"] = GLib.Variant("s", "Import")
            options["multiple"] = GLib.Variant("b", False)

        bus.call_sync(
            "org.freedesktop.portal.Desktop",
            "/org/freedesktop/portal/desktop",
            "org.freedesktop.portal.FileChooser",
            method,
            GLib.Variant("(ssa{sv})", ("", title, options)),
            GLib.VariantType("(o)"),
            Gio.DBusCallFlags.NONE,
            15000,
            None,
        )

        GLib.timeout_add_seconds(270, lambda: (loop.quit(), False)[1])
        loop.run()
    except Exception:
        bus.signal_unsubscribe(sub_id)
        return (False, None, False)

    bus.signal_unsubscribe(sub_id)
    if not result["done"]:
        return (True, None, True)
    return (True, result["path"], result["cancelled"])


def zenity_choose(mode: str) -> tuple[bool, str | None, bool]:
    exe = shutil.which("zenity")
    if not exe:
        return (False, None, False)
    try:
        if mode == "save":
            default_path = os.path.join(default_backup_dir(), default_backup_name())
            cmd = [
                exe,
                "--file-selection",
                "--save",
                "--confirm-overwrite",
                "--title=Export Status Window Backup",
                f"--filename={default_path}",
                "--file-filter=JSON Backup | *.json *.JSON",
            ]
        else:
            cmd = [
                exe,
                "--file-selection",
                "--title=Import Status Window Backup",
                f"--filename={default_backup_dir()}/",
                "--file-filter=JSON Backup | *.json *.JSON",
                "--file-filter=All Files | *",
            ]
        proc = subprocess.run(cmd, capture_output=True, text=True, timeout=270)
        if proc.returncode == 0 and proc.stdout.strip():
            return (True, proc.stdout.strip(), False)
        return (True, None, True)
    except Exception:
        return (False, None, False)


def kdialog_choose(mode: str) -> tuple[bool, str | None, bool]:
    exe = shutil.which("kdialog")
    if not exe:
        return (False, None, False)
    try:
        if mode == "save":
            default_path = os.path.join(default_backup_dir(), default_backup_name())
            cmd = [
                exe,
                "--title", "Export Status Window Backup",
                "--getsavefilename", default_path, "JSON Backup (*.json)",
            ]
        else:
            cmd = [
                exe,
                "--title", "Import Status Window Backup",
                "--getopenfilename", default_backup_dir(), "JSON Backup (*.json);;All Files (*)",
            ]
        proc = subprocess.run(cmd, capture_output=True, text=True, timeout=270)
        if proc.returncode == 0 and proc.stdout.strip():
            return (True, proc.stdout.strip(), False)
        return (True, None, True)
    except Exception:
        return (False, None, False)


def choose_path(mode: str) -> tuple[str | None, bool, str | None]:
    for fn in (portal_choose, zenity_choose, kdialog_choose):
        supported, path, cancelled = fn(mode)
        if supported:
            return (path, cancelled, None)
    return (None, False, "Install zenity, kdialog, or python3-gobject for file dialogs.")


def validate_state_payload(raw_obj: dict) -> tuple[dict | None, str | None]:
    """Accept either a wrapped backup envelope or a raw state.json dict."""
    if not isinstance(raw_obj, dict):
        return (None, "Backup file must be a JSON object.")
    if raw_obj.get("plugin") == "ebadshelby/status-window" and isinstance(raw_obj.get("state"), dict):
        state = raw_obj["state"]
    else:
        state = raw_obj

    required_keys = ("level", "stats", "dailyQuests")
    if not all(k in state for k in required_keys):
        return (None, "Not a valid Status Window backup file.")
    if not isinstance(state.get("level"), (int, float)) or state["level"] < 1:
        return (None, "Invalid player level in backup.")
    if not isinstance(state.get("stats"), dict) or not isinstance(state.get("dailyQuests"), list):
        return (None, "Corrupted stats or quests in backup.")

    for key in ("avatarPath", "avatarRawPath", "avatarOrigPath"):
        val = state.get(key)
        if isinstance(val, str) and val and not os.path.isfile(val):
            state[key] = ""

    return (state, None)


def do_export(state_file: str, dest_path: str) -> dict:
    src = os.path.abspath(os.path.expanduser(state_file))
    if not os.path.isfile(src):
        return {"ok": False, "error": "No saved state found yet."}
    try:
        with open(src, "r", encoding="utf-8") as f:
            state = json.load(f)
    except Exception as e:
        return {"ok": False, "error": f"Failed to read state: {e}"}

    dest = os.path.abspath(os.path.expanduser(dest_path))
    if not dest.lower().endswith(".json"):
        dest += ".json"

    bundle = {
        "plugin": "ebadshelby/status-window",
        "backupVersion": 1,
        "exportedAt": datetime.datetime.now(datetime.timezone.utc).isoformat(),
        "state": state,
    }
    try:
        os.makedirs(os.path.dirname(dest), exist_ok=True)
        tmp = dest + ".tmp"
        with open(tmp, "w", encoding="utf-8") as f:
            json.dump(bundle, f, indent=2, ensure_ascii=False)
        os.replace(tmp, dest)
    except Exception as e:
        return {"ok": False, "error": f"Could not write backup: {e}"}

    return {"ok": True, "path": dest, "filename": os.path.basename(dest)}


def do_import(state_file: str, src_path: str) -> dict:
    src = os.path.abspath(os.path.expanduser(src_path))
    if not os.path.isfile(src):
        return {"ok": False, "error": "Selected backup file not found."}
    try:
        with open(src, "r", encoding="utf-8") as f:
            raw = json.load(f)
    except Exception as e:
        return {"ok": False, "error": f"Invalid JSON: {e}"}

    state, err = validate_state_payload(raw)
    if err or state is None:
        return ({"ok": False, "error": err or "Invalid backup"})

    target = os.path.abspath(os.path.expanduser(state_file))
    try:
        os.makedirs(os.path.dirname(target), exist_ok=True)
        if os.path.isfile(target):
            shutil.copy2(target, os.path.join(os.path.dirname(target), "state.pre_import.json"))
        state["rev"] = int(state.get("rev", 1)) + 1
        tmp = target + ".tmp"
        with open(tmp, "w", encoding="utf-8") as f:
            json.dump(state, f, ensure_ascii=False)
        os.replace(tmp, target)
    except Exception as e:
        return {"ok": False, "error": f"Could not restore backup: {e}"}

    name = str(state.get("playerName") or "Player")
    lvl = int(state.get("level") or 1)
    return {"ok": True, "summary": f"Restored {name} (LV. {lvl})"}


def main():
    p = argparse.ArgumentParser()
    p.add_argument("--state-file", required=True, help="Path to plugin state.json")
    p.add_argument("--file", help="Optional explicit file path (skips file dialog)")
    group = p.add_mutually_exclusive_group(required=True)
    group.add_argument("--export", action="store_true", help="Export backup JSON")
    group.add_argument("--import", dest="do_import", action="store_true", help="Import backup JSON")
    args = p.parse_args()

    mode = "save" if args.export else "open"
    chosen = args.file
    if not chosen:
        chosen, cancelled, err = choose_path(mode)
        if err:
            emit({"ok": False, "error": err})
        if cancelled or not chosen:
            emit({"ok": False, "cancelled": True})

    if args.export:
        emit(do_export(args.state_file, chosen))
    emit(do_import(args.state_file, chosen))


if __name__ == "__main__":
    main()
