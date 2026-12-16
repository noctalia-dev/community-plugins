# Workspace Slices

A scrolling-layout workspace minimap for **Noctalia v5** on **Umbriel** and **niri**. Every workspace on the current monitor renders as a viewport-aligned horizontal row so you can see where columns sit inside and outside your viewport at a glance, with optional app icons directly inside each column tile or alongside each slice.

![Workspace Slices showing pill-shaped column tiles with app icons above an inactive workspace slice](screenshots/inside-tiles.png)

![Workspace Slices display modes: icons inside tiles on current or all workspaces, icons beside slices, and minimal slices](screenshots/modes.png)

## Plugin

| Field | Value |
| --- | --- |
| ID | `msereda07/workspace-slices` |
| Entries | Bar widget: `bar`; service: `service` |

## Requirements

- **Umbriel** or **niri** scrolling Wayland compositor.
- **Noctalia v5** (plugin API 54 or newer).
- On **niri**, the `niri` binary on `PATH` is used when clicking a workspace or window tile (`niri msg action`). On **Umbriel**, all state updates and focus actions use Noctalia's native compositor API with no external commands.

## Usage

Add **Workspace Slices** from **Settings → Bar → Add widget**, or declare it directly in your Noctalia configuration:

```toml
[widget.workspace_slices]
type = "msereda07/workspace-slices:bar"

[bar.default]
start = ["workspace_slices"]
```

- **Left-click a slice** to switch to that workspace.
- **Left-click a tile or app icon** to focus that window directly.
- **Scroll** over the widget to cycle to the previous or next workspace on the current monitor.

## Settings

Configure **Workspace Slices** from **Settings → Plugins → Workspace Slices** or under `[widget.workspace_slices]` in `config.toml`.

| Setting | Type | Default | Description |
| --- | --- | --- | --- |
| `app_icons` | `select` | `"active"` | Which workspaces expand to show app icons: `active` (current workspace), `all` (all workspaces), or `none` (slices only). |
| `icon_placement` | `select` | `"beside"` | Render app icons `inside` each column tile or `beside` the slice strip (shown when `app_icons` is not `none`). |
| `icon_size` | `int` | `14` | Target app icon size in pixels (`8`–`24`), automatically clamped to fit bar thickness and tile bounds. |
| `max_icons` | `int` | `6` | Maximum icons displayed per row or tile (`1`–`12`). Extra icons collapse into a `+N` badge in beside mode. |
| `group_icons` | `bool` | `false` | Show one icon per application on each workspace or column instead of one per window. |
| `dim_unfocused_icons` | `bool` | `true` | Lower opacity on icons belonging to unfocused windows. |
| `use_theme_colors` | `bool` | `true` | Automatically track the active Noctalia color palette (`primary`, `on_surface`, `error`). |
| `highlight_focused_column` | `bool` | `true` | Visually separate the focused column from other on-screen columns. |
| `active_color` | `color` | `"#86d6bf"` | Custom color for on-screen columns on the active workspace (when `use_theme_colors` is `false`). |
| `focused_color` | `color` | `"#a9cbe3"` | Custom accent color for the focused column (when `use_theme_colors` is `false`). |
| `offscreen_color` | `color` | `"#86d6bf"` | Custom base color for scrolled-out columns on the active workspace (when `use_theme_colors` is `false`). |
| `inactive_color` | `color` | `"#dee4e0"` | Custom base color for inactive workspace slices (when `use_theme_colors` is `false`). |
| `urgent_color` | `color` | `"#ffb4ab"` | Custom highlight color for urgent workspaces and windows (when `use_theme_colors` is `false`). |
| `offscreen_opacity` | `int` | `28` | Opacity percentage (`5`–`100`) for off-screen columns. |
| `inactive_opacity` | `int` | `65` | Opacity percentage (`10`–`100`) for inactive workspace slices. |
| `strip_width` | `int` | `64` | Horizontal width of the minimap strip in pixels (`36`–`240`). |
| `slice_thickness` | `int` | `3` | Height of compact slice bars in pixels (`2`–`8`). |
| `row_gap` | `int` | `2` | Vertical gap between workspace rows in pixels (`1`–`6`). |
| `column_gap` | `int` | `1` | Horizontal gap between column segments in pixels (`0`–`4`). |
| `corner_radius` | `int` | `4` | Corner radius in pixels (`0`–`20`) for slices and column tiles; automatically clamped to half the element's height and width. |
| `show_empty_workspaces` | `bool` | `false` | Keep workspaces without windows visible as a faint viewport-width slice. |
| `window_gap` | `int` | `10` | Matches niri `layout { gaps }` (`0`–`32` px) for accurate scrolling strip alignment (advanced). |

## Notes

- **Compositor integration**: A single shared background service (`service.luau`) subscribes to live compositor events via `noctalia.compositor.subscribe` across all bar widget instances. On Umbriel, workspace switching and window focusing call `noctalia.umbriel.action`; on niri, click actions run `niri msg action focus-workspace` and `niri msg action focus-window`.
- **Privacy & side effects**: No network calls, no files written to disk, and no background polling processes are spawned.
- **Multi-monitor & vertical bars**: Each bar instance automatically filters workspaces to its own output and adapts layout geometry for both horizontal and vertical bars.
