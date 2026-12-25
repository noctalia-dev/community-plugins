# Niri Touchpad

Turn the touchpad on or off and change its niri input settings from a control-center tile and a small panel. niri
has no command to disable a touchpad at runtime, so the plugin edits the `touchpad { }` block of your niri config and
lets niri hot-reload it. Developed and used daily on Solus OS with niri.

## Plugin

| Field | Value |
| --- | --- |
| ID | `mountaindave27/niri-touchpad` |
| Entries | Shortcut: `toggle`; panel: `panel`; service: `service` |

## Requirements

- `niri` on `PATH` (the plugin runs `niri validate` before every change).
- A `touchpad { }` block inside `input { }` of your niri config, with the braces on separate lines. niri's default
  config already has one. If yours does not, add an empty block:

  ```kdl
  input {
      touchpad {
      }
  }
  ```

## Usage

**Control-center tile.** Open Settings → Control Center → Shortcuts and add **Touchpad**. The tile is highlighted while
the touchpad is enabled.

- Click: open the settings panel.
- Right click: turn the touchpad off or on.

**Panel.** Switches for these niri options:

| Switch | niri option |
| --- | --- |
| Touchpad enabled | `off` (inverted) |
| Disable when a mouse is connected | `disabled-on-external-mouse` |
| Tap to click | `tap` |
| Natural scrolling | `natural-scroll` |
| Disable while typing | `dwt` |
| Middle click with two buttons | `middle-emulation` |
| Left-handed | `left-handed` |

and a **Pointer speed** slider (`accel-speed`, -100 % to +100 %) with a **Reset** button that returns to niri's
default. Open the panel from the tile or directly:

```sh
noctalia msg panel-toggle mountaindave27/niri-touchpad:panel
```

**Keybind.** Many laptops have no working touchpad key under niri. Bind one in your niri config, for example:

```kdl
binds {
    Mod+F9 { spawn "noctalia" "msg" "plugin" "mountaindave27/niri-touchpad:service" "all" "toggle"; }
}
```

## IPC

```sh
noctalia msg plugin mountaindave27/niri-touchpad:service all toggle    # turn the touchpad off or on
noctalia msg plugin mountaindave27/niri-touchpad:service all enable
noctalia msg plugin mountaindave27/niri-touchpad:service all disable
noctalia msg plugin mountaindave27/niri-touchpad:service all refresh   # re-read the config and update the tile
```

`toggle`, `enable` and the tile's right click turn the touchpad on even while **Disable when a mouse is connected** is
set and a mouse is plugged in: the plugin comments that option out and puts it back the next time you turn the
touchpad off. The panel shows the option as paused meanwhile.

## Notes

- **What is edited:** one line per change inside the `touchpad { }` block, in the main niri config or in the first file
  it includes that has the block. Options are switched by commenting them out (`// tap`) or uncommenting them, the
  style niri's default config uses. Other lines, comments and trailing comments are left untouched. Comments that only
  start with an option name (`// tap to click is nice`) are not treated as options.
- **Safety:** every change to the main config is first written to a hidden file next to it
  (`.niri-touchpad-check.kdl`, removed right after) and checked with `niri validate`. Only a config niri accepts is
  written, and only if the file was not changed by something else in the meantime. Changes to an included file are
  validated through the main config and undone if niri rejects them.
- **Backup:** the first time the plugin changes a config file, it keeps a copy of the original as `<file>.orig` in the
  plugin data directory. It is never overwritten.
- **Files written:** the niri config file above, the temporary check file (a leftover one is removed when the service
  starts), the backup, and a small marker file `mouse-rule-suspended` in the plugin data directory.
- **Processes:** only `niri validate -c <file>`, once per change. There is no network access.
- **No background work:** nothing polls. The service only reacts to requests from the tile, the panel and IPC. Because
  of that, the tile does not update by itself when you plug a mouse in or out; it catches up on the next action or
  with `refresh`.
- **Mouse detection** reads `/proc/bus/input/devices` and counts USB and Bluetooth devices that have a mouse handler
  and report relative motion. Tablets and touchscreens are not counted. Some keyboards, receivers and virtual pointer
  devices also report a mouse; niri itself decides when `disabled-on-external-mouse` applies, this check only affects
  the tile state and the manual toggle.
- **Config path** follows niri: `$NIRI_CONFIG`, then `$XDG_CONFIG_HOME/niri/config.kdl`, then
  `~/.config/niri/config.kdl`. Includes are followed one level deep.
- **Not supported** (the plugin reports an error and changes nothing): a `touchpad { … }` block written on one line, and
  several options on one line.
