"""Verify visible fullscreen duplication windows on Umbriel."""
from .mirror import Mirror


APP_ID = "at.yrlf.wl_mirror"


class UmbrielMirror(Mirror):
    unit_prefix = "display-manager-umbriel-mirror-"
    placement_error = "wl-mirror did not open visibly on"

    def __init__(self, session_path, command, windows):
        super().__init__(session_path, command)
        self.windows = windows

    def placed_targets(self, titles, moved):
        windows = self.windows()
        if not isinstance(windows, list) or any(not isinstance(window, dict) for window in windows):
            raise ValueError("Invalid Umbriel window inventory")
        visible = {(w.get("title"), w.get("output")) for w in windows
                   if w.get("app_id") == APP_ID and w.get("fullscreen") is True and w.get("visible") is True}
        return {name for name, title in titles.items() if (title, name) in visible}
