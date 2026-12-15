# SuperBar

One combined status icon for your Noctalia bar: a battery ring with Wi-Fi and
volume dots, flanked by GPU/disk bars on the left and CPU/memory bars on the
right. Click it to open a details panel with live system metrics, volume
controls and a Wi-Fi switcher. An optional network speed widget is included.

The icon geometry and design are based on [KirinAu/LuckyBar](https://github.com/KirinAu/LuckyBar)
(MIT); the Linux/Noctalia implementation, sampling and panel are rewritten in Luau.

![SuperBar icon preview](docs/icon.png)

## Plugin

| Field | Value |
| --- | --- |
| ID | `ylxc/superbar` |
| Entries | Bar widget: `icon`, `netspeed`; panel: `panel`; service: `service` |

## Requirements

- Linux with sysfs for battery (`/sys/class/power_supply`), backlight
  (`/sys/class/backlight`) and GPU statistics (`/sys/class/drm` or host GPU
  stats). Missing hardware is handled gracefully.
- `env` (used to run `nmcli` with a stable C locale)
- `nmcli` (NetworkManager) for Wi-Fi status, scanning and connecting
- `wpctl` (WirePlumber) for volume and mute
- `pactl` (PulseAudio/PipeWire utilities) for listing and switching audio outputs
- `powerprofilesctl` (power-profiles-daemon), optional, for low-power-mode ring colour

Noctalia's built-in system monitor is used for CPU, memory, network and GPU
statistics when available; otherwise the plugin reads `/proc` and sysfs.

## Usage

Add the **SuperBar** widgets from Settings → Bar:

- `icon` (`ylxc/superbar:icon`) shows the combined status icon. Left click opens
  the details panel, right click forces an immediate resample.
- `netspeed` (`ylxc/superbar:netspeed`) shows live download and upload rates.
  Add it separately if you want network speed in the bar.

The icon contains, from left to right:

- **GPU bar** and **disk bar** (root filesystem `/` usage), filled bottom-up.
  GPU turns orange at 75% and red at 90%; disk turns orange at 80% and red at 90%.
- **Battery ring** (open at the bottom): green when charging or plugged in,
  yellow in low-power mode, red at 20% or below, otherwise the theme text colour.
  The top shows a bolt while charging, a plug when plugged in but not charging,
  or the battery percentage on battery power.
- **Wi-Fi** inside the ring: dot plus two arcs; inactive arcs are dimmed, and a
  slash is drawn when disconnected.
- **Volume dots** along the bottom gap: the four dots light up with volume and
  their colour reflects screen brightness, from dark yellow through bright
  yellow to white.
- **CPU bar** and **memory bar** on the right. CPU turns orange at 75% and red
  at 90%; memory follows Linux PSI memory pressure (orange at level 2, red at 4).

Open the panel with the bar widget or the command:

```sh
noctalia msg panel-toggle ylxc/superbar:panel
```

The panel has no title bar. Its sections are:

- **Overview**: one row per metric — icon, name, usage bar, percentage — for
  CPU, memory, storage (`/`), battery and screen brightness; the network row
  with download/upload rates is last.
- **Volume**: slider (commit on release), mute button, and a collapsible
  output-device list. Click a device to make it the default sink.
- **Wi-Fi**: current connection with a rescan button, and a collapsible nearby
  network list. Clicking a network connects to it; if NetworkManager asks for
  a password, an input field appears.

Press Esc or click outside the panel to close it.

## Settings

| Setting | Type | Default | Description |
| --- | --- | --- | --- |
| `show_gpu_bars` | `bool` | `true` | Show the GPU activity bar at the far left of the combined icon. |
| `show_disk_bars` | `bool` | `true` | Show the root filesystem (`/`) usage bar on the left of the icon. |
| `show_cpu_bars` | `bool` | `true` | Show the CPU activity bar on the right of the icon. |
| `show_mem_bars` | `bool` | `true` | Show the memory activity bar at the far right of the icon. |
| `show_wifi` | `bool` | `true` | Draw the Wi-Fi signal inside the battery ring. |
| `show_volume_dots` | `bool` | `true` | Show the four brightness-tinted volume dots in the ring's bottom gap. |
| `icon_height` | `int` (10–32) | `20` | Height of the whole icon in the bar, in pixels; width follows the aspect ratio. |
| `show_brightness` | `bool` | `true` | Tint the volume dots by screen brightness and show the brightness row in the panel; turn off for plain text-coloured dots. |
| `show_speed_rx` | `bool` | `true` | Show download speed in the network speed widget. |
| `show_speed_tx` | `bool` | `true` | Show upload speed in the network speed widget. |

## IPC

Both bar widgets accept these events (using the standard `noctalia msg plugin`
syntax):

```sh
noctalia msg plugin ylxc/superbar:icon all refresh
noctalia msg plugin ylxc/superbar:icon all panel
```

`refresh` (alias `poke`) asks the service to resample immediately; `panel`
toggles the details panel.

## Notes

- The service runs continuously while the plugin is enabled. Once per second it
  samples system stats, battery, brightness and memory pressure; every 2 seconds
  `wpctl`; every 5 seconds `nmcli`; every 10 seconds the power profile. The panel
  runs `nmcli`, `pactl` and `wpctl` on demand. All commands are spawned without a
  shell unless noted; `nmcli` commands run through `/usr/bin/env` with
  `LC_ALL=C`.
- Data is read from `/proc/stat`, `/proc/meminfo`, `/proc/net/dev`,
  `/proc/pressure/memory`, `/sys/class/power_supply/*`,
  `/sys/class/backlight/*` and `/sys/class/drm/card*/gt_*_freq_mhz` (Intel i915
  fallback when the host reports no GPU usage). The GPU bar shows an
  approximation from GPU frequency on those systems.
- Generated SVG icons are cached in the plugin data directory
  (`icons/<instance>/*.svg`) and pruned to the most recent files; no other files
  are written.
- Wi-Fi passwords are passed to `nmcli` as argv and are not stored by the
  plugin; NetworkManager manages saved connections.
- No network requests are made by the plugin itself and no credentials are
  persisted.
- Low-power ring colour uses `/sys/firmware/acpi/platform_profile` when present,
  otherwise `powerprofilesctl get` (`power-saver`).
- Reference: [KirinAu/LuckyBar](https://github.com/KirinAu/LuckyBar) — combined
  battery ring, Wi-Fi and volume icon design (MIT), which itself draws on Status Trio.
- Credits: icon design inspired by [KirinAu/LuckyBar](https://github.com/KirinAu/LuckyBar)
  (MIT) and its Status Trio inspiration.

## License

MIT
