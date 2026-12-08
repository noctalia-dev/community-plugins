# Layout format

A layout is a JSON document that the plugin translates into Noctalia's
declarative `ui.*` tree. The same document is used by the desktop widget, the
panel and the examples; nothing in it is specific to one surface.

## Precedence

1. `layout_json` — inline JSON in the entry settings
2. `layout_file` — path to a `.json` file (relative to the plugin folder; `~` expands to home)
3. `layout_preset` — `month`, `week`, `agenda` or `minimal`
4. `custom` — requires `layout_json` or `layout_file`

If the JSON is invalid, the plugin shows an error card with the message and a
button to open the settings.

## Document

```json
{
  "version": 1,
  "width": 380,
  "padding": 16,
  "gap": 12,
  "radius": 18,
  "fill": "surface_container/0.55",
  "border": "outline_variant/0.2",
  "borderWidth": 1,
  "colors": {
    "text": "on_surface",
    "muted": "on_surface_variant",
    "accent": "primary",
    "event": "primary",
    "border": "outline_variant/0.25",
    "card": "surface_container/0.55"
  },
  "items": [
    { "type": "monthNav" },
    { "type": "monthGrid" }
  ]
}
```

| Field | Type | Default | Description |
| --- | --- | --- | --- |
| `version` | number | `1` | Reserved for format evolution; currently informational |
| `width` | number | `380` | Desktop widget width. The panel ignores it and uses the `[[panel]]` width |
| `padding` | number | `16` | Root inner padding |
| `gap` | number | `12` | Space between root items |
| `radius` | number | `18` | Root radius |
| `fill` | color | transparent | Root background |
| `border` | color | none | Root border |
| `borderWidth` | number | none | Root border thickness |
| `colors` | object | see above | Named palette used by `$text`, `$muted`, `$accent`, `$event`, `$border` and `$card` |
| `items` | array | required | Root child nodes |

### Colors

A color can be:

- a palette role: `primary`, `on_surface`, `surface_container`, `outline_variant`…
- a role with alpha: `primary/0.6`, `surface_container/0.55`
- a hexadecimal value: `#4285f4`, `#4285f480`
- a document palette name with `$`: `$accent`, `$muted`, `$border`, `$card`, `$event`, `$text`
- a name with alpha: `$accent/0.28`
- a placeholder that resolves to a color: `{{event.color}}`

The theme is applied live: palette roles follow theme changes; hex values stay
fixed.

The plugin settings have a color group (`color_mode = "custom"`). When a field
such as `accent_color` or `background_color` is filled, it replaces the
document's equivalent slot (`$accent`, `fill`, `$border`, `$card`, `$event`,
`$text`, `$muted`) without changing the file or preset. Empty fields preserve
what the layout declared.

## Common properties

Every node accepts:

| Property | Type | Description |
| --- | --- | --- |
| `type` | string | Node type |
| `key` | string | Stable key for re-rendering and `revealKey` |
| `visible` | bool or template | When false, the node is not rendered. An empty template, `"false"`, `"0"` or `"nil"` counts as false |
| `width` / `height` | number | Fixed size in logical pixels |
| `minWidth` / `minHeight` | number | Minimum size |
| `flexGrow` | number | Grow factor on the main axis |
| `opacity` | number | Opacity (0–1) |
| `tooltip` | string | Interpolated tooltip; supported on `row`, `column`, `box`, `button` and `image` |

