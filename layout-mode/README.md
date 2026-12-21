# Layout Mode

A bar widget that shows the layout of the focused Umbriel workspace (Scrolling, Master, Floating or Dwindle) and
switches it with a click.

## Plugin

| Field | Value |
| --- | --- |
| ID | `jgarza/layout-mode` |
| Entries | Bar widget: `widget` |

## Requirements

- The Umbriel compositor (`umbriel`), with the `umbriel` command on `PATH`.

## Usage

Add the **Layout Mode** widget (`jgarza/layout-mode:widget`) to a bar section in Settings. It works on horizontal and
vertical bars.

- **Single icon view:** the widget shows the current layout. Click it to cycle Scrolling → Master → Floating, the same
  as Umbriel's `workspace-set-layout toggle scrolling master stacking`.
- **All icons view:** the widget shows every layout and highlights the active one. Click an icon to switch straight to
  that layout.

The widget follows the focused workspace live, so it also updates when the layout is changed by a keybind or another
tool.

| Layout | Icon | In the cycle |
| --- | --- | --- |
| Scrolling | `layout-columns` | Yes |
| Master | `layout-sidebar-right` | Yes |
| Floating (`stacking`) | `squares` | Yes |
| Dwindle | `layout-grid` | No, shown only while it is active |

### Screenshots

Shown on a vertical bar, with Scrolling as the active layout.

| | Minimal | Pill | Chips | Indicator |
| --- | :---: | :---: | :---: | :---: |
| **All icons** | ![All icons, minimal](screenshots/all-minimal.png) | ![All icons, pill](screenshots/all-pill.png) | ![All icons, chips](screenshots/all-chips.png) | ![All icons, indicator](screenshots/all-indicator.png) |
| **Single icon** | ![Single icon, minimal](screenshots/single-minimal.png) | ![Single icon, pill](screenshots/single-pill.png) | ![Single icon, chips](screenshots/single-chips.png) | ![Single icon, indicator](screenshots/single-indicator.png) |

## Settings

| Setting | Type | Default | Description |
| --- | --- | --- | --- |
| `view` | `select` | `single` | `single` shows one icon for the current layout; click it to cycle. `all` shows every layout icon; click one to switch to it. |
| `style` | `select` | `minimal` | How the icons are drawn. `minimal`: plain icons, the active one larger and in the accent color. `pill`: a rounded track with the active layout in a filled pill. `chips`: each icon in its own tile, the active tile filled. `indicator`: equal icons, with a small accent bar beside (vertical bar) or under (horizontal bar) the active one. |

Setting changes show up within about 3 seconds.

## Notes

The widget runs these `umbriel` commands and nothing else. It makes no network calls and writes no files.

- `umbriel subscribe workspaces`: a long-running stream for live updates.
- `umbriel workspaces`: a one-shot query at startup, after each click, and every 3 seconds as a fallback.
- `umbriel msg workspace-set-layout <layout>` or `umbriel msg workspace-set-layout toggle scrolling master stacking`:
  run only when you click the widget.
