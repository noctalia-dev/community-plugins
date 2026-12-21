# joseloflores/updates-debian

Debian system, backports, and Flatpak update monitor for **Noctalia Shell** — bar widget with counter and a panel to apply updates.

[![Noctalia Plugin](https://img.shields.io/badge/Noctalia-Plugin-blue?logo=wayland)](https://noctalia.dev/plugins/community/updates-debian)
[![Plugin API](https://img.shields.io/badge/API-43-green)](https://docs.noctalia.dev/noctalia/plugins/)
[![Debian 13](https://img.shields.io/badge/Debian-13%20(trixie)-red?logo=debian)](https://www.debian.org/)
[![License: MIT](https://img.shields.io/badge/License-MIT-yellow.svg)](LICENSE)

## Plugin

| Field | Value |
| --- | --- |
| ID | `joseloflores/updates-debian` |
| Bar widget | `updates` (type `joseloflores/updates-debian:updates`) |
| Panel | `panel` |
| Service | `service` |

Open the panel directly or bind it in your compositor:

```sh
noctalia msg panel-toggle joseloflores/updates-debian:panel
```

## Features

- **Bar widget** showing the total number of pending updates (`.deb` system + `.deb` backports + Flatpak)
- **Tooltips** with per-source breakdown (system / backports / Flatpak)
- **Notifications** when new updates are detected
- **Panel** to review and apply updates:
  - Update system (apt)
  - Update backports
  - Update Flatpak
  - Update everything at once
- Configurable check interval, auto-confirm (`-y`), optional terminal override, and per-source toggles
- Auto-detects the default terminal via Noctalia (`noctalia.runInTerminal`)
- Works on **Debian 13 (trixie)**; update the backports suite name for **Debian 14 (forky)**

## Installation

### From the community-plugins repository

Add the community source in **Settings → Plugins → Add source** (or it is already added by default):

```toml
[[plugins.source]]
name = "community"
kind = "git"
location = "https://github.com/noctalia-dev/community-plugins"
enabled = true
```

Then enable `joseloflores/updates-debian` and add the widget `joseloflores/updates-debian:updates` to your bar.

### Local development / manual install

Clone this repo (or copy the `joseloflores/updates-debian/` folder) into:

```
~/.local/share/noctalia/plugins/updates-debian/
```

Then:

```bash
noctalia msg plugins update
noctalia msg plugins enable joseloflores/updates-debian
noctalia msg config-reload
```

Add the widget to your bar via **Settings → Bar → Bar Widgets**, or manually in your bar TOML:

```toml
[bar.default]
end = ["...", "updates"]

[widget.updates]
type = "joseloflores/updates-debian:updates"
```

## Requirements

- `apt-get` (Debian)
- `flatpak` (optional; disabled if missing)
- `sudo` (for `apt update` refresh and applying updates)
- Noctalia Shell v5 (plugin API 14+)

## Settings

Open **Settings → Plugins → joseloflores/updates-debian** to change these:

| Setting | Type | Default | Description |
|---------|------|---------|-------------|
| `enable_system` | bool | `true` | Check `.deb` updates from the main repository |
| `enable_backports` | bool | `true` | Check `.deb` updates from backports |
| `backports_suite` | string | `trixie-backports` | Backports suite name (`forky-backports` on Debian 14) |
| `enable_flatpak` | bool | `true` | Check and manage Flatpak updates |
| `interval_minutes` | int | `30` | Automatic check interval (5–720 minutes) |
| `notify_on_updates` | bool | `true` | Show a notification when updates appear |
| `terminal` | string | `""` (auto-detect) | Terminal used to apply updates; empty uses Noctalia terminal discovery |
| `auto_yes` | bool | `true` | Pass `-y` to apt/flatpak (no confirmation prompts) |

## Usage

- **Click** the bar widget → opens the updates panel
- **Right-click** → manual re-check
- **Panel buttons** → apply system, backports, Flatpak, or all updates in a terminal window

## Widget-only mode

If you only want the counter without the panel, disable `enable_flatpak` / `enable_backports` and ignore the panel entry. The widget still shows the total count and notifications.

## Project structure

```
joseloflores/updates-debian/
├── plugin.toml       # Manifest (id, settings, service, panel, widget)
├── service.lua       # Update-check and apply logic (singleton)
├── panel.lua         # Updates panel UI (declarative)
├── widget.luau       # Bar widget (counter + tooltip)
├── scripts/
│   ├── check-updates.sh   # Counts apt + backports + flatpak updates
│   └── upgrade.sh         # Applies updates in a terminal
├── translations/
│   ├── en.json
│   └── es.json
└── README.md
```

## Contributing

Issues and pull requests are welcome. Please keep `plugin_api` aligned with the Noctalia release you target (API 43 = Noctalia v5.x).

## License

[MIT](LICENSE)

---

Made for [Noctalia Shell](https://noctalia.dev/) by [JoseloFlores](https://github.com/JoseloFlores).
