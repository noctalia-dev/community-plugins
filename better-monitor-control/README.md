# Better Monitor Control

![Better Monitor Control](thumbnail.webp)

A better way to configure displays on the **Umbriel** Wayland compositor with Noctalia Shell. Adjust scaling, refresh rate, internal and external brightness, drag-and-drop monitor layout, and Extend/Mirror mode from a single compact panel, with changes saved directly to your Umbriel config.

## Features

- **Umbriel-native persistence:** Patches `[output.<name>]` in `~/.config/umbriel/config.toml`, validates the temporary file with `umbriel config validate -c` before replacing it, and triggers `config-reload` over Umbriel's native IPC so settings apply immediately and persist across reboots.
- **1-click scaling with automatic repacking:** Switch between `1x`, `1.25x`, `1.5x`, `2x`, and `3x` in one click. Adjacent monitors are repacked automatically to avoid overlaps or gaps, and the floating panel re-centers for the new logical resolution.
- **Per-monitor refresh rate presets:** Reads supported refresh rates for the active resolution from `umbriel outputs` and shows them as a 1-row button bar.
- **Unified internal and external brightness:** Reads laptop sysfs backlight (`/sys/class/backlight/*`) directly, and controls external displays via per-bus `ddcutil` (`--bus <N>`) with write coalescing so dragging the slider does not flood the I2C bus.
- **Drag-and-drop layout:** Arrange displays left, right, above, below, or swap them. Directional drop zones ignore redundant no-op drops and lift the dragged card while moving.
- **Extend / Mirror mode:** Switch between Extend and Mirror (`wl-mirror`) with an adaptive `Source → Mirrored` preview where clicking a target display switches the mirror source. During Mirror mode, target displays are isolated at runtime so the pointer and focus stay locked on the source display.
- **Event-driven live updates:** Subscribes to Umbriel's `outputs` stream only while the panel is open (0% CPU when idle, no polling), auto-selects the monitor where the panel is opened, and follows Noctalia's active theme and `shell.corner_radius_scale`.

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
default_pinned = true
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
  - `umbriel config set/unset output.<target>.position`, `umbriel msg workspace-switch`, `umbriel config set/unset input.cursor.follows_focus`, `umbriel msg output-focus-next` — isolates mirrored target displays and keeps focus/cursor on the source output while Mirror mode is active (runtime-only, never edits `config.toml`).
  - `pgrep -ax wl-mirror`, `pkill -x wl-mirror`, `wl-mirror --fullscreen-output <target> <source>` — manages Mirror/Extend mode.
  - `sh -c "sleep 0.15 && noctalia msg panel-close ... && noctalia msg panel-open ..."` — re-centers the floating panel after scale or layout changes.
- **No network access:** The plugin makes zero network requests.
- **Mirror mode limitation:** Because Umbriel does not natively clone outputs, Mirror mode uses a fullscreen `wl-mirror` window on the target display and resets to Extend after reboot.
