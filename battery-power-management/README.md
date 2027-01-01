# Battery & Power Management

A battery status widget and control panel for **Noctalia v5**. The bar widget
shows charge percentage, live power draw in watts, and the active power profile.
Clicking it opens a panel to switch the system power profile and set the battery
charge-stop threshold — no root needed at runtime.

> Ported from the Noctalia v4 (Quickshell/QML) plugin of the same name to the v5
> Luau plugin runtime.

![Battery & Power Management widget and panel](screenshot.png)

## Plugin

Manifest id `piero-93/battery-power-management`. It ships three entries that
share one state snapshot (no Lua memory is shared between them):

- `service` — the headless entry: polls the battery, power profile, and charge
  threshold, and performs every system read/write.
- `widget` — the bar widget: battery glyph, `NN% ±W.W`, and an optional profile
  glyph. Click it to open the panel.
- `panel` — the control surface: power-profile switch and charge-limit slider.
  Toggle it from a keybind with:

  ```sh
  noctalia msg panel-toggle piero-93/battery-power-management:panel
  ```

## Features

- **Live bar widget** — battery glyph, `NN% ±W.W`, and an optional profile glyph
  (leaf / scale / gauge), tinted by charge and profile state.
- **Power profiles** — one-tap switch between Power-saver / Balanced / Performance
  via `powerprofilesctl`.
- **Charge threshold** — a slider to cap charging (50–100%) on hardware that
  exposes `charge_control_end_threshold` (ThinkPad, ASUS, and others). Where the
  battery also has a start threshold (`charge_control_start_threshold`), the
  panel shows it, and the plugin lowers it to 5% below the new limit when the
  limit would go under it: the driver rejects a limit below the start threshold.
- **Periodic full charge** (opt-in, off by default) — every N days, and optionally
  every N charge cycles when the battery exposes `cycle_count`, whichever comes
  first, the charge limit goes to 100% until the battery is full and then returns
  to what it was. It keeps the battery gauge calibrated when you normally stop at
  80%. While it runs the panel says so and offers a button to go back to your
  limit at once; the slider keeps showing your own limit, and moving it sets the
  limit to go back to. It survives a shell restart.
- **Time remaining** — time-to-empty / time-to-full via `upower`.

## Requirements

| Tool | Used for | If missing |
|------|----------|------------|
| `powerprofilesctl` | read/set power profile | profile controls are hidden |
| `upower` | time-to-empty/full | time remaining is hidden (watts shown instead) |

