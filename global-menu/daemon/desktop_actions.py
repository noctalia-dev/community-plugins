"""Desktop-only launcher. No shell parsing or app-menu input."""
import sys
from pathlib import Path


def dispatch(action, value, gio, glib):
    if action == "file-manager":
        manager = gio.AppInfo.get_default_for_type("inode/directory", False)
        return bool(manager and manager.launch([], None))
    if action == "special":
        if value == "home":
            path = glib.get_home_dir()
        else:
            ids = {"documents": glib.UserDirectory.DIRECTORY_DOCUMENTS,
                   "downloads": glib.UserDirectory.DIRECTORY_DOWNLOAD,
                   "desktop": glib.UserDirectory.DIRECTORY_DESKTOP}
            if value not in ids:
                return False
            path = glib.get_user_special_dir(ids[value])
        if not path:
            return False
        action, value = "directory", path
    if action == "directory":
        path = Path(value)
        return bool(path.is_absolute() and path.is_dir() and
                    gio.AppInfo.launch_default_for_uri(path.as_uri(), None))
    if action == "trash":
        return bool(gio.AppInfo.launch_default_for_uri("trash:///", None))
    if action == "recent-document":
        from recent_documents import safe_document
        path = safe_document(value)
        return bool(path and gio.AppInfo.launch_default_for_uri(path.as_uri(), None))
    if action == "url":
        from urllib.parse import urlsplit
        parsed = urlsplit(value)
        if parsed.scheme not in ("https", "http") or not parsed.netloc:
            return False
        return bool(gio.AppInfo.launch_default_for_uri(value, None))
    if action == "application":
        import re
        if not re.fullmatch(r"[A-Za-z0-9_.-]+\.desktop", value):
            return False
        try:
            from gi.repository import GioUnix
            cls = GioUnix.DesktopAppInfo
        except (ImportError, AttributeError):
            cls = gio.DesktopAppInfo
        app = cls.new(value)
        return bool(app and app.launch([], None))
    return False


def main(args):
    if not 1 <= len(args) <= 2:
        return 2
    try:
        from gi.repository import Gio, GLib
        return 0 if dispatch(args[0], args[1] if len(args) == 2 else "", Gio, GLib) else 1
    except Exception:
        # Never include private paths or URLs in diagnostics.
        return 1


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
