# Net Indicator

Themed network up/down fill indicators — a self-drawn arrow icon that fills
with throughput, plus a compact rate readout, replacing Noctalia's built-in
`net-down`/`net-up` sysmon widgets (compiled into the shell, unthemeable).

## Plugin

| Field | Value |
| --- | --- |
| ID | `fennstef/net-indicator` |
| Entries | Bar widget: `net`; service: `service` |

## Usage

Add two `net` widget instances to your bar config — one with its "Direction"
setting set to Download, one set to Upload. Each instance shows an arrow
icon that fills bottom-up with throughput, plus a compact `x.y`/`xy`
Mbit-or-Gbit number that fades from a dim hint at idle to the theme's accent
color at full fill. Left-click opens the Control Center's system tab.

## Settings

| Setting | Type | Default | Description |
| --- | --- | --- | --- |
| `net_max_mbit` | `int` | `50` | Throughput (Mbit/s) that fills the icon completely. |
| `net_idle_opacity` | `int` | `22` | Minimum text opacity (%) at idle traffic, so the number stays a faint hint instead of vanishing. |
| `net_opacity_curve` | `int` | `40` | How quickly text opacity ramps up with traffic. 100 = linear; lower values make it rise faster at low traffic, then level off. |
| `direction` | `select` | `down` | Which throughput direction this instance shows (Download/Upload). |

## Notes

- Network sampling reads `/proc/net/dev` directly (`noctalia.readFile`)
  instead of shelling out, to avoid a pre-existing, unrelated libgmp segfault
  in Noctalia's async-process-spawning thread.
- Palette resolution for a `wallpaper`-sourced theme deliberately skips
  re-deriving the wallpaper palette itself (would mean concurrent
  `noctalia theme` subprocesses across widget instances on every restart).
  Falls back to hard-coded accent colors in that case; custom/community/
  builtin palette sources are unaffected.

## License

MIT — see `LICENSE`. `gauge.luau`'s palette-resolution logic is ported from
the `jrohland/claudecode` plugin's `ring.luau` (MIT, Copyright (c) 2026
Nicolas Bellamy). The bar icon paths are
[Tabler Icons](https://tabler.io/icons) (MIT, Copyright (c) 2020-2024 Paweł
Kuna).
