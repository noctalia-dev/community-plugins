# Upstream

`backend/` is a copy of the Python helper from
[omarchy-mxcontrol](https://github.com/zachwilke/omarchy-mxcontrol) by **Zach Wilke**,
which drives Logitech HID++ devices through Solaar's libraries. The hard part of this
plugin is that helper, and it is his. Four local changes are listed below.

| | |
|---|---|
| Upstream | https://github.com/zachwilke/omarchy-mxcontrol |
| Copied at | `0968d77`, 2026-09-08 (v1.6.0) |
| Licence | GPL-2.0-or-later, see `LICENSE` |
| Files | `mxctl.py`, `mxactions.py`, `mxpointer.py` |

SHA-256 of the copied files. `mxctl.py` differs from upstream by the local changes below;
the other two are byte-identical:

```
8f70e1cc0b4ba122efa3bac92ec5ab2500e251c565bfaaa0cfd8e598f41fcfe8  backend/mxctl.py
6f14325f8710bb185adf19712d0acfb7dc2440ea58bbe8c793fcbdd02467a767  backend/mxactions.py
f22cb52bb21e399e40f13fd00f38f661252dd9759013d82b89e03277bfaa3157  backend/mxpointer.py
```

## What is new here

Everything outside `backend/`: the Noctalia service, bar widget and panel (`*.luau`),
the manifest and translations. The upstream QML/JS UI is not used.

## Local changes in `mxctl.py`

`reapply_saved()` writes the saved Solaar settings back when a device resets (power
switch, battery swap). The Solaar app does this on device activation; `serve` did not, so
without the app running a mouse fell back to its default DPI. `serve` checks every
`RESET_CHECK_SEC` through the HID++ ConfigChange cookie, which a reset clears. Re-apply
this change when copying a newer upstream `mxctl.py`.

`refresh_batteries()` skipped every device whose Solaar `online` flag was false and never
retried one whose battery read had failed. A keyboard that was asleep when `serve` first
read it (an MX Mechanical on Bolt does this) kept `battery: null` until the helper
restarted, because no kernel `hidpp_battery` node covers it either. Such a device is now
pinged and read again. The HID++ battery read also no longer runs every `HEARTBEAT_SEC`:
it runs when the reset check (which already pings every device) sees a device come back
online, and otherwise every `BATTERY_POLL_SEC` (10 min). Re-apply this change too.

A device that answers pings but whose battery is still unknown is retried every
`MISSING_BATTERY_RETRY_SEC` (30 s). If Solaar first probed it while it slept, its
cached feature table stays empty and `battery()` keeps returning `None` although the
device is awake; `refresh_batteries()` then rebuilds that table once and reads again.
Re-apply this change too.

The cached table can also hold a wrong index: an MX Mechanical had UNIFIED BATTERY cached
at the DEVICE FW VERSION index, so the firmware type byte read as 1%. Before each battery
read, `check_battery_index()` asks the device for the battery feature's index (one ROOT
request) and rebuilds the table if it differs. Re-apply this change too.

## Kept on purpose

- The helper still uses `$XDG_RUNTIME_DIR/omarchy-mx/` and `~/.config/omarchy-mx/`, so
  profiles and actions saved with the Omarchy plugin carry over.
- Commands reach the helper as spool files (`cmd-*.json`) that the service writes
  directly, instead of `mxctl.py write-cmd` on stdin, because Noctalia's `runAsync`
  cannot feed stdin. The file format is the one `write-cmd` produces.

## Updating

Copy the three files from a newer upstream commit, re-apply the local changes, update the
table and hashes above,
then re-check the `status.json` shape and command ops against `shared.luau`.
