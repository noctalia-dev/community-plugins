# Server Monitor for Noctalia

A [Noctalia](https://github.com/noctalia-dev/noctalia) plugin that monitors a
remote Linux server over SSH: CPU, RAM, temperature, disk, battery and Docker
containers. It ships a **bar widget**, a **desktop card** and a **services
panel** with one-click shortcuts to your homelab (Cockpit, AdGuard, Jellyfin,
qBittorrent…).

![Desktop card](screenshot.png)

## Plugin

| Field | Value |
| --- | --- |
| ID | `pietro/server50` |
| Entries | Bar widget: `widget`; desktop widget: `desktop`; panel: `services`; service: `monitor` |

## Features

- CPU temperature, CPU usage and RAM usage right in the bar (each toggleable)
- Notebook battery (%) on the desktop card, with a progress bar and a red alert
  when it is low
- Configurable accent color (empty = theme colors), with red preserved for alerts
- Tooltip with CPU, RAM (used/total), swap, load, disk (`/` and a data mount, in
  GB and %), running containers and uptime
- Turns red when temperature or RAM pass the configured thresholds
- Shows `?` when the last sample is stale (slow server or stuck poll)
- Left click: opens Cockpit
- Right click: forces a refresh
- Apps button in the bar: opens the services panel
- Configurable service buttons on the card and in the panel
- Explicit `offline` state that keeps the layout, with `—` placeholders and the
  last error in the tooltip
- English translation

## Requirements

- Noctalia with plugin support (`plugin_api = 43`)
- `openssh` on the local machine — the plugin runs `ssh` in batch mode to poll the server
- On the monitored server: `jq` (used by `scripts/server-metrics.sh` to build the JSON snapshot)
- On the monitored server: access to the Docker socket (user in the `docker` group) if you want the container count — otherwise the field shows `—`
- A passwordless SSH key for the configured host (the widget runs without a terminal)

Optional local commands:

- `brave` and `hyprctl` — only used when "Open Cockpit in a dedicated window" is enabled on Hyprland to focus/reuse an existing Cockpit app window. Falls back to `xdg-open` when unavailable.

## Installation

1. Copy the collector to the server and make it executable:

```bash
scp scripts/server-metrics.sh myserver:/usr/local/bin/server-metrics.sh
ssh myserver 'chmod +x /usr/local/bin/server-metrics.sh'
```

2. Install the plugin from the Noctalia plugin store, or clone it into the local
   plugins directory:

```bash
git clone https://github.com/pietrohansel/noctalia-server50 \
  ~/.local/share/noctalia/plugins/server50
```

3. Enable it:

```bash
noctalia msg plugins enable pietro/server50
```

4. Add `server50` to a bar in `~/.local/state/noctalia/settings.toml` (the
   effective file; `~/.config/noctalia/config.toml` is legacy):

```toml
[widget.server50]
type = "pietro/server50:widget"
```

…and include the name in the active bar's `center` list or in a group's
`members`:

```toml
[bar.minimal]
center = [ "group:g2", "server50" ]
```

5. `noctalia msg config-reload`

Then open **Settings → Plugins → Server Monitor** and set `ssh_host` to your
`~/.ssh/config` alias (or `user@ip`), plus `remote_script` and `cockpit_url` if
they differ from the defaults.

## Usage

### Bar widget

Add the `pietro/server50:widget` entry to a bar (see the installation steps).
The bar shows the icon plus the metrics enabled in the widget settings. Left
click opens Cockpit; right click forces a refresh.

### Desktop card

Add the `pietro/server50:desktop` entry in `~/.local/state/noctalia/settings.toml`.
Position and size belong to the host (`box_height`/`box_width = 0` lets the card
grow with its content):

```toml
[desktop_widgets.widget.desktop-widget-0000000000000031]
box_height = 0.0
box_width = 0.0
cx = 1135.0
cy = 351.0
output = "DP-1"
placement_height = 1080.0
placement_width = 1920.0
rotation = 0.0
type = "pietro/server50:desktop"

  [desktop_widgets.widget.desktop-widget-0000000000000031.settings]
  show_containers = true
  show_disk = true
  show_services = true
  show_uptime = true
```

…and register the id in `[desktop_widgets] widget_order`. Then
`noctalia msg config-reload`. You can also drag/resize it with Noctalia's
desktop widget editor.

### Services panel

Open the panel from the apps button (`▦`) next to the bar widget, from **see
all** on the card, or directly:

```sh
noctalia msg panel-toggle pietro/server50:services
```

The panel lists the configured services with icon, name and URL, and also has
**Open Cockpit** and **Refresh now**.

### Service buttons

In **Settings → Plugins → Server Monitor** the controls sit above the catalog:

1. **Button count** — how many card buttons appear (0–12).
2. **Card buttons** — ordered list of names. The list order is the order on the
   card; use the field at the end to add and **×** to remove. Every name must
   exist in the catalog below.
3. **Service buttons** — `name → URL` catalog used by both the buttons and the
   panel.

Example: catalog with AdGuard, Cockpit, Jellyfin, Nextcloud, NPM and
qBittorrent; list `Jellyfin, AdGuard, Cockpit` and count `3` shows exactly those
three, in that order. The rest stays available through **view all**.

The icon is picked from the name (AdGuard → shield, Jellyfin → TV, Nextcloud →
cloud, qBittorrent → download, Cockpit → dashboard; unknown names use `link`).

### Cockpit session

The Cockpit session cookie expires when the window/tab is closed — there is no
"remember me". To avoid logging in on every click, the plugin opens Cockpit in a
**dedicated Brave app window** and, if it already exists, just focuses it:

- the first click opens the window (or reuses an open one);
- later clicks focus the same window, without opening duplicates;
- while the window stays open, the session stays valid.

Disable **Dedicated Cockpit window** (`cockpit_app_window`) to open a regular
browser tab instead.

Known limitations:

- closing the window ends the session (the next click asks for a login again);
- the plugin uses `hyprctl` to focus the window on Hyprland; on other
  compositors it just opens a new `brave --app` window;
- permanent passwordless login would require Cockpit client-certificate
  authentication — possible, but it is a server/browser configuration, not a
  widget tweak.

## Settings

Plugin settings (Settings → Plugins → Server Monitor):

| Key | Default | Purpose |
|---|---|---|
| `ssh_host` | `myserver` | `~/.ssh/config` alias or `user@ip` |
| `remote_script` | `/usr/local/bin/server-metrics.sh` | remote collector |
| `cockpit_url` | `http://localhost:9090` | opened on left click and by the panel button |
| `cockpit_app_window` | `true` | opens Cockpit in a dedicated Brave app window (keeps the login) |
| `poll_seconds` | `10` | poll interval (minimum 3) |
| `warn_temp_c` | `80` | temperature threshold |
| `warn_ram_pct` | `90` | RAM threshold |
| `accent_color` | empty | icon and metric color: hex (`#rrggbb`) or a palette role (empty = theme) |
| `card_button_count` | `6` | how many card buttons to show (0 hides all) |
| `card_buttons` | AdGuard, Cockpit, Jellyfin, Nextcloud, NPM, qBittorrent | names and order of the card buttons |
| `services` | AdGuard, Cockpit, Jellyfin, Nextcloud, NPM, qBittorrent, Seerr | `name → URL` catalog for buttons and panel |

Widget settings (the widget's gear in the bar): `glyph`, `show_temp`,
`show_cpu`, `show_ram`, `show_load`, `show_services`.

Card settings: `show_disk`, `show_battery`, `show_containers`, `show_uptime`,
`show_services`.

### Collector options

`server-metrics.sh` reads the data mount from `DISK_PATH` (default `/srv`). If
your data lives elsewhere, run it with
`DISK_PATH=/mnt/data /usr/local/bin/server-metrics.sh`, or edit the variable at
the top of the script. The snapshot keeps the keys `srv_pct`/`srv_used_gb`
regardless of the path.

## How it works

The plugin has four entries:

| Entry | Role |
|---|---|
| `monitor` (service) | every N seconds runs the collector on the server over SSH and publishes a snapshot into `noctalia.state` |
| `widget` (bar) | reads the snapshot and draws the bar, tooltip and services button |
| `desktop` (desktop widget) | reads the same snapshot and draws the desktop card |
| `services` (panel) | lists the configured services and opens each link in the browser |

The collector is **read-only**: it reads `/proc`, `/sys/class/hwmon`, `df`,
`docker ps` and the battery sysfs entries. It only writes a tiny CPU-usage cache
in `$XDG_RUNTIME_DIR` to compute the usage delta between two reads.

## Snapshot format

```json
{
  "ts": 1796601763106, "host": "myserver", "uptime_s": 124873,
  "load": [0.41, 0.81, 0.61],
  "cpu": { "pct": 8, "temp_c": 44 },
  "ram": { "used_mb": 3220, "total_mb": 7829, "pct": 41 },
  "swap_used_mb": 67,
  "disk": { "root_pct": 7, "root_used_gb": 1, "srv_pct": 33, "srv_used_gb": 127 },
  "battery": { "pct": 93, "status": "Discharging" },
  "containers": { "running": 13, "total": 13 }
}
```

## Troubleshooting

| Symptom | Likely cause |
|---|---|
| `offline` and the tooltip shows `Permission denied (publickey)` | key not authorized, or `from=` pinned to another IP |
| `offline` with a `timeout` | server is down, or `ConnectTimeout` is too short |
| containers `—` | SSH user is not in the `docker` group |
| widget missing from the bar | `server50` is not in the active bar's `members`/`center` |
| service buttons do not appear | `card_button_count = 0`, `show_services = false` in the widget/card settings, or an empty `services` catalog |
| card button opens the wrong place | a name in `card_buttons` does not match the `services` catalog |
| frozen data with `?` | service stopped — `noctalia msg plugins list` |
| panel opens empty | no valid `name → URL` pair in `services` |

If Noctalia refuses to load the plugin, check `noctalia msg plugins list` and
the log at `~/.cache/noctalia/noctalia.log`.

## Notes

- The plugin spawns `ssh` (batch mode) every `poll_seconds` and `jq` locally.
  The remote collector is executed over SSH and never writes to the server
  beyond the CPU cache in `$XDG_RUNTIME_DIR`.
- The Brave app window is spawned only when you click Cockpit and
  `cockpit_app_window` is enabled. Focusing it uses `hyprctl` on Hyprland.
- No data is sent anywhere except to the SSH host you configure.

## License

MIT — see [LICENSE](LICENSE).
