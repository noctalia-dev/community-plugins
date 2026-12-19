# Display Profiles

Remembers a monitor layout for every set of connected monitors and restores it
automatically on hotplug, lid open/close and login, so docking at home, at the
office or using the laptop alone each gets its own layout back. Monitors it has
never seen get their native resolution at the highest refresh rate and a scale
computed from their physical pixel density.

## Plugin

| Field | Value |
| --- | --- |
| ID | `tiehung23/display-profiles` |
| Entries | Bar widget: `bar`; panel: `panel`; service: `profiles` |

## Requirements

- `niri`: the plugin reads outputs and changes them with `niri msg outputs` and
  `niri msg output ...`, so niri must be the running compositor and `niri` must
  be on `PATH`. Other compositors are not supported.

## Usage

Enable the plugin, then add the `bar` widget to a bar in Settings → Bar. The
widget shows the refresh rate and scale of the monitor that bar is on; its
tooltip lists every connected monitor.

- **Left click** the widget to open the panel.
- **Right click** the widget to re-apply the profile to every monitor.

The panel can also be toggled from a keybind or script:

```sh
noctalia msg panel-toggle tiehung23/display-profiles:panel
```

In the panel, each connected monitor has a resolution, refresh rate and scale
picker and these buttons:

| Button | What it does |
| --- | --- |
| **Apply** | Change the monitor now, until the set of monitors changes or the next login. |
| **Save** | Apply, then save the whole layout for the current set of monitors. |
| **Auto** | Drop this monitor from the saved layout so it goes back to automatic defaults. |
| **On/off** | Turn the screen on or off. The last screen that is on cannot be turned off. |

At the bottom of the panel:

| Button | What it does |
| --- | --- |
| **Save setup** | Save the layout exactly as it is now: on/off, mode, scale, rotation and position of every monitor. |
| **Forget** | Forget the saved layout for the current set of monitors. |

### What happens when monitors change

A set of monitors (a "setup") is identified by every monitor's make, model and
serial, so the same monitors on different ports still match.

- **Saved setup**: the saved layout is re-applied (on/off, mode, scale,
  transform and position of every monitor). Screens are turned on first; the
  ones the layout keeps off are only turned off once another screen is
  confirmed to be on, so a screen that fails to turn on never leaves you with
  every screen dark.
- **New setup**: every screen is turned on with automatic positioning, and each
  monitor gets, in order of priority, the mode and scale from a matching rule,
  or its native resolution at the highest refresh rate and a DPI-based scale.
  At login or a shell restart, screens that are already on keep the position
  niri gave them; only screens turned on are positioned automatically.
- **Always**: if the laptop panel (`eDP`, `LVDS` or `DSI`) is the only
  connected output, or no screen is on at all, the laptop panel is turned on.

The DPI-based scale is `pixels-per-inch / target PPI`, rounded to 0.25 and
clamped to 1–3. A 27" 2560×1440 monitor (about 109 PPI) gets scale 1; a 14"
2880×1800 laptop panel (about 243 PPI) gets scale 1.75. Monitors that report no
usable physical size, as many TVs and projectors do, keep their current scale.

## Settings

| Setting | Type | Default | Description |
| --- | --- | --- | --- |
| `auto_refresh` | `bool` | `true` | Use the native resolution at its highest refresh rate for new setups. |
| `auto_scale` | `bool` | `true` | Pick a scale from the monitor's pixel density, rounded to 0.25. |
| `external_ppi` | `int` | `110` | Pixel density, in pixels per inch, that maps to scale 1.0 on external monitors (70–250). |
| `internal_ppi` | `int` | `140` | Pixel density, in pixels per inch, that maps to scale 1.0 on the laptop panel (70–300). |
| `rules` | `string_list` | empty | Per-monitor overrides for new setups, see below. |
| `notify` | `bool` | `true` | Show a notification when a profile or saved layout is applied. |

Bar widget settings:

| Setting | Type | Default | Description |
| --- | --- | --- | --- |
| `glyph` | `glyph` | `device-desktop` | Icon shown in the bar. |
| `show_text` | `bool` | `true` | Show the refresh rate and scale next to the icon. Off shows the icon only. |

### Rules

One rule per line: `<match> = [WxH][@Hz] [xScale]`. Every part on the right is
optional. `<match>` is a connector name or a case-insensitive substring of the
monitor's `make model serial`.

```
HDMI-A-1   = @144 x1.25         # connector: 144 Hz, scale 1.25
Q27G42ZE   = 2560x1440@144 x1   # model: exact mode and scale
eDP-1      = x1.5               # scale only
```

Rules shape the defaults for new setups only; a saved layout always wins.

## IPC

The `profiles` service accepts these events:

```sh
noctalia msg plugin tiehung23/display-profiles:profiles all apply     # re-apply mode and scale to every output
noctalia msg plugin tiehung23/display-profiles:profiles all restore   # re-apply this setup's saved layout, or the defaults
noctalia msg plugin tiehung23/display-profiles:profiles all save      # save the current layout for this setup
noctalia msg plugin tiehung23/display-profiles:profiles all forget    # forget this setup's saved layout
noctalia msg plugin tiehung23/display-profiles:profiles all status    # show a notification with the outputs and setup key
```

## Notes

- **Processes**: runs `niri msg --json outputs` when outputs change (plus a
  15-second fallback poll) and `niri msg output <connector> ...` to change
  mode, scale, transform, position and on/off. While restoring a saved layout
  it runs `sleep 1` after each scale change, so niri and the shell are not hit
  with back-to-back scale changes. The `status` event also runs
  `niri msg outputs` for its notification text.
- **Files**: saved layouts are written to
  `~/.config/noctalia/display-setups.json`. Delete it to start over.
- **Network**: none.
- **Runtime only**: changes go through `niri msg`; niri's `config.kdl` is never
  modified. If `config.kdl` also sets output modes, niri applies it first and
  this plugin overrides it afterwards, so keep one source of truth to avoid
  flicker.
- Scale changes are rate-limited to one every 2 seconds, because rapid
  back-to-back scale changes can crash niri or the shell.
- Log lines are prefixed with `display-profiles:`.
