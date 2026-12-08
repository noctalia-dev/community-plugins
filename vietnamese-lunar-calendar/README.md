# Vietnamese Lunar Calendar for Noctalia

A small Noctalia v5 plugin for the **Vietnamese lunar calendar**.

It provides:

- a Control Center shortcut named **Lunar Calendar**
- an attached monthly calendar panel that opens near its trigger
- lunar day/month shown below each Gregorian date
- leap-month marker (`N`)
- Can Chi year name
- common Vietnamese traditional festivals
- selectable dates with solar and lunar details in the footer
- a per-day checklist with add, done and delete actions
- an optional bar widget showing the next checklist items (or a calendar glyph
  when there are none)

## Plugin

| Field | Value |
| --- | --- |
| ID | `notoxus/vietnamese-lunar-calendar` |
| Entries | Bar widget: `lunar`; desktop widget: `calendar-desktop`; panel: `calendar`; shortcut: `calendar-shortcut`; service: `service`|
| Time zone used for lunar calculation | UTC+7 |

## Usage

Enable **Vietnamese Lunar Calendar** under:

```text
Settings → Plugins
```

Or enable it from the command line:

```sh
noctalia msg plugins enable notoxus/vietnamese-lunar-calendar
```

Add the **Lunar Calendar** shortcut from:

```text
Settings → Control Center → Shortcuts
```

Optionally add the `lunar` widget to the bar. It displays a compact Gregorian
date such as `17 Sep` and opens the lunar calendar when clicked.

Open the calendar panel directly with:

```sh
noctalia msg panel-toggle notoxus/vietnamese-lunar-calendar:calendar
```

Click any date in the calendar to inspect its lunar date. Use the arrow buttons
to change month and **Today** to return to the current date. The checklist
button in the footer opens that day's todos; the badge shows how many are still
open.

## Settings

Configure the plugin under:

```text
Settings → Plugins → Vietnamese Lunar Calendar
```

| Setting | Type | Default | Description |
| --- | --- | --- | --- |
| `show_festivals` | `bool` | `true` | Show common Vietnamese traditional festivals. |
| `show_can_chi` | `bool` | `true` | Show the Can Chi year name. Available under Advanced settings. |
| `accent_weekends` | `bool` | `true` | Accent weekend dates in the calendar. Available under Advanced settings. |
| `font_scale` | `double` | `1.0` | Scale the calendar and desktop widget text. |
| `max_events` | `int` | `4` | How many upcoming checklist items the desktop widget lists. |

## Nix / Home Manager

You can deploy the plugin directory declaratively:

```nix
xdg.dataFile."noctalia/plugins/vietnamese-lunar-calendar".source =
  ./vietnamese-lunar-calendar;
```

## Notes

The lunar conversion is calculated locally using UTC+7.

The plugin does not use the network, does not spawn external processes, and has
no external dependencies.

Traditional festival labels are intentionally lightweight; regional or
religious observances can be added later without changing the calendar
conversion logic.

## Desktop widget

Enable the plugin, then open Noctalia's desktop-widgets editor and add
`calendar-desktop` (`notoxus/vietnamese-lunar-calendar:calendar-desktop`).
Move and resize it freely. Text size follows the **Text Size** setting.
