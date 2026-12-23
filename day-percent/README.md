# Day Percent

A bar widget that shows how much of the day has passed, from 0% at midnight to 100% at the next midnight, or
between a start and end time you choose, such as your workday. Pick one of five styles: a bar, ring, pie, filling circle
or sand timer.

## Plugin

| Field | Value |
| --- | --- |
| ID | `jgarza/day-percent` |
| Entries | Bar widget: `widget` |

## Usage

Add the **Day Percent** widget (`jgarza/day-percent:widget`) to a bar section in Settings. It works on horizontal and
vertical bars. Hover over it to see the percentage and the time left, or when your hours start or ended.

Change the options in the widget's settings, or from a terminal:

```sh
noctalia msg config-set 'widget."jgarza/day-percent:widget".style' '"ring"'
noctalia msg config-set 'widget."jgarza/day-percent:widget".text' '"time_left"'
```

### Manual install

To install it from GitHub instead of the plugin store, clone it into a folder for local plugins, add that folder as a
source, and enable the plugin:

```sh
git clone https://github.com/jgarza9788/day-percent ~/.local/share/noctalia-plugins/day-percent
noctalia msg plugins source add local path ~/.local/share/noctalia-plugins
noctalia msg plugins enable jgarza/day-percent
```

### Screenshots

On a vertical bar:

| Bar | Ring | Pie | Circle | Sand timer |
| :---: | :---: | :---: | :---: | :---: |
| ![Bar](screenshots/bar.png) | ![Ring](screenshots/ring.png) | ![Pie](screenshots/pie.png) | ![Circle](screenshots/circle.png) | ![Sand timer](screenshots/hourglass.png) |

The same five styles on a horizontal bar, shown side by side:

![All five styles on a horizontal bar](screenshots/horizontal.png)

Time left with a thicker bar and a custom color, and percent left with the end color on:

| Time left | Percent left |
| :---: | :---: |
| ![Time left on a thick green bar](screenshots/time-left.png) | ![Percent left on a red sand timer](screenshots/end-color.png) |

## Settings

| Setting | Type | Default | Description |
| --- | --- | --- | --- |
| `style` | `select` | `bar` | `bar` fills left to right, or bottom to top on a vertical bar. `ring` and `pie` fill clockwise from the top. `circle` fills up from the bottom. `hourglass` is a sand timer, drawn as a bar pinched in the middle: the top drains while the bottom fills (left to right on a horizontal bar). |
| `text` | `select` | `percent` | Text next to the shape: `percent` (passed), `percent_left`, `time_left` or `none`. See the formats below. |
| `start_time` | `string` | `00:00` | When the count starts, as `HH:MM`. |
| `end_time` | `string` | `24:00` | When it reaches 100%, as `HH:MM`. |
| `outside_hours` | `select` | `show` | Before the start and after the end: `show` keeps the widget on the bar, `hide` hides it. |
| `fill_color` | `color` | `primary` | Color of the filled part. The default follows the theme's accent color. |
| `end_color_enabled` | `bool` | `false` | Use a different color for the last part of the day, or of your hours. |
| `end_color` | `color` | `error` | That color. The default follows the theme's error color. |
| `end_color_percent` | `int` | `10` | How much is left, in percent, when the color changes (1 to 50). |
| `length` | `int` | `80` | Length of the bar in pixels (30 to 300). |
| `thickness` | `int` | `8` | Thickness of the bar in pixels (2 to 24). |
| `size` | `int` | `22` | Size of the ring, pie or circle in pixels (12 to 32). |
| `timer_length` | `int` | `48` | End-to-end size of the sand timer in pixels (30 to 150). |
| `timer_width` | `int` | `20` | Width of the sand timer at its widest, in pixels (10 to 32). |

The text fits itself to the bar's direction:

| `text` | Horizontal bar | Vertical bar |
| --- | --- | --- |
| `percent` | `87%` | `87%` |
| `percent_left` | `13% left` | `13%` over `left` |
| `time_left` | `2h 51m` | `2h` over `51m` |

In the last hour, `time_left` shows only the minutes.

### Custom hours

- For a workday, set `start_time` to `09:00` and `end_time` to `17:00`. The widget then shows 50% at 13:00.
- An end time before the start time runs into the next day, so `22:00` to `06:00` is an 8-hour night.
- With `outside_hours` set to `show`, the widget stays full after the end time and turns empty at midnight. Hours that
  cross midnight stay full until they start again.
- Times use the 24-hour clock. A value that is not a valid time is ignored and the default is used.

## Notes

Setting changes show up within about 3 seconds. The percentage follows the wall clock, so with the default hours
12:00 is always 50%, even on days when daylight saving time starts or ends.

The widget follows the local clock and the theme's colors. It runs no commands, makes no network calls and writes
no files.
