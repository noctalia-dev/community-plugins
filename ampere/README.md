# Ampere

Battery level of wireless mice and keyboards in the Noctalia bar. UPower
peripherals show up on their own; devices that only report their level over
vendor HID are read by a small bundled Python helper. Lamzu, Compx/ATK,
MCHOSE and Razer protocols are supported today; each one is a separate driver
module, so more can be added.

## Plugin

| Field | Value |
| --- | --- |
| ID | `crian/ampere` |
| Bar widget | `bar` |
| Panel | `panel` |
| Service | `service` |
| Panel command | `noctalia msg panel-toggle crian/ampere:panel` |

## Requirements

- `upower`, normally already running on a desktop. The plugin reads it with
  `upower --dump` and follows changes with `upower --monitor`.
- `python3` for the vendor HID reader, standard library only.
- `pkill` (procps) to stop the reader when the setting is turned off.
- Noctalia 5.6.0 or newer; the plugin declares API 55 for `ui.ring`.
- Read access to `/dev/hidraw*` for vendor HID devices. Install the rule once,
  otherwise those mice are not read:

```sh
sudo tee /etc/udev/rules.d/71-ampere.rules >/dev/null <<'EOF'
SUBSYSTEM=="hidraw", ATTRS{idVendor}=="373e", ATTRS{idProduct}=="001e", MODE="0660", TAG+="uaccess"
SUBSYSTEM=="hidraw", ATTRS{idVendor}=="373e", ATTRS{idProduct}=="001c", MODE="0660", TAG+="uaccess"
SUBSYSTEM=="hidraw", ATTRS{idVendor}=="3554", ATTRS{idProduct}=="f50d", MODE="0660", TAG+="uaccess"
SUBSYSTEM=="hidraw", ATTRS{idVendor}=="3554", ATTRS{idProduct}=="f50f", MODE="0660", TAG+="uaccess"
SUBSYSTEM=="hidraw", ATTRS{idVendor}=="3554", ATTRS{idProduct}=="f510", MODE="0660", TAG+="uaccess"
SUBSYSTEM=="hidraw", ATTRS{idVendor}=="37b0", ATTRS{idProduct}=="0001", MODE="0660", TAG+="uaccess"
SUBSYSTEM=="hidraw", ATTRS{idVendor}=="37b0", ATTRS{idProduct}=="0007", MODE="0660", TAG+="uaccess"
SUBSYSTEM=="hidraw", ATTRS{idVendor}=="37b0", ATTRS{idProduct}=="000d", MODE="0660", TAG+="uaccess"
SUBSYSTEM=="hidraw", ATTRS{idVendor}=="37b0", ATTRS{idProduct}=="000e", MODE="0660", TAG+="uaccess"
SUBSYSTEM=="hidraw", ATTRS{idVendor}=="37b0", ATTRS{idProduct}=="0010", MODE="0660", TAG+="uaccess"
SUBSYSTEM=="hidraw", ATTRS{idVendor}=="37b0", ATTRS{idProduct}=="0011", MODE="0660", TAG+="uaccess"
SUBSYSTEM=="hidraw", ATTRS{idVendor}=="37b0", ATTRS{idProduct}=="0015", MODE="0660", TAG+="uaccess"
SUBSYSTEM=="hidraw", ATTRS{idVendor}=="373b", ATTRS{idProduct}=="102e", MODE="0660", TAG+="uaccess"
SUBSYSTEM=="hidraw", ATTRS{idVendor}=="373b", ATTRS{idProduct}=="1031", MODE="0660", TAG+="uaccess"
SUBSYSTEM=="hidraw", ATTRS{idVendor}=="373b", ATTRS{idProduct}=="103f", MODE="0660", TAG+="uaccess"
SUBSYSTEM=="hidraw", ATTRS{idVendor}=="373b", ATTRS{idProduct}=="1040", MODE="0660", TAG+="uaccess"
SUBSYSTEM=="hidraw", ATTRS{idVendor}=="373b", ATTRS{idProduct}=="104c", MODE="0660", TAG+="uaccess"
SUBSYSTEM=="hidraw", ATTRS{idVendor}=="373b", ATTRS{idProduct}=="104d", MODE="0660", TAG+="uaccess"
SUBSYSTEM=="hidraw", ATTRS{idVendor}=="373b", ATTRS{idProduct}=="1085", MODE="0660", TAG+="uaccess"
SUBSYSTEM=="hidraw", ATTRS{idVendor}=="373b", ATTRS{idProduct}=="11b6", MODE="0660", TAG+="uaccess"
SUBSYSTEM=="hidraw", ATTRS{idVendor}=="373b", ATTRS{idProduct}=="11d9", MODE="0660", TAG+="uaccess"
SUBSYSTEM=="hidraw", ATTRS{idVendor}=="373b", ATTRS{idProduct}=="11fe", MODE="0660", TAG+="uaccess"
SUBSYSTEM=="hidraw", ATTRS{idVendor}=="373b", ATTRS{idProduct}=="1270", MODE="0660", TAG+="uaccess"
SUBSYSTEM=="hidraw", ATTRS{idVendor}=="3554", ATTRS{idProduct}=="f503", MODE="0660", TAG+="uaccess"
SUBSYSTEM=="hidraw", ATTRS{idVendor}=="3554", ATTRS{idProduct}=="f502", MODE="0660", TAG+="uaccess"
SUBSYSTEM=="hidraw", ATTRS{idVendor}=="3554", ATTRS{idProduct}=="f524", MODE="0660", TAG+="uaccess"
SUBSYSTEM=="hidraw", ATTRS{idVendor}=="3554", ATTRS{idProduct}=="f526", MODE="0660", TAG+="uaccess"
SUBSYSTEM=="hidraw", ATTRS{idVendor}=="3554", ATTRS{idProduct}=="f58a", MODE="0660", TAG+="uaccess"
SUBSYSTEM=="hidraw", ATTRS{idVendor}=="3554", ATTRS{idProduct}=="f58c", MODE="0660", TAG+="uaccess"
SUBSYSTEM=="hidraw", ATTRS{idVendor}=="3554", ATTRS{idProduct}=="f58e", MODE="0660", TAG+="uaccess"
SUBSYSTEM=="hidraw", ATTRS{idVendor}=="3554", ATTRS{idProduct}=="f58f", MODE="0660", TAG+="uaccess"
SUBSYSTEM=="hidraw", ATTRS{idVendor}=="3554", ATTRS{idProduct}=="f5f6", MODE="0660", TAG+="uaccess"
SUBSYSTEM=="hidraw", ATTRS{idVendor}=="3554", ATTRS{idProduct}=="f5f7", MODE="0660", TAG+="uaccess"
SUBSYSTEM=="hidraw", ATTRS{idVendor}=="3554", ATTRS{idProduct}=="fb3d", MODE="0660", TAG+="uaccess"
SUBSYSTEM=="hidraw", ATTRS{idVendor}=="3554", ATTRS{idProduct}=="fb3e", MODE="0660", TAG+="uaccess"
SUBSYSTEM=="hidraw", ATTRS{idVendor}=="260d", ATTRS{idProduct}=="1154", MODE="0660", TAG+="uaccess"
SUBSYSTEM=="hidraw", ATTRS{idVendor}=="260d", ATTRS{idProduct}=="1175", MODE="0660", TAG+="uaccess"
SUBSYSTEM=="hidraw", ATTRS{idVendor}=="260d", ATTRS{idProduct}=="1193", MODE="0660", TAG+="uaccess"
SUBSYSTEM=="hidraw", ATTRS{idVendor}=="260d", ATTRS{idProduct}=="1196", MODE="0660", TAG+="uaccess"
SUBSYSTEM=="hidraw", ATTRS{idVendor}=="33e4", ATTRS{idProduct}=="3854", MODE="0660", TAG+="uaccess"
SUBSYSTEM=="hidraw", ATTRS{idVendor}=="33e4", ATTRS{idProduct}=="4719", MODE="0660", TAG+="uaccess"
SUBSYSTEM=="hidraw", ATTRS{idVendor}=="3837", ATTRS{idProduct}=="1001", MODE="0660", TAG+="uaccess"
SUBSYSTEM=="hidraw", ATTRS{idVendor}=="3837", ATTRS{idProduct}=="100a", MODE="0660", TAG+="uaccess"
SUBSYSTEM=="hidraw", ATTRS{idVendor}=="3837", ATTRS{idProduct}=="100b", MODE="0660", TAG+="uaccess"
SUBSYSTEM=="hidraw", ATTRS{idVendor}=="3837", ATTRS{idProduct}=="4018", MODE="0660", TAG+="uaccess"
SUBSYSTEM=="hidraw", ATTRS{idVendor}=="5253", ATTRS{idProduct}=="0031", MODE="0660", TAG+="uaccess"
SUBSYSTEM=="hidraw", ATTRS{idVendor}=="5253", ATTRS{idProduct}=="1020", MODE="0660", TAG+="uaccess"
SUBSYSTEM=="hidraw", ATTRS{idVendor}=="1532", ATTRS{idProduct}=="009c", MODE="0660", TAG+="uaccess"
EOF
sudo udevadm control --reload-rules
sudo udevadm trigger --subsystem-match=hidraw
```

