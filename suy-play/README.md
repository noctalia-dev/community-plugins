# Suy Play

Media control widget/panel plugin for **Noctalia Shell v5**.

## Plugin ID
`killerwink/suy-play`

## Features
- Bar controls: **previous**, **play**, **pause**, **next**
- Current media thumbnail (artwork) in the bar when available (MPRIS)
- Panel with player selection, title/artist, artwork thumbnail, and repeat/loop control
- Controls system **MPRIS** players (music apps, browser tabs with media, etc.)
- Supports remote player control via **KDE Connect** (`mprisremote`) when available

## Requirements
- `python3` (runs `mediactl.py`)
- `gdbus` (DBus calls to MPRIS / KDE Connect)
- `busctl` (lists MPRIS/KDE Connect bus names)
- A running user D-Bus session (standard on desktop sessions)

External script used by the plugin:
- `mediactl.py` (included in this plugin directory)

## IPC Commands
Toggle/open the panel:
```bash
noctalia msg panel-toggle killerwink/suy-play:panel
```

Plugin management:
```bash
noctalia msg plugins enable killerwink/suy-play
noctalia msg plugins disable killerwink/suy-play
```

## Usage
- Click the artwork/music icon in the bar to open/close the panel.
- Use the bar buttons for previous/play/pause/next.
- Use the panel to select a player, control playback, and toggle repeat (MPRIS loop).

## Notes
- Repeat/loop cycling works for MPRIS players that expose `LoopStatus`.
- KDE Connect control depends on the remote device MPRIS plugin being active.
- Some players do not expose artwork URLs; in that case the music icon fallback is shown.
