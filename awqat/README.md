# Awqat

Prayer times for your location on the Noctalia bar and desktop, with a live
countdown to the next prayer and optional reminders. The calculation method
follows your location automatically, so Saudi Arabia gets Umm Al-Qura, Egypt
gets the Egyptian General Authority, and so on, unless you pick one yourself.

## Plugin

| Field | Value |
| --- | --- |
| ID | `2ve2/awqat` |
| Entries | Bar widget: `bar`; desktop widget: `desktop`; panel: `panel`; service: `core` |

## Usage

Enable the plugin in **Settings → Plugins**. It reads the location from
**Settings → Location**, the same one Weather uses, so most people need no
other setup.

- **Bar widget:** add **Awqat** to a bar section. It shows the next prayer and
  the time left. Click it to open the panel. Hover it for today's times.
- **Desktop widget:** add **Awqat** in the desktop widgets editor. It shows the
  countdown and, optionally, today's times and the Hijri date.
- **Panel:** today's Fajr, Sunrise, Dhuhr (Jumu'ah on Fridays), Asr, Maghrib,
  and Isha, with the countdown, the Hijri date, the location, and the method
  in use. After Isha it lists tomorrow's times, so the next prayer is always
  in the list.

Toggle the panel directly:

```sh
noctalia msg panel-toggle 2ve2/awqat:panel
```

## Settings

Plugin-level (Settings → Plugins → Awqat):

| Setting | Type | Default | Description |
| --- | --- | --- | --- |
| `location_mode` | `select` | `shell` | `shell` uses Noctalia's location. `manual` uses the coordinates below. |
| `latitude` | `string` | `""` | Decimal latitude, used when `location_mode` is `manual`. |
| `longitude` | `string` | `""` | Decimal longitude, used when `location_mode` is `manual`. |
| `method` | `select` | `auto` | `auto` lets AlAdhan choose the method used at your location. Any other value forces that AlAdhan method id. |
| `school` | `select` | `0` | Asr time: `0` standard (Shafi'i, Maliki, Hanbali), `1` Hanafi. |
| `reminder_minutes` | `int` | `10` | Minutes before each prayer to send a reminder. `0` turns reminders off. |
| `notify_at_time` | `bool` | `true` | Send a notification when each prayer time begins. |
| `clock_format` | `select` | `auto` | `auto` follows the bar clock's format, then `[shell].time_format`. Or force `12h` or `24h`. |

Bar widget:

| Setting | Type | Default | Description |
| --- | --- | --- | --- |
| `show_name` | `bool` | `true` | Show the next prayer's name before the countdown. |
| `show_seconds` | `bool` | `true` | Count down to the second (`1h 20m 08s`) instead of the minute (`1h 20m`). |
| `glyph` | `glyph` | `building-mosque` | Bar icon. |

Desktop widget:

| Setting | Type | Default | Description |
| --- | --- | --- | --- |
| `show_list` | `bool` | `true` | List today's times under the countdown. |
| `show_seconds` | `bool` | `true` | Count down in seconds instead of minutes. |

## IPC

Drop the cached times and fetch them again:

```sh
noctalia msg plugin 2ve2/awqat:core all refresh
```

## Notes

- Times come from the [AlAdhan](https://aladhan.com/prayer-times-api) calendar
  API, one month per request, with coordinates rounded to two decimals
  (about 1 km). With `method = auto` no method is sent and AlAdhan applies the
  one for that location; the panel shows which one it used.
- When Noctalia has resolved your location, the service reads those coordinates
  from Noctalia's location cache (`$XDG_CACHE_HOME/noctalia/location.json`).
  Until then it sends the address from **Settings → Location** to AlAdhan's
  address endpoint instead.
- Each month is cached as `calendar-YYYY-MM.json` in the plugin data directory.
  The next month is fetched during the last week of the current one, so the
  times keep working offline.
- No external commands are spawned; there are no manifest `dependencies`.