Containers and boxes also accept `action` and `actionArg` for clicks (see
[Actions](#actions)).

## Containers

### `row` and `column`

```json
{
  "type": "row",
  "gap": 8,
  "padding": 6,
  "paddingH": 8,
  "paddingV": 4,
  "align": "center",
  "justify": "space_between",
  "fill": "$card",
  "radius": 10,
  "border": "$border",
  "borderWidth": 1,
  "items": []
}
```

| Property | Default | Description |
| --- | --- | --- |
| `gap` | `0` | Space between children |
| `padding` | `0` | Padding on all sides |
| `paddingH` / `paddingV` | `0` | Horizontal / vertical padding |
| `align` | `stretch` | Cross-axis alignment: `start`, `center`, `end`, `stretch` |
| `justify` | `start` | Main-axis distribution: `start`, `center`, `end`, `space_between` |
| `fill` | none | Background |
| `radius` | `0` | Radius |
| `border` | none | Border |
| `borderWidth` | `0` | Border thickness |

### `scroll`

Accepts the same properties as `column`, plus:

| Property | Default | Description |
| --- | --- | --- |
| `height` | content | Scrollable area height; use a number to limit it |

Use `scroll` when the agenda could grow beyond the panel. The `agenda` node also
has a `"scroll": true` shortcut (see below).

## Content nodes

### `label`

```json
{
  "type": "label",
  "text": "{{event.title}}",
  "fontSize": 13,
  "fontWeight": "medium",
  "color": "$text",
  "maxLines": 1,
  "textAlign": "start"
}
```

| Property | Default | Description |
| --- | --- | --- |
| `text` | `""` | Text with `{{...}}` placeholders |
| `fontSize` | inherited | Font size |
| `fontWeight` | inherited | `thin`, `light`, `regular`, `medium`, `semibold`, `bold`, `heavy` |
| `fontFamily` | inherited | Family loaded with `noctalia.loadFont` |
| `baseline` | `text` | `text`, `textFixedHeight`, `inkCentered`, `pictographic` |
| `color` | `$text` | Text color |
| `maxWidth` | unlimited | Maximum width |
| `maxLines` | unlimited | Maximum number of lines |
| `textAlign` | `start` | `start`, `center`, `end` |

### `glyph`

```json
{ "type": "glyph", "name": "calendar-event", "size": 16, "color": "$accent" }
```

| Property | Default | Description |
| --- | --- | --- |
| `name` | `circle` | Tabler/Nerd-Font icon name |
| `size` | `14` | Size in pixels |
| `color` | `$text` | Color |

### `separator`

```json
{ "type": "separator", "orientation": "horizontal", "thickness": 1, "spacing": 8, "color": "$border" }
```

`divider` is an alias of `separator`.

### `spacer`

```json
{ "type": "spacer", "flexGrow": 1 }
```

### `box`

```json
{
  "type": "box",
  "fill": "$card",
  "radius": 10,
  "border": "$border",
  "borderWidth": 1,
  "softness": 0,
  "width": 4,
  "height": 28,
  "tooltip": "{{event.calendar}}",
  "items": []
}
```

`box` has no padding of its own; use a `column`/`row` inside it when you need
inner space.

### `button`

```json
{
  "type": "button",
  "text": "Today",
  "variant": "outline",
  "controlSize": "sm",
  "tooltip": "{{tr.today}}",
  "action": "today"
}
```

| Property | Default | Description |
| --- | --- | --- |
| `text` / `label` | empty | Text; `label` is an alias |
| `glyph` | none | Icon; when only an icon is set, the text is cleared |
| `variant` | `default` | `default`, `primary`, `secondary`, `destructive`, `outline`, `ghost` |
| `contentAlign` | `center` | `start`, `center`, `end` |
| `controlSize` | `md` | `sm`, `md`, `lg` |
| `fontSize` / `glyphSize` | inherited | Sizes |
| `enabled` | `true` | Enable/disable |
| `selected` | `false` | Selected state |
| `action` / `actionArg` | none | Click |

### `image`

```json
{
  "type": "image",
  "path": "assets/logo.png",
  "fit": "contain",
  "width": 32,
  "height": 32,
  "radius": 6
}
```

`path` is relative to the plugin folder, `~/...` or absolute. Host-supported
formats: PNG, JPEG, WebP, SVG and GIF.

### `eventDots`

```json
{ "type": "eventDots", "count": "{{day.events}}", "max": 3, "size": 4, "gap": 3, "color": "$accent" }
```

| Property | Default | Description |
| --- | --- | --- |
| `count` | `0` | Number or template |
| `max` | `3` | Maximum number of dots |
| `size` | `4` | Diameter |
| `gap` | `3` | Space between dots |
| `color` | `$accent` | Color |

## Dynamic nodes

### `monthNav`

```json
{
  "type": "monthNav",
  "titleFormat": "%B %Y",
  "showEventCount": true,
  "showToday": true,
  "showPrev": true,
  "showNext": true
}
```

| Property | Default | Description |
| --- | --- | --- |
| `title` | — | Title with placeholders; when absent, uses `titleFormat` on the start of the month |
| `titleFormat` | `%B %Y` | Title format |
| `subtitle` | — | Subtitle with placeholders |
| `subtitleFormat` | — | Subtitle format (strftime) |
| `showEventCount` | `false` | Uses the month event count as the subtitle |
| `titleFontSize` | `17` | Title size |
| `titleWeight` | `bold` | Title weight |
| `titleColor` | `$text` | Title color |
| `titleGap` | `1` | Space between title and subtitle |
| `subtitleFontSize` | `11` | Subtitle size |
| `subtitleColor` | `$muted` | Subtitle color |
| `showPrev` / `showNext` | `true` | Navigation buttons |
| `prevGlyph` / `nextGlyph` | `chevron-left` / `chevron-right` | Icons |
| `buttonVariant` | `ghost` | Navigation button variant |
| `showToday` | `true` | “Today” button |
| `todayText` | translation | Button text |
| `todayGlyph` | — | When set, uses only the icon |
| `todayVariant` | `outline` | Button variant |
| `gap` | `4` | Space between groups |

Clicking an arrow changes the month; the “Today” button returns to the current
month.

### `monthGrid`

```json
{
  "type": "monthGrid",
  "weekStart": "monday",
  "showWeekdays": true,
  "showWeekNumbers": false,
  "showEventDots": true,
  "maxDots": 3,
  "cellHeight": 38
}
```

| Property | Default | Description |
| --- | --- | --- |
| `weekStart` | global setting | `monday`, `sunday`, `saturday` |
| `showWeekdays` | `true` | Header row with the day names |
| `weekdayLabels` | — | Array of 7 strings for the headers |
| `weekdayFormat` | `%a` | Header format when `weekdayLabels` is not used |
| `weekdayFontSize` | `10` | Header size |
| `weekdayWeight` | `medium` | Header weight |
| `weekdayColor` | `$muted` | Header color |
| `showWeekNumbers` | `false` | ISO week number column |
| `weekNumberWidth` | `22` | Column width |
| `weekNumberFontSize` | `9` | Size |
| `weekNumberColor` | `$muted` | Color |
| `cellHeight` | `38` | Height of each cell |
| `cellHeightFixed` | `false` | When `true`, fixes each cell height regardless of the number of events |
| `cellFillColor` | — | Custom background color for all cells |
| `cellBorderColor` | — | Cell border color |
| `cellBorderWidth` | `1` | Border thickness |
| `cellGap` | `2` | Horizontal space between cells |
| `rowGap` | `2` | Vertical space between weeks |
| `cellGapInside` | `2` | Inner cell space |
| `cellPaddingV` | `3` | Cell vertical padding |
| `cellRadius` | `8` | Cell radius |
| `showOtherDays` | `true` | Show days from the previous/next month |
| `otherMonthOpacity` | `0.55` | Opacity of days outside the month |
| `otherMonthColor` | `$muted/0.5` | Color of days outside the month |
| `dayFontSize` | `13` | Number size |
| `dayWeight` | `regular` | Number weight |
| `dayColor` | `$text` | Number color |
| `weekendColor` | — | Optional color for Saturday/Sunday |
| `selectedFill` | `$accent/0.28` | Selected day background |
| `todayFill` | `$accent/0.16` | Today background |
| `todayColor` | `$accent` | Today/selected color |
| `showEventDots` | `true` | Event dots |
| `maxDots` | `3` | Maximum dots |
| `eventDotSize` | `4` | Diameter |
| `eventDotColor` | `$accent` | Color |
| `eventDotGap` | `2` | Space |
| `cellItems` | — | Array of nodes replacing the number + dots inside the cell |
| `cellTooltip` | — | Cell tooltip, with the `day` context |

Inside `cellItems` and `cellTooltip`, use `{{day.*}}`:

| Placeholder | Value |
| --- | --- |
| `{{day.key}}` | `2026-12-02` |
| `{{day.number}}` / `{{day.day}}` | day of the month |
| `{{day.month}}` / `{{day.year}}` | month / year |
| `{{day.date}}` | formatted date |
| `{{day.weekday}}` | day name |
| `{{day.wday}}` | day of week (1 = Sunday) |
| `{{day.inMonth}}` | `true`/`false` |
| `{{day.isToday}}` / `{{day.isSelected}}` | `true`/`false` |
| `{{day.events}}` | number of events on that day |
| `{{day.hasEvents}}` | `true`/`false` |

Example cell with a number and dots:

```json
{
  "type": "monthGrid",
  "cellItems": [
    { "type": "label", "text": "{{day.number}}", "fontSize": 13, "textAlign": "center" },
    { "type": "eventDots", "count": "{{day.events}}", "max": 3 }
  ]
}
```

Clicking a cell selects the day; clicking a day from another month also
navigates to that month. With `showOtherDays: false`, out-of-month days remain
visible (dimmed) but do not respond to clicks.

### `agenda`

```json
{
  "type": "agenda",
  "scope": "upcoming",
  "limit": 8,
  "groupByDay": true,
  "showDayHeaders": true,
  "separatorBetweenDays": true,
  "showLocation": false,
  "height": 300
}
```

| Property | Default | Description |
| --- | --- | --- |
| `scope` | `upcoming` | `today`, `selected`, `week`, `month`, `allDay`, `all`, `next`, `upcoming` |
| `limit` | `max_events` | Maximum number of events |
| `height` | `240` (with scroll) | Fixed height; without a value the agenda grows with its items |
| `scroll` | `false` | Wraps the list in `ui.scroll` (recommended when `height` is set) |
| `daysAhead` | `days_ahead` | Search window for `upcoming`, `allDay` etc. |
| `hidePast` | `hide_past` | Hides ended events; `false` includes past ones |
| `showAllDay` | `show_all_day` | Includes all-day events |
| `groupByDay` | `false` | Group by day |
| `showDayHeaders` | `true` | Day header when `groupByDay` |
| `separatorBetweenDays` | `false` | Separator between day groups |
| `separatorSpacing` | `5` | Separator spacing |
| `separatorColor` | `$border` | Separator color |
| `dayHeaderFormat` | `date_format` | Day header format |
| `dayHeaderFontSize` | `11` | Header size |
| `dayHeaderWeight` | `bold` | Header weight |
| `dayHeaderColor` | `$text` | Header color |
| `showColorBar` | `true` | Colored bar next to the event |
| `colorBarWidth` | `4` | Bar width |
| `colorBarHeight` | `30` | Bar height |
| `colorBarRadius` | `2` | Bar radius |
| `titleFontSize` | `13` | Title size |
| `titleWeight` | `medium` | Title weight |
| `titleColor` | — | Title color (theme default) |
| `titleMaxLines` | `1` | Maximum title lines |
| `showTime` | `true` | Show time/range |
| `showCalendar` | `true` | Show calendar name |
| `showLocation` | `false` | Show location |
| `showUrlGlyph` | `true` | Show a link icon when a URL exists |
| `metaFontSize` | `10` | Metadata size |
| `metaColor` | `$muted` | Metadata color |
| `metaGap` | `6` | Space between metadata |
| `locationFontSize` | `10` | Location size |
| `locationColor` | `$muted` | Location color |
| `lineGap` | `1` | Space between event lines |
| `itemGap` | `8` | Space between bar and content |
| `itemPaddingV` | `3` | Item vertical padding |
| `itemPaddingH` | `4` | Item horizontal padding |
| `itemRadius` | `6` | Item radius |
| `itemFill` | — | Item background |
| `urlGlyphSize` | `12` | Link icon size |
| `item` | — | Array of nodes used as the template for each event |
| `pendingText` | translation | Text while there is no sync |
| `emptyText` | translation | Text when there are no events |
| `emptyFontSize` | `11` | Empty text size |
| `emptyColor` | `$muted` | Empty text color |

#### Scopes

| Scope | Range |
| --- | --- |
| `today` | Today (events that cross it) |
| `selected` | Day selected in the grid |
| `week` | Next 7 days from today |
| `month` | Month displayed in the grid |
| `allDay` | All-day events from now on |
| `all` | All events, respecting `hidePast` |
| `next` | The next event that has not ended yet |
| `upcoming` | From now until `daysAhead` |

#### Event template (`item`)

When `item` is an array, it replaces the default item. The context gains
`event`:

| Placeholder | Value |
| --- | --- |
| `{{event.id}}` | event id |
| `{{event.title}}` | title |
| `{{event.time}}` | start time |
| `{{event.endTime}}` | end time |
| `{{event.timeRange}}` | full range |
| `{{event.date}}` | formatted date |
| `{{event.location}}` | location |
| `{{event.calendar}}` | calendar name |
| `{{event.color}}` | calendar color (or `primary`) |
| `{{event.url}}` | link (empty when absent) |
| `{{event.allDay}}` | `true`/`false` |
| `{{event.isNow}}` | `true` if it is happening now |
| `{{event.isSoon}}` | `true` if it starts within 15 min |
| `{{event.duration}}` | formatted duration |
| `{{event.startMs}}` / `{{event.endMs}}` | timestamps in ms |
| `{{event.index}}` | position in the list (1-based) |

A `button`, `row` or `box` inside the template can have `"action": "openEvent"`
to open the event link.

## Global context

Available in any node:

| Placeholder | Value |
| --- | --- |
| `{{today.key}}` | today's date `YYYY-MM-DD` |
| `{{today.year}}`, `{{today.month}}`, `{{today.day}}` | date parts |
| `{{today.date}}` | formatted date |
| `{{today.time}}` | formatted time |
| `{{today.weekday}}` | day name |
| `{{selected.key}}`, `{{selected.date}}`, `{{selected.weekday}}` | selected day |
| `{{view.year}}`, `{{view.month}}` | displayed month |
| `{{view.startMs}}` | start of the month in ms |
| `{{view.title}}` | `December 2026` |
| `{{view.month_name}}` | `December` |
| `{{view.event_count}}` | events in the month |
| `{{sync.ready}}` | `true` after the first sync |
| `{{sync.text}}` | sync text |
| `{{sync.count}}` | total loaded events |
| `{{next.title}}`, `{{next.time}}`, `{{next.timeRange}}`, `{{next.date}}` | next event |
| `{{next.location}}`, `{{next.calendar}}`, `{{next.color}}`, `{{next.url}}` | next event |
| `{{next.in}}` | time until it starts (`in 2 h`) |
| `{{next.allDay}}`, `{{next.isNow}}`, `{{next.isSoon}}` | states |
| `{{host}}` | `desktop` or `panel` |
| `{{tr.today}}`, `{{tr.no_events}}`, `{{tr.syncing}}` | translations |
| `{{tr.open_event}}`, `{{tr.open_settings}}` | translations |
| `{{tr.event_count}}` | pluralized count |

`{{next}}` always exists; when there is no next event, its fields are empty and
`title` receives “No events”.

## Actions

Use `action` on `button`, `row`, `column`, `scroll`, `box` or `image`:

| Action | Argument | Effect |
| --- | --- | --- |
| `prevMonth` | — | Previous month |
| `nextMonth` | — | Next month |
| `today` | — | Return to today |
| `selectDay` | `YYYY-MM-DD` | Select a day |
| `refresh` | — | Re-render |
| `openSettings` | — | Open the plugin settings |
| `openPanel` | — | Open the panel |
| `closePanel` | — | Close the panel |
| `openEvent` | URL or empty | Open the link; empty uses `{{event.url}}` from the context |

`actionArg` is interpolated before being handed to the action. Example:

```json
{ "type": "button", "glyph": "calendar", "action": "selectDay", "actionArg": "{{today.key}}" }
```

## Complete example

The file [examples/dashboard.json](examples/dashboard.json) combines a header, a
month grid, a grouped agenda and an event template with a color bar. Use it as
`layout_file` or copy its contents into `layout_json`.

## Tips

- For a scrollable agenda inside the panel, use `"scroll": true` and a `height`; without a limited height `ui.scroll` does not scroll.
- To hide a block when there is no next event, use `"visible": "{{next.url}}"` or `"visible": "{{sync.ready}}"`.
- To align the grid and the agenda side by side on the desktop, put `monthGrid` and `agenda` inside a `row` with an appropriate `flexGrow`.
- To change only the colors, use the `colors` object and reference it with `$name`; the layout stays readable.
- Validate the JSON with `python3 -m json.tool` before pasting it into the inline field.
