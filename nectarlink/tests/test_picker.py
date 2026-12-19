"""Exercise the actual helper and libportal against a private D-Bus FileChooser."""

import json
import sys
import tempfile
from pathlib import Path

from gi.repository import Gio, GLib

PORTAL = "org.freedesktop.portal.Desktop"
DESKTOP = "/org/freedesktop/portal/desktop"
TITLE = "Send files to [bbbbbbbb] Phone"
HELPER = Path(__file__).resolve().parents[1] / "pick_files.py"
INTERFACE = Gio.DBusNodeInfo.new_for_xml("""
<node><interface name="org.freedesktop.portal.FileChooser">
  <method name="OpenFile">
    <arg type="s" direction="in"/><arg type="s" direction="in"/>
    <arg type="a{sv}" direction="in"/><arg type="o" direction="out"/>
  </method>
  <property name="version" type="u" access="read"/>
</interface></node>""")


def run_case(bus, code, uris, status, expected=None):
    calls = []

    def open_file(conn, sender, path, interface, method, params, invocation):
        parent, title, opts = params.unpack()
        calls.append((method, parent, title, opts["multiple"]))
        handle = DESKTOP + "/request/" + sender[1:].replace(".", "_") + "/" + opts["handle_token"]
        invocation.return_value(GLib.Variant("(o)", (handle,)))
        conn.emit_signal(sender, handle, "org.freedesktop.portal.Request", "Response",
                         GLib.Variant("(ua{sv})", (code, {"uris": GLib.Variant("as", uris)})))

    registration = bus.register_object(DESKTOP, INTERFACE.interfaces[0], open_file,
                                       lambda *_: GLib.Variant("u", 4), None)
    loop = GLib.MainLoop()
    child = Gio.Subprocess.new([sys.executable, "-IB", str(HELPER), TITLE],
                               Gio.SubprocessFlags.STDOUT_PIPE | Gio.SubprocessFlags.STDERR_PIPE)
    output = []

    def finished(proc, result):
        output.extend(proc.communicate_utf8_finish(result))
        loop.quit()

    def timeout():
        child.force_exit()
        return GLib.SOURCE_REMOVE

    timer = GLib.timeout_add_seconds(5, timeout)
    child.communicate_utf8_async(None, None, finished)
    loop.run()
    bus.unregister_object(registration)
    assert child.get_if_exited(), "picker did not exit after the portal response"
    GLib.source_remove(timer)
    assert calls == [("OpenFile", "", TITLE, True)], calls
    _, stdout, stderr = output
    assert child.get_exit_status() == status, (child.get_exit_status(), stderr)
    assert (json.loads(stdout) if stdout else None) == expected


def main():
    private_bus = Gio.TestDBus.new(Gio.TestDBusFlags.NONE)
    private_bus.up()
    bus = Gio.bus_get_sync(Gio.BusType.SESSION)
    bus.call_sync("org.freedesktop.DBus", "/org/freedesktop/DBus", "org.freedesktop.DBus",
                  "RequestName", GLib.Variant("(su)", (PORTAL, 0)), None, Gio.DBusCallFlags.NONE, 3000, None)
    try:
        with tempfile.TemporaryDirectory() as directory:
            special = Path(directory) / "файл #%?;\ncopy.txt"
            special.touch()
            linked = special.with_name("link")
            linked.symlink_to(special)
            local = special.as_uri()
            run_case(bus, 0, [local, HELPER.as_uri()], 0, [str(special), str(HELPER)])
            run_case(bus, 1, [], 10)
            run_case(bus, 2, [], 1)
            for other in (local.replace("file:///", "file://remote/"), "https://example.invalid/a",
                          local + "?query", "file:///bad%00path", special.parent.as_uri(), linked.as_uri()):
                run_case(bus, 0, [local, other], 11)
    finally:
        bus.close_sync(None)
        del bus
        private_bus.down()
    print("PASS: real Xdp OpenFile/Response, multiple UTF-8 paths, cancellation and all-or-nothing rejection")


if __name__ == "__main__":
    main()
