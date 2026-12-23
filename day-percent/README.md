# Day Percent

A bar widget that shows how much of the day has passed, from 0% at midnight to 100% at the next midnight. Pick
one of five styles: a bar, ring, pie, filling circle or sand timer.

## Plugin

| Field | Value |
| --- | --- |
| ID | `jgarza/day-percent` |
| Entries | Bar widget: `widget` |

## Usage

Add the **Day Percent** widget (`jgarza/day-percent:widget`) to a bar section in Settings. It works on horizontal and
vertical bars. Hover over it to see the percentage and the time left in the day.

### Screenshots

On a vertical bar:

| Bar | Ring | Pie | Circle | Sand timer |
| :---: | :---: | :---: | :---: | :---: |
| ![Bar](screenshots/bar.png) | ![Ring](screenshots/ring.png) | ![Pie](screenshots/pie.png) | ![Circle](screenshots/circle.png) | ![Sand timer](screenshots/hourglass.png) |

The same five styles on a horizontal bar, shown side by side:

![All five styles on a horizontal bar](screenshots/horizontal.png)

## Settings

| Setting | Type | Default | Description |
| --- | --- | --- | --- |
| `style` | `select` | `bar` | `bar` fills left to right, or bottom to top on a vertical bar. `ring` and `pie` fill clockwise from the top. `circle` fills up from the bottom. `hourglass` is a sand timer, drawn as a bar pinched in the middle: the top drains while the bottom fills (left to right on a horizontal bar). |
| `show_percent` | `bool` | `true` | Show the number next to the shape. |
| `length` | `int` | `80` | Length of the bar in pixels (30 to 300). |
| `size` | `int` | `22` | Size of the ring, pie or circle in pixels (12 to 32). |
| `timer_length` | `int` | `48` | End-to-end size of the sand timer in pixels (30 to 150). |
| `timer_width` | `int` | `20` | Width of the sand timer at its widest, in pixels (10 to 32). |

## Notes

Setting changes show up within about 3 seconds. The percentage follows the wall clock, so 12:00 is always 50%, even on
days when daylight saving time starts or ends.

The widget follows the local clock and the theme's accent color. It runs no commands, makes no network calls and writes
no files.
