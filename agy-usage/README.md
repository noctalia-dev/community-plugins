# Antigravity Usage

Five-hour and weekly Antigravity CLI quota on the bar with inline progress bars and reset countdowns, plus a breakdown panel for every model group.

## Plugin

| Field | Value |
| --- | --- |
| ID | `omertahaoztop/agy-usage` |
| Entries | Bar widget: `bar`; panel: `usage`; service: `poller` |

## Requirements

- `agy` (Antigravity CLI) installed and signed in, available on `PATH` or at `~/.local/bin/agy` (or configured via `agy_path`).

## Usage

1. Enable **Antigravity Usage** in **Settings → Plugins**, or run `noctalia msg plugins enable omertahaoztop/agy-usage`.
2. Add the **Antigravity Usage** widget (`omertahaoztop/agy-usage:bar`) to a bar under **Settings → Bar → Widgets**.
3. Left-click the widget to open the `usage` breakdown panel; right-click to trigger an immediate refresh.

You can also toggle the breakdown panel directly with:

```sh
noctalia msg panel-toggle omertahaoztop/agy-usage:usage
```

![Bar widget](screenshots/bar.webp)

![Usage panel](screenshots/panel.webp)

## Settings

Plugin-level settings live in **Settings → Plugins**; bar layout settings are per widget instance under **Settings → Bar → Widgets**.

| Setting | Type | Default | Description |
| --- | --- | --- | --- |
| `agy_path` | `string` | `""` | Path or binary name for `agy`. When empty, uses `agy` on `PATH` and falls back to `~/.local/bin/agy`. |
| `refresh_interval_sec` | `int` | `300` | Background polling interval in seconds (`60`–`86400`). |
| `warn_percent` | `int` | `70` | Used percentage at or above which the bar and meters switch to `warn_color` (`1`–`99`). |
| `critical_percent` | `int` | `90` | Used percentage at or above which the bar and meters turn red (`1`–`100`). |
| `ok_color` | `select` | `"primary"` | Theme colour role below `warn_percent`: `primary`, `secondary`, `tertiary`, or `on_surface`. |
| `warn_color` | `select` | `"secondary"` | Theme colour role at or above `warn_percent`: `secondary`, `tertiary`, `error`, or `primary`. |
| `display_mode` | `select` | `"remaining"` | Whether the bar widget, tooltips, and panel show `remaining` or `used` quota. |
| `group` | `string` | `"Gemini"` | Substring of the model group name shown on the bar (for example `Gemini` or `Claude`). |
| `bar_mode` | `select` | `"both"` | Windows displayed on the bar: `both`, `tightest`, `5h`, `weekly`, or `none` (icon only). |
| `show_icon` | `bool` | `true` | Show the Google icon before the quota meters. |
| `show_window_labels` | `bool` | `true` | Show the `5h` and `wk` labels before each bar. |
| `show_bar` | `bool` | `true` | Draw an inline progress bar for each window. |
| `bar_width` | `int` | `44` | Width in pixels of each horizontal progress bar (`24`–`80`, horizontal bar only). |
| `show_percent` | `bool` | `true` | Show the percentage next to each bar. |
| `show_reset` | `bool` | `true` | Show `↻ <time>` reset countdowns next to consumed windows (horizontal bar only). |

## IPC

Toggle the breakdown panel or request an immediate background refresh:

```sh
noctalia msg panel-toggle omertahaoztop/agy-usage:usage
noctalia msg plugin omertahaoztop/agy-usage:poller all refresh
```

## Notes

- **Spawned process:** The `poller` service executes `agy usage --json` directly as argv (no shell) on the configured interval and on demand. Reading account quota via `agy usage` spends no quota tokens.
- **Filesystem and network:** The plugin writes no files, stores no credentials, and makes no direct network requests.
- **Compositor support:** Tested on Hyprland with Noctalia v5.7.0; uses standard bar widget, panel, and service APIs only.
