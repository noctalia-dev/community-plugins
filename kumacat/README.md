# KumaCat

An animated 79-runner bar widget and hardware telemetry HUD for Noctalia. It rests with an optional floating cartoon `zZz` indicator when your system is idle, walks as background tasks pick up, and breaks into a full sprint under heavy CPU, memory, CPU temperature, or GPU loads.

## Plugin

| Field | Value |
| --- | --- |
| ID | `mhdomer/kumacat` |
| Entries | Bar widget: `kumacat`; panel: `panel` |

## Usage

Add the "KumaCat" widget to any bar from Settings -> Bar -> Add Widget. Select the widget to toggle an attached telemetry HUD panel featuring:
- A live synchronized runner header with **Favorite (Star)** pinning, a **Random Runner (Shuffle)** button, and a direct shortcut to plugin settings.
- A clickable **CPU / RAM / GPU** telemetry strip: click any stat cell to switch which metric drives the runner on the fly (click the active CPU cell again when a CPU temperature sensor is present to toggle between CPU usage and CPU temperature).
- A searchable, filterable **79-runner gallery** (Favorites star tab, `All`, `Animals`, `Fun`): search by name, ID, color, or upstream tag (`animal`, `dog`, `fantasy`, `fitness`, `human`, `mechanism`, `object`). Pinned favorites float to the top in the default `All` view. Click any tile to switch runners immediately.

Select anywhere outside the panel to dismiss it.

The panel can also be toggled directly over IPC:

```sh
noctalia msg panel-toggle mhdomer/kumacat:panel
```

## Settings

All settings live in Plugin Settings (accessible from Settings -> Plugins -> KumaCat or the gear icon inside the HUD panel):

| Setting | Type | Default | Description |
| --- | --- | --- | --- |
| `runner_style` | `select` | `classic-cat` | Choose from 57 theme-tinted vector runners (bundled in `fonts/kumacat-v6.ttf`) or 22 full-color runners packed as lossless PNG strikes in `fonts/kumacat-color-v1.ttf` (`american-woodcock`, `blinky-eyes`, `christmas-tree`, `dojo-panda`, `fat-lizard`, `flash-cat`, `fried-shrimp`, `golden-cat`, `han-river`, `hopping-magpie`, `light-stick-dance`, `low-bat`, `neon-snail`, `phoenix`, `pinwheel`, `prism-butterfly`, `spinning-bonfire`, `star-snacker`, `sushi`, `uhooi`, `wall-breaker`, `wave-octopus`). |
| `drive_metric` | `select` | `cpu` | Hardware telemetry stream that drives runner speed (`cpu`, `memory`, `temp`, or `gpu`). |
| `cat_size` | `int` | `24` | Runner height in the bar, in pixels (12 to 48). |
| `speed_multiplier` | `double` | `1.0` | Scale animation speed up or down (0.5x to 2.0x). |
| `max_fps` | `select` | `60` | Optional frame-rate cap (`60`, `40`, `30`, `20`, or `10` FPS) to lower wakeups on battery. |
| `show_metric_percent` | `bool` | `false` | Display the active metric percentage (or temperature in °C) next to the runner. |
| `sleep_enabled` | `bool` | `true` | Pause runner animation after 12 seconds below `sleep_threshold`. |
| `sleep_indicator` | `select` | `zzz` | Show an 8-frame floating cartoon `zZz` vector animation at ~3 FPS while sleeping (`zzz`), or drop to `poll_interval` for a true 0-FPS frame-1 freeze (`none`). |
| `sleep_threshold` | `int` | `5` | Load percentage below which the runner enters idle sleep (0 to 25). |
| `turbo_threshold` | `int` | `75` | Load percentage at which the runner enters turbo sprint pace (50 to 100). |
| `enable_overheat_alert` | `bool` | `true` | Send a desktop notification via `noctalia.notify()` if load stays at or above `turbo_threshold` for 30 seconds. |
| `poll_interval` | `int` | `2` | How often to sample hardware telemetry, in seconds (1 to 10). |
| `cat_color_mode` | `select` | `theme` | Tint monochrome runners, percentage text, and HUD gauges: `theme` (`secondary`), `primary`, `white`, `error`, `rainbow` (Rainbow Rave), or `custom`. |
| `cat_color` | `color` | `#E8A24C` | Custom hex color used when `cat_color_mode` is `custom`. |

## Notes

- **Zero external commands or network calls:** KumaCat reads hardware telemetry exclusively from Noctalia's built-in `noctalia.systemStats()`. No subprocesses are spawned and no network calls are made.
- **Minimal local storage:** Selecting a runner, switching a drive metric, or pinning favorites from the HUD panel writes `selected_runner.txt`, `selected_metric.txt`, or `favorites.txt` inside `noctalia.pluginDataDir()` so panel picks persist across restarts. Changing `runner_style` or `drive_metric` in Plugin Settings clears the corresponding override.
- **Compact two-font asset pipeline:** All 57 monochrome runners and 8 floating `zZz` glyphs live in `fonts/kumacat-v6.ttf` (vector outlines), and all 22 color runners (266 frames) live in `fonts/kumacat-color-v1.ttf` (CBDT/CBLC OpenType font with lossless PNG strikes). The plugin ships in 10 total files with zero loose sprite directories.
- **Smoothed dynamic pacing & idle sleep with 12s grace period:** KumaCat smooths telemetry over a 5-sample rolling window and adjusts `noctalia.setUpdateInterval` directly to the active frame duration (avoiding fixed high-frequency polling loops) while skipping HUD state broadcasts when the panel is closed. When `sleep_enabled` is on and smoothed load stays at or below `sleep_threshold` for 12 continuous seconds, `kumacat.luau` pauses the active runner on frame 1 (with 3% wake hysteresis to avoid idle flicker): `sleep_indicator = "zzz"` animates 8 floating vector `zZz` glyphs at `340ms` (~3 FPS), while `sleep_indicator = "none"` drops straight to `poll_interval` (`2000ms` by default) for a true 0-FPS freeze.
- **GPU power hygiene:** On Noctalia releases supporting explicit GPU monitoring (`noctalia.setGpuMonitoring`, API 46), the bar widget only requests GPU probing when `drive_metric` is set to `gpu`, and the HUD panel requests GPU probing on `onOpen()` and releases it on `onClose()`.
- **Artwork & license credits (`MIT AND Apache-2.0`):**
  - 57 monochrome runner glyph sets (converted from PNG frames into vector outlines inside `fonts/kumacat-v6.ttf`) and 22 color runner glyph sets (packaged as lossless PNG strikes inside `fonts/kumacat-color-v1.ttf`: `american-woodcock`, `blinky-eyes`, `christmas-tree`, `dojo-panda`, `fat-lizard`, `flash-cat`, `fried-shrimp`, `golden-cat`, `han-river`, `hopping-magpie`, `light-stick-dance`, `low-bat`, `neon-snail`, `phoenix`, `pinwheel`, `prism-butterfly`, `spinning-bonfire`, `star-snacker`, `sushi`, `uhooi`, `wall-breaker`, `wave-octopus`): Takuto Nakamura (`@Kyome22`) and contributors, [RunCat RunnerGallery](https://github.com/runcat-dev/RunnerGallery), Apache-2.0 (full text included in `LICENSE`).
  - 8 custom floating `zZz` sleep glyphs in `fonts/kumacat-v6.ttf`: original vector work by Mohamed Makhlouf (`Mhdomer`), MIT.
