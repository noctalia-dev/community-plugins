# Google Calendar for Noctalia

A Google Calendar plugin for [Noctalia](https://noctalia.dev) with a **fully
customizable layout**: a JSON document describes every element of the interface,
and the same layout works in the desktop widget, the popup panel and the bar
widget.

![Calendar desktop widget](screenshot.png)

The plugin uses the Google account connected in **Settings → Calendar** inside
Noctalia itself. It does not perform OAuth, does not store tokens and never
touches credentials: it only reads the merged, read-only view exposed by
`noctalia.calendarEvents()`.

## Plugin

| Field | Value |
| --- | --- |
| ID | `pietro/gcal` |
| Entries | Desktop widget: `calendar_desktop`; panel: `calendar_panel`; bar widget: `agenda_bar` |

## Features

- Month grid with navigation, selected day, event dots and optional week numbers
- Agenda for the selected day, week, month, a period or the upcoming events
- Ready-made presets: **Month + day**, **Next 7 days**, **Upcoming agenda** and **Minimal**
- Custom layout from a JSON file or inline JSON
- Declarative node system: columns, rows, scrolling, labels, glyphs, boxes, buttons, images, separators, spacers, month grid and agenda
- Placeholders such as `{{today.date}}`, `{{next.title}}`, `{{event.timeRange}}` and `{{day.events}}`
- Colors follow the Noctalia theme (palette, `#RRGGBB` or `#RRGGBBAA`) or can be overridden per setting (accent, text, background, borders, cards and events)
- Bar widget with a configurable format, a tooltip with the next events and click-to-open panel
- Floating panel with content-sized height, keyboard navigation (`←`, `→`, `T`) and clickable event links
- Per-calendar filters with wildcards (`Work`, `*family*`), option to hide past events and to show/hide all-day events
- English and Brazilian Portuguese interface

## Requirements

- Noctalia **v5.5.0 or newer** (`plugin_api = 43`, required for `height = "content"` panels and for `noctalia.calendarEvents()`)
- A Google account connected in **Settings → Calendar → Accounts → Add account → Google**
- An unlocked Secret Service (GNOME Keyring, KWallet, KeePassXC…) at login, because Noctalia keeps the Google refresh token there

Google Calendar is authorized by Noctalia's OAuth broker (`api.noctalia.dev`)
with the `calendar.readonly` scope. You do not need to create a Google Cloud
project or provide a client secret.

The plugin declares no external dependencies: it does not shell out to any
command.

## Installation

From the Noctalia plugin store, search for **Google Calendar**.

To install from source, clone the repository into Noctalia's local plugins
directory:

```bash
git clone https://github.com/pietrohansel/noctalia-google-calendar.git \
  ~/.local/share/noctalia/plugins/gcal
noctalia msg plugins enable pietro/gcal
```

You can also enable it in **Settings → Plugins → Google Calendar**.

### Connect calendars

Noctalia manages the calendar integration (Google, CalDAV, ICS, etc.). To
connect a Google account:

1. Open **Settings → Calendar** and enable the service if it is not active yet.
2. Under **Accounts**, choose **Add account → Google**.
3. Give it a local id (for example `personal_google` or `work_google`) and press **Save and connect**.
4. Approve the Google consent screen in the browser.
5. Wait for the first sync. Until it finishes, the widget shows **“Waiting for Google Calendar sync…”** instead of pretending there are no events.

**Calendars from other services (CalDAV, ICS, etc.)**: Noctalia also supports
CalDAV, ICS and others. Accounts are configured in **Settings → Calendar →
Accounts** with the same **Add account** and **Save and connect** buttons. The
plugin receives all events merged automatically.

To choose which calendars to show, edit the account and adjust the
**Calendars** list in the sidebar. The `include_calendars` and
`exclude_calendars` filters also hide specific calendars via settings or a `*`
wildcard (for example `exclude_calendars = ["*family*"]`).

## Usage

### Desktop widget

Add it through the UI (**Settings → Desktop → Enable editor → Add widget**) or
declare it in `~/.local/state/noctalia/settings.toml` (the effective file;
`~/.config/noctalia/config.toml` is legacy):

```toml
[desktop_widgets]
enabled = true
widget_order = ["gcal_calendar"]

[desktop_widgets.widget.gcal_calendar]
type = "pietro/gcal:calendar_desktop"
output = "DP-1"          # connector name, description, model or serial
cx = 960.0
cy = 540.0
box_width = 0.0          # 0 = layout width
box_height = 0.0         # 0 = content height

[desktop_widgets.widget.gcal_calendar.settings]
layout_preset = "month"  # month | week | agenda | minimal | custom
```

`widget_order` is authoritative when present: include the widget id in the
list. If you already have other widgets, append `"gcal_calendar"` without
removing the existing ones.

### Panel

The panel opens from the bar widget, from a button in the layout, or from the
command line:

```sh
noctalia msg panel-toggle pietro/gcal:calendar_panel
```

It opens floating near the click, with height adjusted to its content. Inside
the panel:

- `←` / `→` change the month
- `T` goes back to today
- clicking a day updates the agenda
- clicking an event with a link opens it in the browser

### Bar widget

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

Then add `"gcal"` to the `left`, `center` or `right` list of your bar. Example:

```toml
[bar.default]
center = ["clock", "gcal"]
```

Click the widget to open the panel.

`bar_format` placeholders:

| Placeholder | Value |
| --- | --- |
| `{time}` | start time of the next event |
| `{time_range}` | full range (`09:30 - 10:15`) |
| `{title}` | next event title |
| `{calendar}` | calendar name |
| `{in}` | time until it starts (`in 2 h`, `in 15 min`) |
| `{count}` | number of upcoming events |
| `{date}` | current date in the configured format |

## Settings

### Plugin (shared by all entries)

| Key | Default | Description |
| --- | --- | --- |
| `refresh_seconds` | `60` | Refresh interval, in seconds (15–3600) |
| `week_start` | `monday` | First day of the week: `monday`, `sunday` or `saturday` |
| `time_format` | `system` | `system`, `24h` or `12h` |
| `date_format` | empty | strftime pattern for dates; empty uses the shell format |
| `max_events` | `8` | Default agenda limit (1–50) |
| `days_ahead` | `30` | How many days ahead to fetch upcoming events (1–365) |
| `include_calendars` | empty | Calendars to include; accepts `*`; empty includes all |
| `exclude_calendars` | empty | Calendars to exclude; accepts `*` |
| `hide_past` | `true` | Hide events that already ended |
| `show_all_day` | `true` | Show all-day events |
| `color_mode` | `theme` | `theme` uses the theme palette; `custom` unlocks the colors below |
| `accent_color` | empty | Accent: selected day, today, event dots and navigation |
| `text_color` | empty | Main text (days and titles) |
| `muted_color` | empty | Secondary text, days from other months and metadata |
| `border_color` | empty | Separators, outlines and widget border |
| `card_color` | empty | Event cards and inner surfaces |
| `event_color` | empty | Fallback for events without a calendar color |
| `background_color` | empty | Root surface background of the layout |

Color fields accept a hex value (`#rrggbb`) or a palette role such as
`primary`; leave them empty to keep the theme color.

### Desktop widget and panel

| Key | Default | Description |
| --- | --- | --- |
| `layout_preset` | `month` | `month`, `week`, `agenda`, `minimal` or `custom` |
| `layout_file` | empty | Path to a JSON layout document |
| `layout_json` | empty | Inline JSON document; wins over the file and the preset |

### Bar widget

| Key | Default | Description |
| --- | --- | --- |
| `bar_format` | `{time} {title}` | Bar text using the placeholders above |
| `bar_glyph` | `calendar-event` | Tabler/Nerd-Font icon |
| `bar_show_glyph` | `true` | Show the icon |
| `bar_hide_when_empty` | `false` | Hide the widget when there are no upcoming events |
| `bar_max_length` | `48` | Truncate the text at this many characters |
| `bar_tooltip_count` | `3` | How many events to list in the tooltip |

## Custom layout

The layout is a JSON document. Precedence is:

1. **`layout_json`** (inline JSON, most explicit)
2. **`layout_file`** (a `.json` file; relative paths start at the plugin folder, `~` expands to home)
3. **`layout_preset`** (`month`, `week`, `agenda`, `minimal`)
4. **`custom`**: requires `layout_json` or `layout_file`

Minimal example:

```json
{
  "version": 1,
  "width": 380,
  "padding": 16,
  "gap": 10,
  "radius": 18,
  "fill": "surface_container/0.55",
  "border": "outline_variant/0.2",
  "borderWidth": 1,
  "items": [
    { "type": "monthNav", "showToday": true, "showEventCount": true },
    { "type": "monthGrid", "showEventDots": true, "maxDots": 3 },
    { "type": "separator" },
    {
      "type": "agenda",
      "scope": "selected",
      "limit": 4,
      "groupByDay": false
    }
  ]
}
```

Example with a custom header, agenda and event template:

```json
{
  "width": 360,
  "padding": 16,
  "gap": 10,
  "items": [
    {
      "type": "row",
      "align": "center",
      "gap": 10,
      "items": [
        { "type": "glyph", "name": "brand-google", "size": 18, "color": "$accent" },
        {
          "type": "column",
          "flexGrow": 1,
          "gap": 1,
          "items": [
            { "type": "label", "text": "{{today.weekday}}", "fontSize": 15, "fontWeight": "bold" },
            { "type": "label", "text": "{{today.date}}", "fontSize": 10, "color": "$muted" }
          ]
        },
        {
          "type": "button",
          "text": "Today",
          "variant": "outline",
          "controlSize": "sm",
          "action": "today"
        }
      ]
    },
    { "type": "separator", "spacing": 4 },
    {
      "type": "agenda",
      "scope": "upcoming",
      "limit": 8,
      "groupByDay": true,
      "showDayHeaders": true,
      "item": [
        {
          "type": "row",
          "gap": 8,
          "align": "center",
          "items": [
            {
              "type": "box",
              "width": 4,
              "height": 28,
              "radius": 2,
              "fill": "{{event.color}}"
            },
            {
              "type": "column",
              "flexGrow": 1,
              "gap": 1,
              "items": [
                { "type": "label", "text": "{{event.title}}", "fontSize": 13, "fontWeight": "medium" },
                { "type": "label", "text": "{{event.timeRange}} · {{event.calendar}}", "fontSize": 10, "color": "$muted" }
              ]
            },
            {
              "type": "glyph",
              "name": "external-link",
              "size": 12,
              "color": "$muted",
              "visible": "{{event.url}}"
            }
          ]
        }
      ]
    }
  ]
}
```

The full reference of fields, nodes, placeholders and actions is in
**[docs/LAYOUT.md](docs/LAYOUT.md)**. A larger, ready-to-use example is in
**[docs/examples/dashboard.json](docs/examples/dashboard.json)**.

If the JSON is invalid, the widget does not disappear: it shows an error card
with the parser message and a button to open the settings.

### Fixed agenda height

By default the agenda (`type: "agenda"`) grows vertically with the number of
items. To fix the height and make it scrollable:

```json
{
  "type": "agenda",
  "scope": "selected",
  "limit": 10,
  "height": 300,
  "scroll": true
}
```

- `height`: fixed height in pixels
- `scroll: true`: wraps the list in a `ui.scroll`, allowing scrolling when there are more items than fit

You can also fix the height of the month grid cells:

```json
{
  "type": "monthGrid",
  "cellHeight": 40,
  "cellHeightFixed": true
}
```

- `cellHeight`: height of each cell
- `cellHeightFixed: true`: prevents a cell from growing with the number of events; content is truncated or visually adjusted

### Colors

Colors follow the theme palette by default. In **Settings → Plugins → Google
Calendar**, set `color_mode` to `custom` and fill only the fields you want to
override. Empty fields keep using the theme color (or the color defined by the
layout JSON itself).

Overrides apply to the desktop widget and the panel, and are applied on top of
the layout document without changing the file/preset:

| Field | Where it appears |
| --- | --- |
| `accent_color` | Selected day, today marker, event dots, buttons and navigation |
| `text_color` | Titles, day numbers and main text |
| `muted_color` | Supporting text, days from other months and metadata |
| `border_color` | Separators, outlines and widget border |
| `card_color` | Event cards and inner surfaces |
| `event_color` | Events without their own calendar color |
| `background_color` | Background of the layout's root surface |

A layout JSON can also declare its own colors in the `colors` block (see
`docs/LAYOUT.md`); custom settings take precedence over them when the matching
field is not empty.

## How it works

```text
plugin.toml                 manifest, entries and settings schema
desktop_widget.luau         desktop widget entry
panel.luau                  panel entry
bar_widget.luau             bar widget entry
lib/app.luau                shared controller: visible month, selected day,
                            layout loading, actions and render cycle
lib/calendar.luau           normalization, filters, selection, month grid, formatting and links
lib/layout.luau             declarative engine: JSON -> ui.*, placeholders and actions
presets/*.json              month, week, agenda and minimal presets
translations/*.json         English and pt-BR strings
docs/LAYOUT.md              layout format reference
docs/examples/              ready-to-use examples
tests/run.lua               tests with noctalia/ui stubs
```

The plugin does not talk to the Google API. It reads
`noctalia.calendarEvents()`, which already contains expanded recurring events,
colors, calendar names, location and link. Noctalia keeps the encrypted cache
and the offline mode; the plugin only presents the data.

## Security and privacy

- The plugin **does not** receive, store or read Google tokens, passwords or credentials.
- Authorization happens inside Noctalia, with the `calendar.readonly` scope.
- The calendar view is read-only: the plugin does not create, edit or delete events.
- Event links already arrive scheme-filtered from Noctalia; the plugin only accepts `http`, `https` and `mailto`.
- With `[shell].offline_mode = true`, Noctalia makes no network traffic and the local cache stays available when a storage key exists.

## Troubleshooting

**The widget shows “Waiting for Google Calendar sync…”**

`noctalia.calendarEvents()` returns `nil` until the first successful sync. Open
**Settings → Calendar → Accounts**, check the account status and use **Retry**
or **Reconnect** if needed.

**No events appear**

- Check that the calendar is selected in the Google account (sidebar or **Calendars** list).
- Check `include_calendars` / `exclude_calendars`; an include pattern that matches no name hides everything.
- `hide_past = true` hides events that already ended; `show_all_day = false` hides all-day events.
- Google may have events in shared calendars that are not synced.

**The bar widget is empty**

- `bar_format` may be empty or contain only unknown placeholders.
- `bar_hide_when_empty = true` hides the widget when there are no upcoming events.
- Text is truncated at `bar_max_length`.

**A “Layout error” card appears**

Validate the JSON:

```bash
python3 -m json.tool layout.json > /dev/null
```

Also check that `items` is an array and each node has a known `type`. The card
has an **Open settings** button.

**The times are wrong**

Adjust `time_format` and `date_format`. Times come from `startMs`/`endMs` in the
system's local timezone; the plugin does no timezone conversion.

**The Google account disconnected**

Edit the account in **Settings → Calendar → Accounts** and press **Save and
connect** again. If the Secret Service is unavailable or locked, unlock the
keyring and use **Retry**.

## Development

Validate the manifest, presets and translations:

```bash
python3 - <<'PY'
import json, tomllib, glob
with open("plugin.toml", "rb") as f:
    tomllib.load(f)
for path in glob.glob("presets/*.json") + glob.glob("translations/*.json"):
    json.load(open(path))
print("ok")
PY
```

Check Luau syntax with Lua 5.4 (the scripts use the Luau-compatible syntax that `luac5.4` accepts):

```bash
for f in *.luau lib/*.luau; do luac5.4 -p "$f"; done
```

Run the tests with `noctalia` and `ui` stubs:

```bash
lua5.4 tests/run.lua
```

The tests load the real scripts, walk the presets, and exercise navigation,
selection, filters, invalid layout, custom layout, and the bar, desktop and
panel entries.

## License

MIT. See [LICENSE](LICENSE).
