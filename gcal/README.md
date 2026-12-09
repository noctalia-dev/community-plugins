# Calendar

A calendar plugin for [Noctalia](https://noctalia.dev) with a fully customizable JSON layout. One JSON document describes the UI, and the same layout can be used by the desktop widget, the panel and the bar widget.

The plugin reads the merged read-only calendar view exposed by `noctalia.calendarEvents()`. It does not perform OAuth, does not store tokens, and does not call calendar provider APIs directly. Any calendar account configured in Noctalia under **Settings -> Calendar** works (Google, CalDAV, ICS, vdir and others).

## Features

- Month grid with navigation, selected day, event markers and optional week numbers
- Agenda for the selected day, week, month, a date range, or upcoming events
- Ready-made presets: **Month + day**, **Next 7 days**, **Upcoming agenda** and **Minimal**
- Custom layout from a JSON file or inline JSON
- Declarative nodes: columns, rows, scroll, labels, icons, boxes, buttons, images, separators, spacers, month grid and agenda
- Placeholders such as `{{today.date}}`, `{{next.title}}`, `{{event.timeRange}}` and `{{day.events}}`
- Colors follow the Noctalia theme (palette names, `#RRGGBB` or `#RRGGBBAA`) and can be overridden per entry
- Bar widget with configurable format, tooltip with upcoming events and click to open the panel
- Floating panel with content height, keyboard navigation (`Left`, `Right`, `T`) and click on an event to open its link
- Calendar filters with wildcards (`Work`, `*family*`), hide-past option and all-day visibility control

## Requirements

- Noctalia **v5.6.0 or newer** (plugin API 43; requires `noctalia.calendarEvents()` and content-height panels)
- At least one calendar account configured in Noctalia under **Settings -> Calendar -> Accounts**

For Google accounts, Noctalia handles the OAuth flow and stores the refresh token in the system Secret Service (GNOME Keyring, KWallet, KeePassXC, etc.). No Google Cloud project or client secret is needed in the plugin.

## Installation

```bash
git clone git@github.com:pietrohansel/noctalia-google-calendar.git \
  ~/.local/share/noctalia/plugins/gcal
noctalia msg plugins enable pietro/gcal
```

You can also enable it in **Settings -> Plugins -> Calendar**.

## Connecting calendars

Noctalia manages calendar integrations.

1. Open **Settings -> Calendar** and enable the service.
2. Under **Accounts**, choose **Add account** and select the provider (Google, CalDAV, etc.).
3. Complete the provider connection and wait for the first sync.

While the first sync has not finished, the widget shows "Waiting for calendar sync..." instead of an empty state.

To choose which calendars are visible, edit the account calendar list in Noctalia settings, or use the plugin filters `include_calendars` and `exclude_calendars` (wildcards supported, for example `*family*`).

## Entries

| Entry | Kind | Description |
| --- | --- | --- |
| `calendar_desktop` | Desktop widget | Renders the selected layout preset or a custom layout document. |
| `calendar_panel` | Panel | Floating panel with month navigation, day selection and agenda. |
| `agenda_bar` | Bar widget | Compact next-event label with tooltip and panel toggle on click. |

## IPC / commands

Open or close the panel:

```bash
noctalia msg panel-toggle pietro/gcal:calendar_panel
```

## Desktop widget

Add it from the UI (**Settings -> Desktop -> Enable editor -> Add widget**) or declare it in `~/.config/noctalia/config.toml`:

```toml
[desktop_widgets]
enabled = true
widget_order = ["gcal_calendar"]

[desktop_widgets.widget.gcal_calendar]
type = "pietro/gcal:calendar_desktop"
output = "DP-1"
cx = 960.0
cy = 540.0
box_width = 0.0
box_height = 0.0

[desktop_widgets.widget.gcal_calendar.settings]
layout_preset = "month" # month | week | agenda | minimal | custom
```

`widget_order` is authoritative when present: include the widget id in the list.

## Bar widget

```toml
[widget.gcal]
type = "pietro/gcal:agenda_bar"
bar_format = "{time} {title}"
bar_glyph = "calendar-event"
bar_show_glyph = true
bar_hide_when_empty = false
bar_max_length = 48
bar_tooltip_count = 3
```

Then add `"gcal"` to the `left`, `center` or `right` list of your bar.

## Layout customization

The layout is controlled by:

- `layout_preset`: `month`, `week`, `agenda`, `minimal` or `custom`
- `layout_file`: path to a JSON file (absolute, `~/...`, or relative to the plugin directory)
- `layout_json`: inline JSON (used when `layout_preset = "custom"` and no file is set)

See [docs/LAYOUT.md](docs/LAYOUT.md) for the node reference and [docs/examples/dashboard.json](docs/examples/dashboard.json) for a complete example.

## Settings

Common settings (plugin level):

- `refresh_seconds` - UI refresh interval
- `week_start` - `monday`, `sunday` or `saturday`
- `time_format` - `system`, `24h` or `12h`
- `date_format` - custom date format (Lua `os.date` pattern)
- `max_events` - maximum events shown by agenda nodes
- `days_ahead` - look-ahead window for upcoming events
- `include_calendars` / `exclude_calendars` - calendar name/id filters (wildcards supported)
- `hide_past` - hide past events
- `show_all_day` - show all-day events
- color overrides (`color_accent`, `color_text`, `color_muted`, `color_surface`, `color_border`, `color_event`)

Desktop widget settings also include `layout_preset`, `layout_file`, `layout_json` and `month_numbers` (`none`, `week`, `day_of_year`).
Panel settings include `layout_preset`, `layout_file` and `layout_json`.
Bar widget settings include `bar_format`, `bar_show_glyph`, `bar_glyph`, `bar_hide_when_empty`, `bar_max_length` and `bar_tooltip_count`.

## External dependencies

None required.

Optional system commands used only when opening an event link from the calendar:

- `xdg-open` (preferred) or `gio open` (fallback)

Only `http(s)` and `mailto` links are accepted. No commands are spawned for normal rendering or syncing.

## Privacy

- No OAuth in the plugin
- No tokens stored by the plugin
- No direct calls to Google/CalDAV APIs from the plugin
- Event links are opened locally with `xdg-open`/`gio open` only when clicked

## License

MIT