Wake the mouse once afterwards so it answers. Without the rule the panel says
it is missing; UPower devices are unaffected.

## Usage

Add `crian/ampere:bar` to a bar. Each device gets a glyph, a small level bar and
its percentage; hovering lists all devices, clicking opens the panel with a ring
per device, rename and show/hide.

The panel also opens from a keybinding or script:

```sh
noctalia msg panel-toggle crian/ampere:panel
```

## Settings

| Setting | Type | Default | Description |
| --- | --- | --- | --- |
| `vendor_hid_enabled` | `bool` | `true` | Read devices through vendor HID; on by default. |
| `notify_low` | `bool` | `true` | One notification per discharge when a device gets low. |
| `threshold_low` | `int` | `15` | Low color and notification threshold. |
| `threshold_medium` | `int` | `30` | Medium color threshold. |
| `show_icon` | `bool` | `true` | Device glyph in the bar. |
| `show_bar` | `bool` | `true` | Level bar in the bar; side bars skip it. |
| `show_percentage` | `bool` | `true` | Percentage in the bar. |
| `show_tooltip` | `bool` | `true` | Device list on hover. |
| `colored` | `bool` | `true` | Color the level bar and panel rings by level. |
| `color_high` | `color` | `primary` | Color above the medium threshold. |
| `color_medium` | `color` | `tertiary` | Color between low and medium. |
| `color_low` | `color` | `error` | Color at or below the low threshold. |
| `color_charging` | `color` | `secondary` | Color while charging. |

## IPC

Refresh UPower and vendor readings immediately:

```sh
noctalia msg plugin crian/ampere:service all refresh
```

## Notes

- UPower is read with `upower --dump`. `upower --monitor` runs as a stream, so a
  new level shows up immediately instead of at the next interval.
- The vendor helper runs in `watch` mode: one process that waits for device
  input, reads, and prints a JSON line if something changed. Reads are at least
  90 s apart; a device that sits still is read every 120 s. The panel's refresh
  sends `SIGUSR1` for an immediate read.
- A device that stops answering keeps its last level, dimmed and marked asleep.
- Razer mice on AA batteries report a level but no charging state.
- Cable and receiver collapse into one row when the device reports a serial.
- Renames and hidden flags are stored in
  `$XDG_STATE_HOME/noctalia/plugins/crian/ampere/devices.json`.
- The icon and percentage follow the theme. The level bar and the panel rings
  use `color_high`, `color_medium`, `color_low` and `color_charging`: palette
  roles by default, or a custom hex value.
- No network access. The only file written is `devices.json`.
- Commands spawned: `upower`, `python3`, `pkill`.

## License

GPL-2.0-or-later.
