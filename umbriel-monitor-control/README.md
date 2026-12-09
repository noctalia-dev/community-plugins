# Umbriel Monitor Control

Place and tune your monitors from the Noctalia bar: drag displays around an
arrangement map and let them snap together, and change a monitor's
resolution, refresh rate, scale, rotation and brightness. Every layout change is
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

The panel shows **one monitor at a time**, starting with the focused one. Its
header names the monitor - "Built-in Display" for a laptop panel, else its
model - with its live mode and pixel density (`2560×1440 · 144 Hz · 93 ppi`;
the density is left out when the EDID size cannot be trusted). On the right,
one small display icon per output (disabled ones included) switches between
them: the shown one in the accent colour, a laptop icon for a built-in panel.

Below come the selected monitor's settings. Every setting is one line - an icon (named in its
tooltip), its slider or buttons, and the value it stands at. Resolution,
refresh rate and scale show only when there is more than one to pick from
(the header already shows the mode):

- **Brightness**: a slider, applied when you let go (or per wheel / arrow-key
  step). It goes through the shell's own `noctalia msg brightness-set`, so
  Noctalia's backlight/DDC handling and its brightness floor apply. Monitors
  whose level cannot be read or set leave the section out.
- **Resolution and refresh rate**: two stepped sliders - smallest size and
  slowest rate on the left. The sizes are the obvious ones: the display's
  native size and the others with the same shape down to 1080p (at most five,
  so legacy 640×480-style modes and stretched shapes stay out; the current
  size always shows). Rates are one per whole number (59.94 and 60 are one
  step) from 60 Hz up. The row shows the exact size; hovering it gives the short name (`1440p`). Moving them
  only drafts a mode (the value turns highlighted); a "Switch to ...?" line
  then offers **Apply** or going back to the current mode, so sliding through
  sizes never re-modes a live display. Changing the size keeps the refresh
  rate you picked when the new size offers it.
- **Scale**: 1×, 1.25×, 1.5×, 2× and 3×, limited to the ones that leave the
  screen at least 720 logical pixels on its short side - a 1080p panel stops
  at 1.5×, 1440p at 2×, 4K goes to 3× - plus the live scale when it is
  something else. A press applies it.
- **Rotation**: four buttons - 0°, 90°, 180°, 270° - and a mirror toggle,
  which together cover Umbriel's eight transforms. A press applies at once,
  since which variant is right is only visible on screen, and the highlighted
  buttons always show the transform the compositor is actually using.

**Layout.** With two or more displays on, a map at the bottom draws every enabled output where the
compositor has it, at its real relative size (mode / scale, rotated). Click a
monitor to select it. Drag one to move it: while you drag, a highlighted
outline shows where it will land - flush against a side of another monitor,
lined up with that monitor's start, centre or end edge, never overlapping and
never leaving a gap. The outline jumps to the snap spot nearest the pointer;
let go and the monitor lands exactly there, is written to the config and
reloaded right away. The map keeps its scale while the panel is open, and
leaves room around the arrangement for every snap spot.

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
  the sliders only ever offer something the monitor can do. Umbriel falls
  back to the preferred mode if a saved mode cannot be applied later.
- Scale is written as `scale` (a float, 0.25 to 4.0, Umbriel's range); a
  value outside it is refused before the file is touched.
- Rotation is written as `transform` in the output's section, limited to
  Umbriel's vocabulary (`normal`, `90`, `180`, `270`, `flipped`, `flipped-90`,
  `flipped-180`, `flipped-270`); anything else is refused before the file is
  touched. A 90°/270° transform (flipped or not) swaps the output's logical
  width and height, which is the space the arrangement map works in.
- Placement uses logical layout coordinates (mode size divided by scale),
  matching Umbriel's own `position` semantics.
- Dragging needs a pointer. A drag only offers edge-to-edge snap spots; any
  other offset has to be set in the Umbriel config by hand.
- Requires Noctalia v5.5.0 or newer (`plugin_api = 52`, for the paint-only
  transforms the snap markers are layered with).
- Known limitation: `[output.*]` headers with the quoted monitor-name form are
  matched case-insensitively like Umbriel, but the plugin writes sections keyed
  by connector name (the `umbriel outputs` `name` field).
