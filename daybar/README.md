# daybar

Local-first daily activity tracker for **Noctalia Shell v5+** (`plugin_api = 31`).  
Track your daily study and work sessions right from the top bar with a **100% native stacked bar chart**, live second-by-second breakdown, and one-click session controls — zero external dependencies, zero SVG redraw flicker, and restart-safe persistence.

![daybar preview](thumbnail.webp)

## Features

- **Top Bar Widget (`widget.luau`)**
  - Shows status icon (`play` / `pause` / `stop`), active activity name, and live `HH:MM:SS` session clock.
  - **Left click**: Toggle the 2-column tracker panel.
  - **Right click**: Quick pause / resume the current session.
  - Updates every `1s` only while `RUNNING` (`15s` when `PAUSED`/`IDLE`) and syncs instantly via `noctalia.state`.
- **Two-Column Panel (`panel.luau`)**
  - **Left column**: 100% native proportional **stacked bar chart** (`ui.row` + `ui.box`, no SVG, no disk writes while ticking) with theme-harmonized colors, hover tooltips, and a live per-activity breakdown list with mini progress bars and real-time durations.
  - **Right column**:
    - `+ add activities` inline input (up to 8 activities, empty/duplicate validation).
    - Deterministic `start` / `resume`, `pause`, and `stop` controls.
    - Single-selection activity list with clear active highlight, today's live duration per activity, and inline remove confirmation (`×`).
    - Clicking a different activity while a session is running/paused automatically stops & saves the previous session before selecting the new one.
- **Deterministic & Restart-Safe Storage**
  - Saves timestamps as Unix epoch seconds inside `noctalia.pluginDataDir()/data.json` using atomic temp-file writes (`data.json.tmp` → `data.json`).
  - Reloading Noctalia or Niri never resets an active session.
  - Automatically splits sessions crossing local midnight (`00:00`) into separate `daily_logs` entries.

## Requirements

- **Noctalia Shell v5+** (`plugin_api = 31` or newer).
- No external CLI tools, Python, or network access required.

## Installation

### From Community Plugins

1. Enable **daybar** (`zharfanfw/daybar`) in **Settings → Plugins**.
2. Open **Settings → Bar**, choose a section (`left`, `center`, or `right`), and add **`zharfanfw/daybar:widget`**.

### Local Development

```bash
mkdir -p ~/.local/share/noctalia-local-plugins
ln -sfn /path/to/daybar ~/.local/share/noctalia-local-plugins/daybar

noctalia msg plugins source add dev path ~/.local/share/noctalia-local-plugins
noctalia msg plugins update dev
noctalia msg plugins enable zharfanfw/daybar
```

Add `zharfanfw/daybar:widget` to your bar via **Settings → Bar**.

## Keybind / IPC

Toggle the panel from any compositor keybind (e.g. Niri):

```bash
noctalia msg panel-toggle zharfanfw/daybar:panel
```

Example Niri binding:

```kdl
Mod+Shift+T { spawn "noctalia" "msg" "panel-toggle" "zharfanfw/daybar:panel"; }
```

## Controls Reference

| Context | Action | Result |
| --- | --- | --- |
| Bar widget | Left click | Toggle the `daybar` panel |
| Bar widget | Right click | Pause / resume active session (opens panel if idle) |
| Panel | Click activity | Select activity (stops & commits current session if switching) |
| Panel | `start` / `resume` | Start or resume selected activity |
| Panel | `pause` | Commit elapsed seconds and pause current session |
| Panel | `stop` | Commit elapsed seconds and return to `IDLE` |
| Panel | `+ add activities` | Add a new activity (max 8, case-insensitive unique) |
| Panel | `×` | Remove activity (inline confirmation, commits if active) |

## Data Format

Stored at `noctalia.pluginDataDir()/data.json`:

```json
{
  "activities": ["anki", "reading", "listening", "passive listening"],
  "selected_activity": "anki",
  "active_session": {
    "activity": "anki",
    "state": "running",
    "started_at": 1798109195,
    "accumulated_sec": 0
  },
  "daily_logs": {
    "2026-12-24": {
      "anki": 2700,
      "reading": 3600
    }
  }
}
```

## Side Effects & Privacy

- **Network requests**: None.
- **External processes spawned**: None (pure Luau).
- **Filesystem writes**: Only `data.json` (and temporary `data.json.tmp` during atomic rename) inside `noctalia.pluginDataDir()`.

## Project Structure

```text
daybar/
├── plugin.toml           # Noctalia v5 manifest (widget + panel)
├── widget.luau           # Top bar widget entry
├── panel.luau            # 2-column native UI panel entry
├── lib/
│   └── tracker.luau      # State machine, atomic JSON storage, midnight split, formatters
├── translations/
│   └── en.json           # English translation bundle
├── thumbnail.webp        # Store preview image (960x540)
├── LICENSE               # MIT License
└── README.md
```

## Development & Lint

```bash
noctalia plugins lint .
```

## License

MIT — see [LICENSE](LICENSE).
