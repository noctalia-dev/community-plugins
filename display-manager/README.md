# Display Manager

Inspect and arrange Wayland displays from Noctalia. On backends that allow editing, you can preview modes, refresh rates, scale, rotation and placement before keeping a change. Unconfirmed previews begin rollback when the 15-second window expires.

## Plugin

| Field | ID |
| --- | --- |
| Plugin | `jonilchan/display-manager` |
| Panel | `panel` |
| Bar widget | `widget` |
| Control Center shortcut | `open` |
| Background service | `service` |
| Display identification layer | `identify` |
| Preview confirmation layer | `confirm` |

## Requirements

- Noctalia 5 with plugin API 43 or newer in a supported Wayland session.
- `python3` 3.10 or newer for the display backend. Umbriel configuration saves require Python 3.11 or newer.
- `systemd-run` and `systemctl` with a running systemd user manager for preview rollback.
- `loginctl` for session lock detection during [laptop panel recovery](docs/setup.md#laptop-panel-recovery). The service uses `sh` and `sleep` to restart the watcher, and the panel uses `rmdir` for cleanup.
- Pillow for the draggable arrangement canvas (`python3-pillow` on Fedora).
- `wl-mirror` 0.18 or newer to duplicate a display on Niri or Umbriel.

The manifest lists tools for all supported desktops. Install only the tools for your session and the features you use.

| Session | Additional commands |
| --- | --- |
| Niri | `niri` for inventory and validation, `journalctl` for verified saves |
| Hyprland | No extra client required for runtime IPC |
| Sway or Scroll | `swaymsg` or `scrollmsg`, respectively |
| Labwc, Mango or dwl | `wlr-randr` |
| Umbriel | `wlr-randr` for editing, `umbriel` for configuration validation |
| KDE Plasma Wayland | `env` and `kscreen-doctor` for inventory, `kcmshell6` to open Display Settings |

See [compositor setup](docs/setup.md) for versions and editing opt-ins.

## Usage

### Install

Clone [Display Manager](https://github.com/jonilchan/display-manager) into a directory named `display-manager`. Add the directory **containing** your `display-manager` checkout as a local source:

```sh
noctalia msg plugins source add display-dev path /path/to/parent-directory
noctalia msg plugins enable jonilchan/display-manager
```

Alternatively, put the checkout in `$XDG_DATA_HOME/noctalia/plugins/display-manager` (typically under `~/.local/share`) and enable it in **Settings → Plugins**.

### Open the panel

```sh
noctalia msg panel-toggle jonilchan/display-manager:panel
```

To open it from the bar, add **Display Manager** under **Settings → Bar → Widgets → Add Widget**, or use `"jonilchan/display-manager:widget"` in your bar configuration. To open it from Control Center, add the **Display Manager** shortcut in its settings. Both entries toggle the same panel.

### Use the panel

- **Arrangement:** Drag displays or edit their coordinates. Edges snap and overlapping placements are rejected. **Identify** shows the display numbers on-screen.
- **Display Settings:** Choose an advertised mode and adjust the controls available on your backend. Read-only backends present the detected state instead.
- **Apply:** Start a 15-second preview. Choose **Keep and save** if your backend supports persistence, or **Keep for this session** if it does not. **Restore** cancels immediately. The systemd timer can revert the preview even after Noctalia closes.
- **Profiles:** On editable backends, save layouts in Noctalia and preview them before applying. Built-in screen-switching presets appear only when that backend can enable and disable outputs.
- **Duplicate:** On Niri and Umbriel, `wl-mirror` puts a fullscreen copy on each target; switching its workspace can hide it. On Hyprland, apply and confirm a native mirror layout. KDE shows existing duplication without changing it.

The panel follows Noctalia’s interface language and falls back to English. Select Simplified Chinese in Noctalia’s settings for Chinese labels.

![Arrangement tab with two test displays](docs/screenshots/panel.png)

[Display Settings](docs/screenshots/settings.png) · [Preview countdown](docs/screenshots/preview.png) · [Identify overlay](docs/screenshots/identify.png)

## IPC

Run one of these commands to toggle the panel, briefly show display numbers, or refresh the detected outputs and their settings.

```sh
noctalia msg plugin jonilchan/display-manager:service all open
noctalia msg plugin jonilchan/display-manager:service all identify
noctalia msg plugin jonilchan/display-manager:service all refresh
```

On an editable backend, `profile` starts a **15-second preview**. Choose a **Keep** option before time runs out or rollback begins automatically. Choose **Restore** to revert immediately.

```sh
noctalia msg plugin jonilchan/display-manager:service all profile "Home Office"
```

Replace `"Home Office"` with the exact name of a profile saved for the current compositor. Quote names containing spaces so the shell passes a single argument.

If the backend can enable and disable outputs, you can also pass `internal` (built-in display only), `external` (external displays only), or `extend` (all displays side by side). The first two presets automatically recognize a single `eDP-`, `LVDS-` or `DSI-` display. If detection is ambiguous, select the internal display in the panel. See [profile matching](docs/setup.md#applying-saved-profiles) for dock and connector changes.

## Compositor support

| Compositor | What the plugin can change | Duplication | VRR |
| --- | --- | --- | --- |
| [Niri](docs/setup.md#use-niri-displays) | Preview; save to KDL when verified | Fullscreen window copy | View current activity |
| [Hyprland](docs/setup.md#enable-hyprland-display-changes) | Opt-in editing and managed Lua | Native | Not edited |
| [Umbriel](docs/setup.md#use-umbriel-displays) | Read-only by default; opt in to session edits or managed TOML | Fullscreen window copy | Native policy selector |
| [Sway](docs/setup.md#use-sway-or-scroll-displays) | Session-only editing and saved profiles | No | Toggle on supported outputs |
| [Scroll](docs/setup.md#use-sway-or-scroll-displays) | Session-only editing; profiles separate from Sway | No | Toggle on supported outputs |
| [Labwc](docs/setup.md#use-labwc-displays) | Read-only by default; opt in to session edits | No | No editing |
| [Mango](docs/setup.md#use-mango-displays) | Read-only by default; opt-in session edits for awake outputs | No | No editing |
| [dwl](docs/setup.md#use-dwl-displays) | Read-only by default; opt in to session edits for awake outputs | No | No editing |
| [KDE Plasma Wayland](docs/setup.md#use-kde-plasma-wayland) | Read-only; opens native Display Settings | Inspect existing duplication | Inspect configured policy |

See [verification results and hardware checklists](docs/verification.md) for tested versions, output types, and remaining coverage.

## Notes

Noctalia starts the background service and opens the overlays when needed. **Identify** shows the display numbers. Changes to the enabled outputs and saved-profile previews can open a floating confirmation on the active displays.

Saved profiles live in Noctalia's plugin data directory. Preview and rollback state live in `XDG_RUNTIME_DIR`. Keeping a preview writes compositor settings only when the adapter offers **Keep and save**. See [configuration storage](docs/setup.md#where-configuration-is-stored) for details.

## Development

- `plugin.toml` declares the plugin and its Luau entries under `ui/`.
- `display_manager.py` is the stable CLI; `backend/` contains the shared transaction flow, compositor adapters and canvas.
- `translations/` contains `en.json` and `zh-Hans.json`; `tests/` holds the regression tests; `docs/` holds screenshots, setup and verification.
- Keep `thumbnail.webp` at the plugin root for the Noctalia store.

```sh
python3 -m unittest discover -s tests -v
noctalia plugins lint .
```

Put the Luau CLI on PATH for the service and confirmation tests. The suite also requires local Unix sockets. See [backend architecture](docs/display-backends.md), [local compositor testing](docs/local-compositor-testing.md), and [verification](docs/verification.md) before changing an adapter. Follow the upstream translation workflow for community submissions.

[MIT license](LICENSE).
