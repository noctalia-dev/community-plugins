# Layout Workspaces

Workspace indicator for Noctalia: plain workspace numbers, with the active
workspace drawn as the current layout glyph instead of its number.

Inspired by [Omarchy](https://omarchy.org/)'s top bar, which shows workspace
numbers and the active layout the same way. This plugin is an independent
implementation for Noctalia and is not affiliated with Omarchy.

![Layout Workspaces in the bar](screenshots/bar.webp)

## Plugin

| Field | Value |
| --- | --- |
| ID | `crian/layout-workspaces` |
| Version | `1.0.0` |
| Entries | Bar widget: `workspaces` |
| Plugin API | 54 |

## Requirements

- Noctalia 5.6.0 or newer (plugin API 54).
- Hyprland 0.57.2 or newer with `hyprctl` on `PATH`, or Umbriel 0.1.0 or
  newer with `umbriel` on `PATH`. The widget detects the running compositor
  and uses its workspace and monitor queries.
- Clicking a workspace on Hyprland uses the Lua dispatcher (`hl.dsp.focus`),
  which older versions do not provide.
- No additional tools.

## Install

Install **Layout Workspaces** from the Noctalia plugin store, then add the
widget `crian/layout-workspaces:workspaces` to a bar lane.

## Usage

- Left click a workspace label to switch to it.
- Middle click the widget to open its plugin settings.
- Hover a workspace to see its number or name and, when known, its layout.
- Scroll up or down to step through the existing workspaces; the list wraps
  around at both ends.

## Settings

The settings live on the plugin level and are available under
Settings → Plugins → Layout Workspaces.

| Setting | Default | Description |
| --- | --- | --- |
| `slots` | `5` | Minimum number of workspaces. On Hyprland, empty slots are shown up to this count; the fill extends to the highest existing workspace number, and slots owned by another monitor are left out. On Umbriel, the bar output's `min_workspaces` is set to this value; a fixed workspace inventory is left unchanged. |
| `gap` | `4` | Gap between workspace slots in pixels. |
| `persistent_workspaces` | `false` | Hyprland, single monitor: keep workspaces `1..slots` alive even when empty, using persistent workspace rules. Ignored on Umbriel and with multiple outputs. |
| `focused_output_only` | `false` | Only highlight the active workspace on the focused monitor; other monitors show it in the occupied color. |
| `label_source` | `id` | Show the workspace number (`id`) or its name (`name`). |
| `max_label_chars` | `2` | Truncate long non-numeric workspace names. Numeric labels are never truncated. |
| `color_active` | `primary` | Color role of the active workspace glyph. |
| `color_occupied` | `on_surface` | Color role of workspaces that contain windows. |
| `color_empty` | `on_surface` | Color role of empty workspace slots (drawn at 55% opacity). |
| `urgent_color` | `error` | Color role for workspaces that request attention. |

Example override:

```toml
[plugin_settings."crian/layout-workspaces"]
gap = 5
```

## Layout glyphs

| Layout | Glyph |
| --- | --- |
| `dwindle` | `binary-tree` |
| `master` | `layout-sidebar` |
| `monocle` | `square` |
| `scrolling` | `columns-3` |
| `stacking` | `app-window` |

## How it works

The widget subscribes to the compositor's workspace event stream, so workspace
changes appear immediately. A lightweight fallback remains while the stream is
active: Hyprland re-checks the active layout with a single `hyprctl -j
workspaces` every 250 ms, Umbriel polls every 10 s. Without an event stream it
polls once per second. Every slot has a fixed width, so switching between a
number and the wider layout glyph does not move the rest of the bar. On
Hyprland, `slots` fills in empty low-numbered slots up to the configured count;
if a higher workspace number exists, the fill extends to it and all existing
workspaces are appended. Under Umbriel, `slots` is applied to the bar output
as a runtime `min_workspaces` override whenever the plugin loads or the setting
changes, so the dynamic inventory contains at least that many workspaces;
existing workspaces beyond it are shown as-is. A fixed `workspaces` inventory
is left unchanged. Clicking a workspace focuses it, and a new one appears once
the trailing empty workspace receives a window.

## Notes

- Workspaces are scoped to the monitor hosting the bar. `focused_output_only`
  controls whether non-focused monitors still highlight their active workspace.
- Empty slots owned by another monitor are not drawn, so a bar never shows a
  workspace that lives elsewhere. Unclaimed slots can still be created from
  either monitor.
- `persistent_workspaces` is single-monitor only because Hyprland workspace IDs
  are global. The widget remembers the IDs it made persistent and releases them
  when the setting is turned off or `slots` is reduced.
- Umbriel reports named workspaces; set `label_source = "name"` to show them.
- Urgent workspaces use `urgent_color`. Umbriel reports urgency in its
  workspace query; Hyprland reports it through its event stream, and the plugin
  maps the urgent window back to its workspace.
- Hyprland never reports `stacking`; Umbriel never reports `monocle`. Unknown
  layouts fall back to `square`.

## License

MIT
