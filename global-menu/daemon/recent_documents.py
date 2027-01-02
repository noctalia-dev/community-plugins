"""Bounded, read-only freedesktop recent-document reader."""
import datetime
import json
import os
import stat
import sys
import xml.etree.ElementTree as ET
from pathlib import Path
from urllib.parse import unquote, urlsplit

MAX_BYTES = 1024 * 1024
MAX_ITEMS = 30
BOOKMARK_NS = "{http://www.freedesktop.org/standards/desktop-bookmarks}"


def safe_document(uri):
    if not isinstance(uri, str) or len(uri) > 4096:
        return None
    try:
        parsed = urlsplit(uri)
        if parsed.scheme != "file" or parsed.netloc not in ("", "localhost") or parsed.query or parsed.fragment:
            return None
        path = Path(unquote(parsed.path, errors="strict"))
        if not path.is_absolute() or path.suffix.lower() in {".desktop", ".sh", ".run", ".appimage", ".exe", ".bat", ".cmd", ".url", ".lnk"}:
            return None
        info = path.lstat()
        if not stat.S_ISREG(info.st_mode) or info.st_mode & 0o111:
            return None
        return path
    except (ValueError, OSError, UnicodeError):
        return None


def parse(data, limit):
    if len(data) > MAX_BYTES:
        return []
    try:
        decoded = data.decode("utf-8")
        if "<!DOCTYPE" in decoded or "<!ENTITY" in decoded:
            return []
        root = ET.fromstring(decoded)
    except (ET.ParseError, UnicodeError, ValueError):
        return []
    if root.tag != "xbel":
        return []
    candidates = []
    for node in root.findall("bookmark"):
        uri = node.get("href", "")
        if node.find(".//" + BOOKMARK_NS + "private") is not None:
            continue
        if not uri.startswith("file:") or len(uri) > 4096:
            continue
        try:
            stamp = datetime.datetime.fromisoformat(node.get("modified", "").replace("Z", "+00:00"))
            if stamp.tzinfo is None:
                continue
            order = stamp.timestamp()
        except (ValueError, OverflowError, OSError):
            order = 0
        candidates.append((order, uri))
    candidates.sort(reverse=True)
    items, seen = [], set()
    # Avoid unbounded filesystem probes from an adversarial bookmark file.
    for _, uri in candidates[:MAX_ITEMS * 4]:
        path = safe_document(uri)
        if path is None or path in seen:
            continue
        seen.add(path)
        name = "".join(ch if ch.isprintable() else " " for ch in path.name)[:100]
        items.append({"label": name or "Document", "uri": path.as_uri()})
        if len(items) >= max(1, min(MAX_ITEMS, limit)):
            break
    return items


def read_recent(limit):
    data_home = os.environ.get("XDG_DATA_HOME") or str(Path.home() / ".local/share")
    if not os.path.isabs(data_home):
        return []
    filename = Path(data_home) / "recently-used.xbel"
    try:
        fd = os.open(filename, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK)
        with os.fdopen(fd, "rb") as stream:
            info = os.fstat(stream.fileno())
            if not stat.S_ISREG(info.st_mode) or info.st_uid != os.getuid() or info.st_size > MAX_BYTES:
                return []
            return parse(stream.read(MAX_BYTES + 1), limit)
    except (OSError, ValueError):
        return []


if __name__ == "__main__":
    try:
        limit = int(sys.argv[1])
        print(json.dumps(read_recent(limit), ensure_ascii=True))
    except Exception:
        # Never include filenames, URI or parsing exceptions in diagnostics.
        print("[]")
