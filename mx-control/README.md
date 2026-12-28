# MX Control

Battery, DPI, SmartShift, scrolling, button remaps, Easy-Switch hosts, saved profiles and
gesture shortcuts for Logitech MX mice and keyboards, from the Noctalia bar. It talks to
the devices over HID++ through Solaar's libraries, so it works over Bluetooth, USB, Bolt
and Unifying.

A port of [omarchy-mxcontrol](https://github.com/zachwilke/omarchy-mxcontrol) by Zach
Wilke: its Python helper ships in `backend/` with four local fixes (see [UPSTREAM.md](UPSTREAM.md)),
and the Noctalia widget, panel and service are new.

## Plugin

| Field | Value |
| --- | --- |
| ID | `gamaraan/mx-control` |
| Entries | Bar widget: `mx`; panel: `panel`; service: `service` |

## Requirements

- `python3` runs the helper in `backend/`.
- `solaar` provides the HID++ libraries the helper imports, and the udev rules that open
  `/dev/hidraw*` to your user (`sudo pacman -S solaar` on Arch). Turn the device off and on
  once after installing it so the rules apply. Without Solaar the plugin only shows
  devices and battery.
- `hyprctl` lists open windows for per-app shortcuts. Shortcuts and pointer acceleration
  are applied through Hyprland, so they need a Hyprland session; every hardware setting
  works on any compositor.
- `pkill` stops the helper when the plugin is disabled.
- A Logitech MX device (or another HID++ device Solaar supports).

## Usage

Add **MX Control** to a bar in Settings → Bar. The capsule shows the battery of the
device with the lowest level and turns the error colour at 15%; hover it for a per-device
list. It shows a crossed-out icon when that device is offline. Left click opens the
panel, right click reads the device again. The panel also opens with:

```sh
noctalia msg panel-toggle gamaraan/mx-control:panel
noctalia msg panel-toggle gamaraan/mx-control:panel keyboard
```

The optional context `mouse`, `keyboard` or a device id opens the panel on that device;
without one it keeps the last selection. To make a capsule with `device = "keyboard"` open
the keyboard, give that widget instance its own click action in `settings.toml`:

```toml
[widget.mx_keyboard.actions]
left = "panel-toggle gamaraan/mx-control:panel keyboard"
right = "plugin gamaraan/mx-control:service all refresh"
```

The panel has five tabs:

- **Point & Scroll** – DPI (a slider when the device reports an evenly spaced DPI list),
  pointer acceleration (system default or macOS-style, mice only), scroll wheel and thumb
  wheel settings, and any other setting the device reports.
- **Buttons & Actions** – one group per button with its hardware action and mode
  (regular, diverted, gestures). A button's mode is locked while it has a shortcut.
- **Easy-Switch** – the paired hosts. Switching takes a second click, because it sends the
  device to the other computer.
- **Profiles** – named snapshots of the device's settings, including pointer acceleration,
  to save, apply and delete.
- **Shortcuts** – give a divertable button a shortcut, a sequence of up to eight, or four
  directional gestures, for all apps or as a per-app override. Shortcuts go to the focused
  window. A button's mode must be Regular to take one.

Every setting is drawn from the kind the helper reports, so settings this plugin has no
special code for still get a control.

## Settings

| Setting | Type | Default | Description |
| --- | --- | --- | --- |
| `show_value` | `bool` | `true` | Show the lowest device's battery percentage next to the icon in the bar. |
| `device` | `select` | `lowest` | Which device the capsule shows: `lowest` (lowest battery of all devices), `mouse` or `keyboard`. |

## IPC

```sh
noctalia msg plugin gamaraan/mx-control:service all refresh
```

Reads the devices again, the same as right-clicking the capsule.

## Notes

- **Processes:** the service runs `python3 backend/mxctl.py runtime-dir`, then keeps
  `python3 backend/mxctl.py serve` running in the background (restarted when its heartbeat
  stops, stopped with `pkill` when the plugin is disabled or the shell exits). It runs
  `hyprctl -j clients` when the Shortcuts tab opens. The panel and widget spawn nothing.
- **Files:** the helper writes `status.json` and short-lived `cmd-*.json` command files in
  `$XDG_RUNTIME_DIR/omarchy-mx/` (mode 0700), and profiles, pointer preferences and
  shortcuts in `~/.config/omarchy-mx/` (mode 0600). Profiles and shortcuts saved with the
  Omarchy plugin carry over. Through Solaar's libraries it also records the settings it
  changes in `~/.config/solaar/config.yaml`, as the Solaar app does, and writes them back
  within about 10 seconds when a device resets, so the Solaar app need not be running.
  Another tool that writes device settings when a device connects, such as OpenLogi or
  logiops, overrides them; configure the device in one tool only.
- **Devices and compositor:** the helper opens Logitech `/dev/hidraw*` devices and reads
  sysfs. Shortcuts and pointer acceleration go through Hyprland's IPC socket. There is no
  network access.

## Development

```bash
lua tests/shared_test.lua      # logic tests (plain Lua; shared.luau stays Lua-compatible)
python3 tests/reapply_test.py  # re-applying saved settings after a reset (needs Solaar)
noctalia plugins lint .        # settings declared vs. used
```

`.luau` edits reload live. Changes to `translations/` or `plugin.toml` are read at plugin
load: `noctalia msg plugins disable gamaraan/mx-control`, then `enable`.

## Licence

GPL-2.0-or-later, as upstream.
