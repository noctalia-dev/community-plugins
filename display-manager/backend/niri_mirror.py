"""Locate Niri mirror windows by workspace and move each at most once."""
import json

from .mirror import Mirror


class NiriMirror(Mirror):
    unit_prefix = "display-manager-mirror-"

    def placed_targets(self, titles, moved):
        windows = json.loads(self.command("niri", "msg", "-j", "windows"))
        workspaces = json.loads(self.command("niri", "msg", "-j", "workspaces"))
        if any(not isinstance(items, list) or any(not isinstance(item, dict) for item in items)
               for items in (windows, workspaces)):
            raise ValueError("Invalid Niri mirror inventory")
        outputs = {item["id"]: item.get("output") for item in workspaces}
        targets = {title: name for name, title in titles.items()}
        placed = set()
        for window in windows:
            name = targets.get(window.get("title"))
            if name is None:
                continue
            output = outputs.get(window.get("workspace_id"))
            if output == name:
                placed.add(name)
            elif output and name not in moved:
                self.command("niri", "msg", "action", "move-window-to-monitor", "--id", str(window["id"]), name)
                moved.add(name)
        return placed
