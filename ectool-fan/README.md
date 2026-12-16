# ectool Fan Control

Shows the fan speed and CPU temperature of a laptop whose fan is run by a
ChromeOS-style embedded controller (EC) — Framework Laptops in particular — and
uses `ectool` to switch the fan between the EC's automatic curve, a fixed duty,
full speed, or full speed until the CPU cools to a target temperature.

## Plugin

| Field | Value |
| --- | --- |
| ID | `samxu29/ectool-fan` |
| Entries | Bar widget: `widget`; panel: `panel`; service: `service` |

## Requirements

- A machine whose fan is driven by a ChromeOS-style embedded controller that
  `ectool` can talk to: Framework Laptop 13 and 16 (Intel and AMD), and
  Chromebooks. Developed and tested on a Framework 13 (AMD Ryzen 7040).
- `ectool` with Framework support on `PATH` (on Arch: `fw-ectool-git` from the
  AUR).
- `sudo`, `sh`, `cat`, and `setsid` (util-linux).
- For the RPM readout, the `cros_ec_hwmon` kernel module (Linux 6.11+). Control
  works without it; the bar then shows `—` instead of an RPM.

### One-time setup for fan control

`ectool` talks to `/dev/cros_ec`, which only root can open, so changing the fan
needs a small root helper and a sudoers rule. An administrator installs both by
hand; the plugin never installs or runs anything as root by itself. Until they
are in place the plugin is read-only: RPM and temperature work, and the panel's
controls are disabled.

**1. Install the helper.** It accepts only `auto` and `duty <0-100>`, and only
runs an `ectool` that is owned by root and not writable by anyone else. Read it,
set `ECTOOL` to the absolute path of your `ectool` (`command -v ectool`; the
AUR package installs `/usr/bin/ectool`), then save it as
`/usr/local/bin/ectool-fan-ctl`:

```sh
sudoedit /usr/local/bin/ectool-fan-ctl    # paste the script below
sudo chown root:root /usr/local/bin/ectool-fan-ctl
sudo chmod 0755 /usr/local/bin/ectool-fan-ctl
```

```sh
#!/bin/sh
# ectool-fan-ctl: lets the ectool-fan Noctalia plugin set the fan, and nothing else.
#   ectool-fan-ctl auto        the EC's automatic fan curve
#   ectool-fan-ctl duty <N>    a fixed duty, 0..100 percent
set -eu

# Absolute path of ectool. It must be owned by root and writable only by root.
ECTOOL=/usr/bin/ectool

case "$ECTOOL" in
  /*) ;;
  *) echo "ectool-fan-ctl: ECTOOL must be an absolute path" >&2; exit 3 ;;
esac
if [ -z "$(find "$ECTOOL" -maxdepth 0 -type f -user root ! -perm /022 2>/dev/null)" ]; then
  echo "ectool-fan-ctl: $ECTOOL is missing, not owned by root, or writable by others" >&2
  exit 3
fi

case "${1:-}" in
  auto)
    [ "$#" -eq 1 ] || exit 2
    exec "$ECTOOL" autofanctrl
    ;;
  duty)
    [ "$#" -eq 2 ] || exit 2
    case "$2" in '' | *[!0-9]*) exit 2 ;; esac
    [ "${#2}" -le 3 ] && [ "$2" -le 100 ] || exit 2
    exec "$ECTOOL" fanduty "$2"
    ;;
  *)
    echo "usage: ectool-fan-ctl auto | duty <0-100>" >&2
    exit 2
    ;;
esac
```

**2. Allow your user to run that one file without a password.** `visudo`
checks the rule before saving it:

```sh
sudo visudo -f /etc/sudoers.d/90-noctalia-ectool-fan
```

```
youruser ALL=(root) NOPASSWD: /usr/local/bin/ectool-fan-ctl
```

Open the panel afterwards; it re-checks and unlocks the controls. Granting
access to `/dev/cros_ec` itself is avoided on purpose, since that would allow
every EC command, including flashing.

To undo it:

```sh
sudo rm /etc/sudoers.d/90-noctalia-ectool-fan /usr/local/bin/ectool-fan-ctl
```