`powerprofilesctl` ships with
[power-profiles-daemon](https://gitlab.freedesktop.org/upower/power-profiles-daemon);
`upower` is packaged as `upower` on every major distro.

The service reads sysfs and runs the two tools above through a shell, so `sh`
and `cat` must be on `PATH` — both ship with every distro (coreutils and the
system shell), so there is nothing to install. The bundled setup script
additionally uses `sudo`, `bash`, `dirname`, `getent`, `groupadd`, `usermod`,
`chgrp`, `chmod`, and `udevadm`, all part of coreutils, shadow-utils, and
systemd/udev.

The charge-threshold slider additionally needs the sysfs attribute
`charge_control_end_threshold` to be present **and writable by your user** — see
Setup. On batteries that also expose `charge_control_start_threshold`, that one
must be writable too, or limits below the current start threshold fail.

## Usage

Install the plugin from Noctalia's plugin manager, then add the **Battery &
Power Management** widget from the bar's Add-widget picker.

**Contributors only** — to run it from a checkout instead, register that
checkout as a development source:

```sh
noctalia msg plugins source add dev path /path/to/community-plugins
noctalia msg plugins enable piero-93/battery-power-management
```

`.luau` edits hot-reload; `plugin.toml` changes apply on the next config reload.

## Setup (optional — charge threshold only)

Writing the charge limit needs write access to a root-owned sysfs file. The
included script sets that up once, without giving the plugin root at runtime:

```sh
cd ~/.local/share/noctalia/plugins/battery-power-management/scripts
sudo ./setup-threshold-permissions.sh        # or: sudo ./setup-threshold-permissions.sh BAT1
```

Without an argument the rule matches `BAT*`, covering every battery in the
machine; pass a device name to scope it to one. The script is idempotent, and it
makes these changes to your system:

| Change | Detail |
|--------|--------|
| Creates a group | `battery_ctl`, and adds you to it with `usermod -aG` |
| Installs udev rules | `/etc/udev/rules.d/99-noctalia-battery-power-management.rules` — `chgrp battery_ctl` + `chmod 0664` on `charge_control_end_threshold`, and on `charge_control_start_threshold` where the battery has one |

The group is shared with the separate `battery-threshold` plugin on purpose (same
capability, same semantics), but the rule filename is plugin-specific so the two
never overwrite each other.

Then **log out and back in**. If you skip this setup, everything else still
works; only the threshold slider is affected (it shows a notification on write
failure).

Upgrading from 1.0.x: re-run the script. Older versions of the rule only cover
`charge_control_end_threshold`, so limits below the start threshold fail with a
notification that says so.

### NixOS

`/etc/udev/rules.d` is generated from system config on NixOS, so the script exits
instead of writing to it. Add the equivalent declaratively:

```nix
users.groups.battery_ctl = { };
users.users.<you>.extraGroups = [ "battery_ctl" ];
services.udev.extraRules = ''
  ACTION=="add|change", SUBSYSTEM=="power_supply", KERNEL=="BAT*", RUN+="${pkgs.coreutils}/bin/chgrp battery_ctl /sys$devpath/charge_control_end_threshold", RUN+="${pkgs.coreutils}/bin/chmod 0664 /sys$devpath/charge_control_end_threshold"
  ACTION=="add|change", SUBSYSTEM=="power_supply", KERNEL=="BAT*", TEST=="charge_control_start_threshold", RUN+="${pkgs.coreutils}/bin/chgrp battery_ctl /sys$devpath/charge_control_start_threshold", RUN+="${pkgs.coreutils}/bin/chmod 0664 /sys$devpath/charge_control_start_threshold"
'';
```

## Settings

| Setting | Type | Default | Description |
|---------|------|---------|-------------|
| Colorize by profile | bool | `true` | Tint the widget by active profile |
| Power-saver color | color | `secondary` | Accent for the Power-saver profile |
| Performance color | color | `error` | Accent for the Performance profile |
| Show profile icon | bool | `true` | Show the profile glyph in the widget |
| Show balanced icon | bool | `false` | Also show the glyph on Balanced |
| Battery device | string | `BAT0` | sysfs battery name (`BAT0`, `BAT1`, …) |
| Periodic full charge | bool | `false` | Raise the limit to 100% now and then, then restore it |
| Full charge every (days) | int | `30` | Days since the last full charge before the next one |
| Full charge every (cycles) | int | `0` | Also start one after this many cycles (`0` = off); needs `cycle_count` |

## What it does to your system

For review transparency (this plugin is trusted, unsandboxed Luau):

- **Reads** `/sys/class/power_supply/<device>/uevent`,
  `/sys/class/power_supply/<device>/charge_control_end_threshold` and, if
  present, `charge_control_start_threshold` every 5 s.
- **Runs** `powerprofilesctl get` and
  `upower -i /org/freedesktop/UPower/devices/battery_<device>` on every third
  poll (~15 s), each guarded by `commandExists`, plus
  `powerprofilesctl set <profile>` when you pick a profile.
- **Writes** the threshold to
  `/sys/class/power_supply/<device>/charge_control_end_threshold` only when you
  move the slider. If the new limit is below the current start threshold, it
  first writes `charge_control_start_threshold` (5% below the new limit).
- **Reads** `cycle_count` from the same directory on every poll, when present.
- **Writes** a small state file (`full-charge.state`: time and cycle count of the
  last full charge, and the limit to restore while one is running) in the
  plugin's own data directory, and only with periodic full charge on. During a
  full charge it writes the threshold like the slider does (100% at the start,
  the previous limit at the end).
- All of the above go through `noctalia.runAsync`, which executes via
  `/bin/sh -c`, so each poll spawns a shell (and a `cat` for the sysfs read).
  The configurable device name is reduced to a single path segment and
  shell-quoted before use; the threshold is clamped to 50–100.
- **No network access.**
- The **setup script** is never invoked by the plugin; you run it yourself with
  `sudo`. Its system changes are listed in Setup above.

## License

GPL-3.0
