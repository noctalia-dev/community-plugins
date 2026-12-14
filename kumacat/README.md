# KumaCat

An animated 53-runner bar widget and hardware telemetry HUD for Noctalia. It rests with a gentle zero-extra-wakeup `zZz` indicator when your system is idle, walks as background tasks pick up, and breaks into a full sprint under heavy CPU, memory, CPU temperature, or GPU loads.

## Plugin

| Field | Value |
| --- | --- |
| ID | `mhdomer/kumacat` |
| Entries | Bar widget: `kumacat`; panel: `panel` |

## Usage

Add the "KumaCat" widget to any bar from Settings -> Bar -> Add Widget. Select the widget to toggle an attached telemetry HUD panel featuring:
- A live synchronized runner header with a **Random Runner (Shuffle)** button and a direct shortcut to plugin settings.
- A clickable **CPU / RAM / GPU** telemetry strip: click any stat cell to switch which metric drives the runner on the fly.
- A searchable, filterable **53-runner gallery** (`All`, `Animals`, `Fun & Color`): click any tile to switch runners immediately.

Select anywhere outside the panel to dismiss it.

The panel can also be toggled directly over IPC:

```sh
noctalia msg panel-toggle mhdomer/kumacat:panel
```

## Settings

All settings live in Plugin Settings (accessible from Settings -> Plugins -> KumaCat or the gear icon inside the HUD panel):

| Setting | Type | Default | Description |
| --- | --- | --- | --- |
| `runner_style` | `select` | `classic-cat` | Choose from 45 theme-tinted vector runners (bundled in `fonts/kumacat-v3.ttf`) or 8 full-color sprite packs (`blinky-eyes`, `dojo-panda`, `flash-cat`, `light-stick-dance`, `spinning-bonfire`, `sushi`, `uhooi`, `wall-breaker`). |
| `drive_metric` | `select` | `cpu` | Hardware telemetry stream that drives runner speed (`cpu`, `memory`, `temp`, or `gpu`). |
| `cat_size` | `int` | `24` | Runner height in the bar, in pixels (12 to 48). |
| `speed_multiplier` | `double` | `1.0` | Scale animation speed up or down (0.5x to 2.0x). |
| `show_metric_percent` | `bool` | `false` | Display the active metric percentage (or temperature in °C) next to the runner. |
| `sleep_enabled` | `bool` | `true` | Pause runner animation after 12 seconds below `sleep_threshold`. |
| `sleep_indicator` | `select` | `zzz` | Show a gentle `z -> zZ -> zZz` indicator on poll ticks while sleeping (`zzz`), or freeze quietly on frame 1 (`none`). |
| `sleep_threshold` | `int` | `5` | Load percentage below which the runner enters idle sleep (0 to 25). |
| `turbo_threshold` | `int` | `75` | Load percentage at which the runner enters turbo sprint pace (50 to 100). |
| `enable_overheat_alert` | `bool` | `true` | Send a desktop notification via `noctalia.notify()` if load stays at or above `turbo_threshold` for 30 seconds. |
| `poll_interval` | `int` | `2` | How often to sample hardware telemetry, in seconds (1 to 10). |
| `cat_color_mode` | `select` | `theme` | Tint monochrome runners, percentage text, and HUD gauges: `theme` (`secondary`), `primary`, `white`, `error`, `rainbow` (Rainbow Rave), or `custom`. |
| `cat_color` | `color` | `#E8A24C` | Custom hex color used when `cat_color_mode` is `custom`. |

## Notes

- **Zero external commands or network calls:** KumaCat reads hardware telemetry exclusively from Noctalia's built-in `noctalia.systemStats()`. No subprocesses are spawned and no network calls are made.
- **Minimal local storage:** Selecting a runner or drive metric from the HUD panel writes `selected_runner.txt` or `selected_metric.txt` inside `noctalia.pluginDataDir()` so panel picks persist across restarts. Changing `runner_style` or `drive_metric` in Plugin Settings clears the corresponding override.
- **Zero-extra-wakeup idle sleep with 12s grace period:** When `sleep_enabled` is on and the active metric stays at or below `sleep_threshold` for 12 continuous seconds, `kumacat.luau` pauses the active runner on frame 1 and switches `noctalia.setUpdateInterval` from the `60ms` animation tick to `poll_interval` (`2000ms` by default). When `sleep_indicator` is `zzz`, the `z -> zZ -> zZz` text cycles strictly on those existing `poll_interval` ticks with zero extra wakeups.
- **GPU power hygiene:** On Noctalia releases supporting explicit GPU monitoring (`noctalia.setGpuMonitoring`, API 46), the bar widget only requests GPU probing when `drive_metric` is set to `gpu`, and the HUD panel requests GPU probing on `onOpen()` and releases it on `onClose()`.
- **Artwork & license credits (`MIT AND Apache-2.0`):**
  - 45 monochrome runner glyph sets in `fonts/kumacat-v3.ttf` and 8 color sprite packs (`blinky-eyes`, `dojo-panda`, `flash-cat`, `light-stick-dance`, `spinning-bonfire`, `sushi`, `uhooi`, `wall-breaker`): Takuto Nakamura (`@Kyome22`) and contributors, [RunCat RunnerGallery](https://github.com/runcat-dev/RunnerGallery), Apache-2.0 (full text included in `LICENSE`).
