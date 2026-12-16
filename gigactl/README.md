# GigaCtl

Adds panel for controlling cooling profiles, fan speeds, and keyboard backlighting on supported Gigabyte laptops using [gigactl](https://github.com/smairio/gigactl).

## Plugin

| Field | Value |
|---|---|
| ID | `superjaba2000/gigactl` |
| Entries | Bar widget: `gigactl`; panel: `panel`; service: `service` |

## Features

- Switch between cooling profiles:
  - **Quiet** — quiet operation.
  - **Balanced** — balanced operation.
  - **Performance** — high-performance mode.
  - **MAX** — maximum cooling.
- Manual fan speed control in **Manual** mode. (doesn’t work well enough yet)
- Keyboard backlight brightness adjustment.
- Keyboard backlight color selection.
- Option to synchronize the keyboard backlight color with a selected system color: **Primary**, **Secondary**, **Tertiary**, or **Error**.
- Optional widget glyph that reflects the active cooling profile.

## Settings

| Setting | Type | Default | Description |
|---|---|---:|---|
| `update_interval` | int | 800 | Interval between widget and service polling updates, in milliseconds (100–5000, step 100). |
| `saturation_multiplier` | double | 1.4 | Saturation multiplier applied to synchronized system colors (0.7–3.0, step 0.01). |
| `show_profile_glyph` | bool | `false` | Widget setting. Show a glyph that reflects the active cooling profile instead of the default gauge. |

## Requirements

- `gigactl` must be installed and its daemon must be running.
- `busctl` must be available on `PATH`.
- System D-Bus must be available.
- Supported Gigabyte laptop hardware based on the Clevo platform.

The plugin delegates hardware control to `gigactl`; it does not control the fans or keyboard backlight directly.

## Usage

1. Install and configure [gigactl](https://github.com/smairio/gigactl), including its running daemon.
2. Install this plugin in Noctalia Shell and add the `gigactl` widget to your panel.
3. Click the widget to open the control panel, or run:

   ```sh
   noctalia msg panel-toggle superjaba2000/gigactl:panel
   ```

## Supported Devices

This plugin is intended for Gigabyte laptops based on the Clevo platform that are supported by [gigactl](https://github.com/smairio/gigactl).

Plugin compatibility depends directly on whether the installed version of gigactl supports the hardware.

**Check the list of supported devices before installing:**

[gigactl — Supported Hardware](https://github.com/smairio/gigactl#supported-hardware)

Pay attention to the device compatibility statuses:

- **Verified** — tested and verified by the gigactl author.
- **Reported working** — reported to be working by users.
- **Expected to work** — expected to be compatible, but not yet tested in practice.

Installation and operation on unsupported hardware are not guaranteed.

## Acknowledgements

Special thanks to [smairio](https://github.com/smairio) for creating **gigactl**, a utility that provides fan control, cooling profile management, and keyboard backlight control on Gigabyte laptops.

This plugin is an independent integration of gigactl to Noctalia.


## License

This project is distributed under the [MIT License](LICENSE).