## Usage

Add the **ectool Fan Control** widget to the bar. It shows the current fan
RPM; hover it for the mode and CPU temperature. Its colour runs from blue to red:

- **Auto**: by fan speed, from stopped (blue) to the fan's full-speed RPM (red).
  The EC does not report its duty in Auto, so this is RPM against **Fan RPM at
  full speed**.
- **Max**: red.
- **Cool down**: red at the temperature it started from, fading to blue as the
  CPU approaches the target.
- Fixed duty: by the duty, 0% blue to 100% red.

Left-click opens the panel:

- **Auto**: the EC's own fan curve (the default).
- **Max**: 100% duty until you change it.
- **Cool down to**: 100% duty until the CPU reaches the temperature shown
  beside the button (type it and press Enter, or use −/+ in 1 °C steps, 40–90 °C, default 60 °C), then back
  to Auto, with a notification. The target is remembered across restarts.
- **Duty** slider: a fixed duty from 0 to 100% in 5% steps, applied when you
  release it. At 0% the fan stops; the EC still protects the machine by
  throttling and shutting down if it overheats.

```sh
noctalia msg panel-toggle samxu29/ectool-fan:panel
```

## Settings

| Setting | Type | Default | Description |
| --- | --- | --- | --- |
| `colorize_by_status` | `bool` | `true` | Colour the widget blue-to-red by fan speed or cool-down progress, as described above. |
| `show_rpm` | `bool` | `true` | Show the RPM next to the fan icon (under it on vertical bars). Off leaves only the coloured icon; the tooltip still shows the RPM. |
| `allow_popup` | `bool` | `true` | Left-clicking the widget opens the panel. |
| `max_rpm` | `int` | `7680` | Fan RPM at 100% duty (measured on a Framework 13 AMD). In Auto the widget colour is the current RPM against this; it is raised automatically if the fan spins faster. |
| `poll_interval_ms` | `int` | `2500` | How often RPM and temperature are read, in milliseconds. |
| `restore_auto_on_exit` | `bool` | `true` | Hand the fan back to Auto when the shell exits, reloads, or the plugin is disabled, so a fixed duty never outlives it. |

## IPC

The service accepts the same actions as the panel, which is handy for
keybindings:

```sh
noctalia msg plugin samxu29/ectool-fan:service all auto
noctalia msg plugin samxu29/ectool-fan:service all max
noctalia msg plugin samxu29/ectool-fan:service all cooldown
noctalia msg plugin samxu29/ectool-fan:service all duty 40
noctalia msg plugin samxu29/ectool-fan:service all target 55
```

```sh
noctalia msg plugin samxu29/ectool-fan:service all probe
```

`target` sets the **Cool down** temperature in °C (40–90). `probe` re-checks
whether fan control is set up.

## Notes

- Readings come from sysfs: the `cros_ec` hwmon device for the fan, and
  `k10temp` (AMD, Tctl) or `coretemp` (Intel, package) for the CPU temperature.
  Reading runs `sh` and `cat` every poll interval; nothing is written.
- Changing the fan runs `sudo -n /usr/local/bin/ectool-fan-ctl …`, which in
  turn runs `ectool autofanctrl` or `ectool fanduty <N>`. The plugin also runs
  `sudo -n -l /usr/local/bin/ectool-fan-ctl` at start and when the panel opens
  while control is not set up, to check whether control is set up.
- Fan changes are sent one at a time; the panel and widget show a mode only
  once the helper has confirmed it, and a newer request replaces one still
  waiting to be sent.
- **Cool down** needs a CPU temperature reading: it cannot start without one,
  and if readings stop while it runs, the fan goes back to Auto with an error
  notification.
- On exit, **Restore auto on exit** runs the helper's `auto` detached (with
  `setsid`), so it finishes after the shell is gone. If a fan change was still
  in flight, it sends `auto` again once that change has finished or timed out.
- The EC does not report which mode it is in, so the plugin assumes Auto when it
  starts. If the shell crashed while a fixed duty was set, pick **Auto** once.
- The cool-down target is saved to `cooldown_target` in the plugin's data
  directory; nothing else is written.
- No network access.
