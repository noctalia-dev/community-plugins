# Tibber

Tibber electricity prices in the bar, a panel and a desktop widget, with the cheapest and most expensive time of the day. Works out of the box on Tibber's public demo data; add a personal access token for your real prices.

![Tibber panel with today's and tomorrow's quarter-hourly prices](screenshots/panel.webp)

## Plugin

| Field | Value |
| --- | --- |
| ID | `neoscaler/tibber` |
| Entries | Bar widget: `bar`; panel: `panel`; desktop widget: `desktop`; service: `prices` |

## Requirements

No external commands. A personal access token from [developer.tibber.com](https://developer.tibber.com) is optional; without one the plugin uses Tibber's public demo data.

## Usage

Install the plugin from the Noctalia plugin store, or add this repository as a source:

```sh
noctalia msg plugins source add neoscaler git https://github.com/neoscaler/noctalia-plugins
noctalia msg plugins enable neoscaler/tibber
```

- **Bar widget** — add `neoscaler/tibber:bar` in the bar's Add-widget picker. It shows the current price, colored by Tibber's price level, with a tooltip for the current slot. Click it to open the panel.
- **Desktop widget** — add `neoscaler/tibber:desktop` in the desktop-widgets editor. It shows the current price, today's sparkline and the min/max of the day.
- **Panel** — click the bar widget, or run:

```sh
noctalia msg panel-toggle neoscaler/tibber:panel
```

The panel shows the current price and level, tiles for the cheapest / most expensive time of the day, the daily average and the cheapest upcoming slot, plus a quarter-hourly chart for today and tomorrow. Hover a bar for its time, price and level; use the day filter to show only today or tomorrow. The gear opens the plugin settings.

![Tibber bar widget with the current price](screenshots/bar.webp)

## Settings

| Setting | Type | Default | Description |
| --- | --- | --- | --- |
| `api_token` | `string` (secret) | empty | Personal access token from [developer.tibber.com](https://developer.tibber.com). Empty uses the public demo data. Omitted from credential exports. |
| `refresh_minutes` | `select` | `15` | Refetch interval: 5, 15, 30 or 60 minutes. Failed requests retry after 60 seconds. |
| `price_unit` | `select` | `minor` | `minor` shows ct/kWh (EUR) or öre/kWh (SEK); `major` shows EUR/kWh or SEK/kWh. |
| `show_unit` | `bool` | `true` | Append the unit to prices in the bar, panel and desktop widget. |
| `glyph` (bar widget) | `glyph` | `bolt` | Glyph next to the price in the bar. |
| `color` (desktop widget) | `color` | `primary` | Sparkline color. |
| `show_chart` (desktop widget) | `bool` | `true` | Show the sparkline of today's prices. |
| `show_minmax` (desktop widget) | `bool` | `true` | Show the cheapest and most expensive time of the day. |

## Notes

- The only network call is a GraphQL POST to `https://api.tibber.com/v1-beta/gql`. With an empty `api_token` it uses Tibber's public demo token and returns auto-generated demo data only; with a personal token it reads your own homes and prices.
- Requests honor `shell.offline_mode`. The personal token is a secret setting and is not included in credential exports.
- Prices are quarter-hourly slots for today and, once published (usually after 13:00), tomorrow. The currency comes from the API and is shown with a matching unit.
- Price levels follow Tibber's definition relative to the day's average (very cheap, cheap, normal, expensive, very expensive) and are mapped to green, amber and the palette's error color, as in [duxtibber](https://github.com/antonjah/duxtibber).
- The panel footer shows `Demo data` or `Tibber account`, depending on which token is active.
