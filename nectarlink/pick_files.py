"""Return the portal's selected local files as a JSON array on stdout."""

import json
import os
import stat
import sys

import gi

gi.require_version("Xdp", "1.0")
from gi.repository import Gio, GLib, Xdp


def local_paths(uris):
    paths = []
    for uri in uris:
        # A query or fragment is not part of a filename. Literal ? and # in
        # a filename arrive percent-encoded, as do newlines and spaces.
        if not uri.startswith("file:") or "?" in uri or "#" in uri:
            raise ValueError("not a local file URI")
        path, host = GLib.filename_from_uri(uri)
        if (host or "").lower() not in ("", "localhost"):
            raise ValueError("not a local file")
        # Desktop's outgoing_paths skips symlinks. Reject the whole selection
        # so a mixed list cannot silently send only some of the chosen files.
        if not stat.S_ISREG(os.lstat(path).st_mode):
            raise ValueError("not a regular file")
        path.encode("utf-8")  # /v1/send accepts UTF-8 paths, not arbitrary Unix bytes.
        paths.append(path)
    if not paths:
        raise ValueError("no selected files")
    return paths


def pick(title):
    portal = Xdp.Portal.new()
    loop = GLib.MainLoop()
    status = 1

    def finished(source, result):
        nonlocal status
        try:
            selection = source.open_file_finish(result)
        except GLib.Error as error:
            if error.matches(Gio.io_error_quark(), Gio.IOErrorEnum.CANCELLED):
                status = 10
        else:
            try:
                paths = local_paths(selection.unpack()["uris"])
                sys.stdout.buffer.write(json.dumps(paths, ensure_ascii=False).encode("utf-8"))
                status = 0
            except (GLib.Error, KeyError, TypeError, ValueError, OSError):
                status = 11
        finally:
            loop.quit()

    portal.open_file(None, title, None, None, None, Xdp.OpenFileFlags.MULTIPLE, None, finished)
    loop.run()
    return status


if __name__ == "__main__":
    sys.exit(pick(sys.argv[1]))
