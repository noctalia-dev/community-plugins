# Suy Play

Provides a bar widget and interactive media control panel for Noctalia Shell to view playback metadata and control MPRIS media players.

## Plugin

| Field | Value |
| :--- | :--- |
| ID | `killerwink/suy-play` |
| Entries | Bar widget: `suy-play`; panel: `panel` |

## Requirements

Install `python3` and `playerctl` on `PATH`.

## Usage

Add the `suy-play` widget to your bar configuration, or toggle the media control panel directly via IPC:

```bash
noctalia msg panel-toggle killerwink/suy-play:panel
```

## Settings

| Setting | Type | Default | Description |
| :--- | :--- | :--- | :--- |
| *(Check your `plugin.toml` `[settings]` keys and list them here)* | | | |

## Notes

Uses `mediactl.py` to communicate with active MPRIS players.

