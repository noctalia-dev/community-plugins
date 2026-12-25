# daybar

Local-first daily activity tracker for **Noctalia Shell v5+** (`plugin_api = 43`).
Track daily study and work sessions from the top bar with a 100% native stacked
bar chart, live second-by-second breakdowns, and one-click session controls —
zero external dependencies, zero SVG redraw flicker, and restart-safe storage.

![daybar preview](thumbnail.webp)

## Plugin

| Field | Value |
| --- | --- |
| ID | `zharfanfw/daybar` |
| Entries | Bar widget: `widget`; panel: `panel` |

## Usage

### Enable and add to the bar

1. Enable **daybar** (`zharfanfw/daybar`) in **Settings → Plugins**.
2. Open **Settings → Bar**, choose a section (`left`, `center`, or `right`), and add **`zharfanfw/daybar:widget`**.

For local development:

```sh
mkdir -p ~/.local/share/noctalia-local-plugins
ln -sfn /path/to/daybar ~/.local/share/noctalia-local-plugins/daybar

noctalia msg plugins source add dev path ~/.local/share/noctalia-local-plugins
noctalia msg plugins update dev
noctalia msg plugins enable zharfanfw/daybar
```

### Toggle the panel via IPC or keybind

```sh
noctalia msg panel-toggle zharfanfw/daybar:panel
```

Example Niri binding:

```kdl
Mod+Shift+T { spawn "noctalia" "msg" "panel-toggle" "zharfanfw/daybar:panel"; }
```

### Controls

| Context | Action | Result |
| --- | --- | --- |
| Bar widget (`widget`) | Left click | Toggle the `daybar` panel |
| Bar widget (`widget`) | Right click | Pause / resume active session (opens panel if idle) |
| Panel (`panel`) | Click activity | Select activity (stops and commits previous session if switching) |
| Panel (`panel`) | `start` / `resume` | Start or resume selected activity |
| Panel (`panel`) | `pause` | Commit elapsed seconds and pause current session |
| Panel (`panel`) | `stop` | Commit elapsed seconds and return to `IDLE` |
| Panel (`panel`) | `+ add activities` | Add a new activity (max 8, case-insensitive unique) |
| Panel (`panel`) | `+ time` | Log manual duration to the selected activity (`45`, `45m`, `1h 30m`, `1:30`, `90s`) |
| Panel (`panel`) | `×` | Remove activity (inline confirmation, commits if active) |

## Notes

- **Network requests:** None.
- **External processes:** None (pure Luau).
- **Filesystem writes:** Only `data.json` (and temporary `data.json.tmp` during atomic rename) inside `noctalia.pluginDataDir()`.
- **Restart-safe & midnight-aware:** Active sessions persist Unix epoch timestamps in `data.json`, so reloading Noctalia or Niri never resets a running timer. Sessions crossing local midnight (`00:00`) split automatically across `daily_logs` entries.
- **License:** MIT — see [LICENSE](LICENSE).
