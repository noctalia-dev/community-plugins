# Umbriel Monitor Control

Place and tune your monitors from the Noctalia bar: drag displays around an
arrangement map and let them snap together, and change a monitor's
resolution, refresh rate, rotation and brightness. Every layout change is
written into the Umbriel config file (validated before it lands, restored if
invalid) and reloaded live, so settings persist across reboots. The same panel is one click
away from the control center, through the plugin's `display` tile.

**Umbriel only.** This plugin drives the Umbriel compositor through its CLI and
its config file; it does nothing under niri, Hyprland, Sway or any other
compositor, and hides its widget outside an Umbriel session.

## Plugin

| Field | Value |
| --- | --- |
| ID | `muhammadessam/umbriel-monitor-control` |
| Entries | Bar widget: `monitor`; shortcut: `display`; panel: `panel`; service: `service` |

## Requirements

- An **Umbriel** session (the `umbriel` CLI and its IPC socket must be present;
  the plugin hides its widget outside Umbriel).
- `[output.*]` sections are managed in the file at the `config_path` setting
  (default `~/.config/umbriel/config.toml`).
- Optional, for the brightness of external monitors: `ddcutil` (DDC/CI), with
  Noctalia's own DDC support on (`[brightness] enable_ddcutil = true`). Laptop
  panels use the kernel backlight and need nothing extra.

## Usage

Add the `monitor` widget to the bar: it shows the refresh rate of the output
it sits on; click opens the panel. Or open the panel directly:

```sh
noctalia msg panel-toggle muhammadessam/umbriel-monitor-control:panel
```

The control center can carry a way into the same panel: add the `display` tile
in **Settings → Control Center → Shortcuts**. It is the display glyph captioned
with the focused output's resolution and opens the panel when clicked.

The panel opens with an **arrangement map**: every enabled output drawn as a
rectangle where the compositor actually has it, scaled to keep its real
proportions. An output placed above another draws above it, side-by-side
displays draw in one row.

**Drag and snap.** Drag a monitor on the map to move it. While you drag, a
highlighted outline shows where it will land: flush against a side of another
monitor, lined up with that monitor's start, centre or end edge, never
overlapping and never leaving a gap. The outline jumps to the snap spot
nearest the pointer; let go and the monitor lands exactly there, is written
to the config and reloaded right away. The map keeps its scale while the panel
is open, and leaves room around the arrangement for every snap spot.

**One monitor at a time.** Below the map, a row of chips lists every output
(disabled ones included); click a chip, or click a monitor on the map, to
select it. Only the selected monitor's settings are shown. The panel opens on
the focused output, and the selected monitor is outlined on the map.

The selected monitor's card has three rows:

- **Mode**: a resolution dropdown, a refresh-rate dropdown and an Apply button.
- **Brightness**: a slider with the current level, applied when you let go
  (or per wheel / arrow-key step). It goes through the shell's own
  `noctalia msg brightness-set`, so Noctalia's backlight/DDC handling and its
  brightness floor apply. Monitors whose level cannot be read say so instead.
- **Rotation and position**: the rotation dropdown lists Umbriel's eight
  transforms - 0°, 90°, 180°, 270°, and the same four flipped - and applies on
  the pick, since which variant is right is only visible on screen; it always
  shows the transform the compositor is actually using. Next to it, the two
  position fields take the coordinates by hand — logical pixels, `x` then `y`
  (`mode size / scale`; negative `y` is above the origin). Enter in either box
  or the crosshair button applies them, and a drag on the map updates them to
  wherever the monitor snapped.

## Settings

| Setting | Type | Default | Description |
| --- | --- | --- | --- |
| `config_path` | `string` | `~/.config/umbriel/config.toml` | Umbriel config file the plugin patches. |
| `auto_reload` | `bool` | `true` | Reload the compositor after writing; off = persist-only. |
| `show_text` | `bool` | `true` | Bar widget shows the refresh rate next to the glyph. |
| `glyph` | `glyph` | `device-desktop` | Bar widget icon. |

## IPC

```sh
noctalia msg panel-toggle muhammadessam/umbriel-monitor-control:panel
```

## Notes

- **Files written**: the configured Umbriel config (patched `[output.*]`
  sections only; comments and other keys are preserved) and a rolling backup
  `config.toml.bak` in the plugin's data dir, used to restore if a patched file
  fails `umbriel config validate` or for the revert request.
- **Commands spawned**: `umbriel outputs --json` (inventory),
  `umbriel config validate -c <file>` (pre-reload gate),
  `umbriel msg config-reload` (live apply),
  `noctalia msg brightness-set <connector> <n>%` (brightness), and a small
  `sh` reader for the current brightness of the selected monitor: the sysfs
  backlight whose device is that connector, else `ddcutil detect --terse` +
  `ddcutil getvcp 10 --bus <n> --brief`. Brightness is never written to the
  Umbriel config. No network access.
- Resolution/refresh options come from the modes the display advertises, so
  the dropdowns only ever offer something the monitor can do. Umbriel falls
  back to the preferred mode if a saved mode cannot be applied later.
- Rotation is written as `transform` in the output's section, limited to
  Umbriel's vocabulary (`normal`, `90`, `180`, `270`, `flipped`, `flipped-90`,
  `flipped-180`, `flipped-270`); anything else is refused before the file is
  touched. A 90°/270° transform (flipped or not) swaps the output's logical
  width and height, which is the space the arrangement map and the position
  fields work in.
- Placement uses logical layout coordinates (mode size divided by scale),
  matching Umbriel's own `position` semantics.
- Dragging needs a pointer; without one, use the Position fields. A drag only
  offers edge-to-edge snap spots - for any other offset, type it into the
  Position fields.
- Requires Noctalia v5.5.0 or newer (`plugin_api = 52`, for the paint-only
  transforms the snap markers are layered with).
- Known limitation: `[output.*]` headers with the quoted monitor-name form are
  matched case-insensitively like Umbriel, but the plugin writes sections keyed
  by connector name (the `umbriel outputs` `name` field).
