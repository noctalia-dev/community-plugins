# Better Monitor Control

A fast, lightweight floating monitor control panel built **exclusively for the Umbriel Wayland compositor** and Noctalia Shell. Configure display scaling, refresh rate, internal/external brightness, drag-and-drop multi-monitor layout, and Extend/Mirror mode from a single compact panel — with zero background polling and full config persistence.

## Why Better Monitor Control?

- **Umbriel-native persistence with safety:** Patches `[output.<name>]` in `~/.config/umbriel/config.toml`, validates the temporary file with `umbriel config validate -c` before atomically replacing it, and triggers `config-reload` over Umbriel's native IPC so every change applies live and survives reboots.
- **1-click scaling & automatic repacking:** Switch between `1x`, `1.25x`, `1.5x`, `2x`, and `3x` in one click. Adjacent monitors are automatically repacked to avoid overlaps or gaps, and the floating panel re-centers itself for the new logical resolution.
- **Per-monitor refresh rate presets:** Reads available refresh rates for the active resolution directly from `umbriel outputs` and renders them as a clean 1-row button bar.
- **Unified internal + external brightness:** Reads laptop sysfs backlight (`/sys/class/backlight/*`) with zero subprocess overhead, and controls external monitors via per-bus `ddcutil` (`--bus <N>`) with write coalescing so dragging the slider never floods the I2C bus.
- **Interactive drag-and-drop layout:** Drag monitors to arrange them left, right, above, below, or swap them. Directional drop zones automatically ignore invalid no-op drops and lift the dragged card for a responsive preview.
- **Built-in Extend / Mirror toggle:** Switch between Extend and Mirror (`wl-mirror`) with an adaptive `Source → Mirrored` preview where clicking any target monitor switches the mirror source.
- **Zero idle overhead:** No background service, no timers, no polling — runs only when the panel is open, and follows Noctalia's active theme and `shell.corner_radius_scale`.

## Plugin

| Field | Value |
| --- | --- |
| ID | `1kaye/better-monitor-control` |
| Entries | Panel: `panel` |

## Requirements

- **Compositor:** **Umbriel only** (`umbriel` on `PATH` and `~/.config/umbriel/config.toml`). Other compositors (Hyprland, Niri, Sway, etc.) are not supported.
- **`ddcutil`** (optional, required for external monitor brightness over DDC/CI) with the `i2c-dev` kernel module loaded and user access to `/dev/i2c-*`:
  ```sh
  sudo pacman -S --needed ddcutil
  sudo modprobe i2c-dev
  echo i2c-dev | sudo tee /etc/modules-load.d/i2c-dev.conf
  sudo usermod -aG i2c "$USER"
  ```
- **`wl-mirror`** (optional, required for Mirror mode, since Umbriel does not natively clone outputs):
  ```sh
  sudo pacman -S --needed wl-mirror
  ```

## Usage

Toggle the floating panel via IPC:

```sh
noctalia msg panel-toggle 1kaye/better-monitor-control:panel
```

Recommended Umbriel keybind in `~/.config/umbriel/config.toml`:

```toml
[keybinds]
"Mod+Shift+M" = { action = "spawn noctalia msg panel-toggle 1kaye/better-monitor-control:panel", repeat = false }
```

Recommended Umbriel window rule for Mirror mode (`wl-mirror`) so the mirror covers the target monitor cleanly in scrolling layouts:

```toml
[[window_rule]]
match.app_id = "^at\\.yrlf\\.wl_mirror$"
default_fullscreen = true
border_width = 0
```

## IPC

```sh
noctalia msg plugin 1kaye/better-monitor-control:panel all refresh
noctalia msg plugin 1kaye/better-monitor-control:panel all select <connector>
noctalia msg plugin 1kaye/better-monitor-control:panel all mode <extend|mirror>
noctalia msg plugin 1kaye/better-monitor-control:panel all brightness <0-100>
```

## Notes

- **Compositor support:** Built strictly for **Umbriel**. It writes `[output.<name>]` (`scale`, `mode`, `position`) to `~/.config/umbriel/config.toml` via an atomic temporary file `~/.config/umbriel/.config.toml.tmp` validated with `umbriel config validate -c`.
- **Spawned commands:**
  - `umbriel outputs` — reads available refresh rates per monitor.
  - `umbriel config validate -c ~/.config/umbriel/.config.toml.tmp` — validates config before applying.
  - `noctalia msg brightness-set <connector> <0-100>` — adjusts internal laptop backlight.
  - `ddcutil detect --brief`, `ddcutil [--bus N] getvcp 10 --brief`, `ddcutil [--bus N] setvcp 10 <0-100> --noverify` — reads and sets external monitor brightness.
  - `pgrep -ax wl-mirror`, `pkill -x wl-mirror`, `wl-mirror --fullscreen-output <target> <source>` — manages Mirror/Extend mode.
  - `sh -c "sleep 0.15 && noctalia msg panel-close ... && noctalia msg panel-open ..."` — re-centers the floating panel after scale or layout changes.
- **No network access:** The plugin makes zero network requests.
- **Mirror mode limitation:** Because Umbriel does not natively clone outputs, Mirror mode uses a fullscreen `wl-mirror` window on the target display and resets to Extend after reboot.
