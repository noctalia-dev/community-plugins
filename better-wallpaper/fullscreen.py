"""Batch the visibility check for all active Niri outputs."""
import json
import os
import subprocess
import sys


def query(command):
    return json.loads(subprocess.check_output(["niri", "msg", "--json", command], timeout=1))


def visibility(outputs, mode, pause_locked):
    result = {item["name"]: False for item in outputs}
    if pause_locked:
        try:
            locked = subprocess.check_output([
                "loginctl", "show-session", os.getenv("XDG_SESSION_ID") or "auto",
                "-p", "LockedHint", "--value"], timeout=1, stderr=subprocess.DEVNULL)
            if locked.strip() == b"yes":
                return dict.fromkeys(result, True)
        except (OSError, subprocess.SubprocessError):
            pass
    if mode == "off" or not os.getenv("NIRI_SOCKET"):
        return result
    try:
        workspaces = {w["id"]: w["output"] for w in query("workspaces") if w.get("is_active")}
        sizes = {o["name"]: (o["width"], o["height"]) for o in outputs}
        for window in query("windows"):
            output = workspaces.get(window.get("workspace_id"))
            layout = window.get("layout") or {}
            tile = layout.get("tile_size")
            if output not in sizes or not tile or window.get("is_floating"):
                continue
            pos = layout.get("tile_pos_in_workspace_view")
            if pos and any(abs(x) > max(1, dim * (.1 if mode == "max" else 0))
                           for x, dim in zip(pos, sizes[output])):
                continue
            if all(a >= (b * .9 if mode == "max" else b - 1) for a, b in zip(tile, sizes[output])):
                result[output] = True
    except (OSError, ValueError, subprocess.SubprocessError):
        pass
    return result


if __name__ == "__main__":
    states = visibility(json.loads(sys.argv[1]), sys.argv[2] if len(sys.argv)>2 else "full",
                        len(sys.argv)>3 and sys.argv[3]=="true")
    print(json.dumps(states if len(sys.argv)>3 else any(states.values())))
