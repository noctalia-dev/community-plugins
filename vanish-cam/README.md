# VanishCam

Virtual webcam controller for [VanishCam](https://github.com/Mhdomer/vanish_webcam) on Noctalia v5. Provides a bar status capsule, a VanishCam Studio control panel, and a compact right-click quick actions menu.

## Plugin

| Field | Value |
| --- | --- |
| ID | `mhdomer/vanish-cam` |
| Entries | Bar widget: `vanish-cam`; panel: `panel`; panel: `menu` |

## Requirements

- Install `vanish-cam` (from `Mhdomer/vanish_webcam`) on `PATH` or in `~/.local/bin`, with `v4l2loopback` loaded for virtual camera output.
- Install `zenity` on `PATH` for the **Browse** custom virtual background image picker.

## Usage

1. Enable `mhdomer/vanish-cam` in Noctalia Settings and add `mhdomer/vanish-cam:vanish-cam` to your bar.
2. **Left-click** the bar widget to open **VanishCam Studio** (`mhdomer/vanish-cam:panel`), **middle-click** to trigger Vanish/Reappear (or Start when stopped), and **right-click** to open the compact quick actions menu (`mhdomer/vanish-cam:menu`).
3. Toggle the Studio panel directly via IPC:

```sh
noctalia msg panel-toggle mhdomer/vanish-cam:panel
```

Toggle the compact right-click quick actions menu directly via IPC:

```sh
noctalia msg panel-toggle mhdomer/vanish-cam:menu
```

## Settings

| Setting | Type | Default | Description |
| --- | --- | --- | --- |
| `default_mode` | `select` | `snap` | Effect mode used when starting VanishCam (`snap`, `naruto`, `normal`, `particles`, `itachi`, `goku`). |
| `compact_bar` | `bool` | `false` | Show only the status icon in the bar without the active mode text. |
| `hide_when_off` | `bool` | `false` | Hide the bar widget completely while VanishCam is stopped. |
| `start_hidden` | `bool` | `true` | Pass `--no-preview` on start and output directly to the virtual camera. |
| `eco_mode` | `bool` | `false` | Launch at `960x540 @ 24 FPS` to reduce CPU usage and battery drain. |
| `cli_command` | `string` | `vanish-cam` | Command or absolute path to the `vanish-cam` executable. |

## IPC

Send commands to the focused `vanish-cam` bar widget instance (use `focused` instead of `all` on multi-monitor setups so toggles fire once):

```sh
noctalia msg plugin mhdomer/vanish-cam:vanish-cam focused toggle
noctalia msg plugin mhdomer/vanish-cam:vanish-cam focused action
noctalia msg plugin mhdomer/vanish-cam:vanish-cam focused freeze
noctalia msg plugin mhdomer/vanish-cam:vanish-cam focused blur
noctalia msg plugin mhdomer/vanish-cam:vanish-cam focused mirror
noctalia msg plugin mhdomer/vanish-cam:vanish-cam focused echo
noctalia msg plugin mhdomer/vanish-cam:vanish-cam focused pause
noctalia msg plugin mhdomer/vanish-cam:vanish-cam focused preview
noctalia msg plugin mhdomer/vanish-cam:vanish-cam focused mode goku
noctalia msg plugin mhdomer/vanish-cam:vanish-cam focused bg studio-dark
```

## Notes

- **Subprocesses:** Spawns `sh -c` to run the configured `vanish-cam` CLI on user actions (zero subprocesses during idle/active polling), and spawns `zenity --file-selection` only when clicking **Browse** for a custom virtual background image.
- **Filesystem access:** Reads `/tmp/vanish_cam.state.json` directly for live state polling (`850ms` while running, `2500ms` while stopped), and reads/writes `prefs.json` inside `noctalia.pluginDataDir()` to persist Mirror, Snap excuse, Virtual Background, and mode selection.
- **Network:** None.
- **Compositor support:** Tested on Niri with Noctalia `v5.6.0` (`plugin_api = 43`).
