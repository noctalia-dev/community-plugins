# Status Window

![Status Window](thumbnail.webp)

A manhwa-style RPG `[ STATUS ]` HUD for Noctalia v5 that turns real-life daily quests, one-off tasks, and habits into level-ups, custom stat growth, a glowing spider radar chart, and a 16-week consistency heatmap.

## Plugin

| Field | Value |
| --- | --- |
| ID | `ebadshelby/status-window` |
| Entries | Bar widget: `bar`; panel: `panel`, `settings`; layer: `banner`; service: `engine` |

## Requirements

- `python3` on `PATH` (used for optional helper scripts: Radar View chart rendering, avatar center-cropping, and JSON backup/restore dialogs).
- Optional: Python **Pillow** (`python3-pillow`) for **Radar View** and custom profile pictures (Bars View and all quest/habit/activity features work without Pillow).
- Optional: `xdg-desktop-portal` (via `python3-gobject`), `zenity`, or `kdialog` for desktop file picker dialogs when choosing an avatar or exporting/importing backups.

## Usage

Add the `bar` widget from Noctalia's bar widget picker.

- **Left-click `bar` widget:** Toggle the main Status Window (`panel`) with 4 tabs:
  - **STATUS:** Rank-framed avatar portrait (click to open Settings), player name, color-coded `E → SSS` rank, XP bar, Daily Quest progress (`Quest Cleared!` / `Rest Day`), and **Bars View** or **Radar View** (with dashed weekly-growth outline).
  - **QUESTS:** Scheduled **Daily Quests** (`Every Day`, `Weekdays`, `Weekends`, or custom `M–S` active days with midnight auto-reset, Daily Clear Bonus, and optional `[FATIGUED]` penalty) and **One-Off Quests**. Supports Main (`100%`) + Sub (`+30%`) multi-stat XP, `E → SSS` fixed difficulty XP, drag-to-reorder, 2-tap delete safety, and exact undo rollback.
  - **HABITS:** Pass (`✓`) and Fail (`−`) habit tracking that rewards completions or deducts XP/stat progress on slips (even from `0`), with drag-to-reorder and 2-tap delete safety.
  - **ACTIVITY:** 16-week consistency heatmap synced to your chosen theme, **Last 7 Days by Stat** level gains, and clickable days showing every completed quest, habit, and failed habit on that day.
- **Right-click `bar` widget:** Toggle the unified `[ SETTINGS ]` panel (`settings`) with **GENERAL** (Profile Name & Picture with Square/Circle and Top/Center/Bottom crop alignment, Bars/Radar View, Taskbar Display Text/Icon/Both + icon picker, 5 HUD Color Schemes including Native, Alert Banners, Sound Chimes, Daily Fatigue toggle, Export/Import JSON Backup, Reset Progress) and **STATS** (add, edit, drag-to-reorder, or remove custom real-life stats).
- **Floating Alert Banner (`banner`):** Automatically appears click-through at the top center when you level up, clear all daily quests, or enter `[FATIGUED]` status.
- **Background Service (`engine`):** Runs midnight daily resets, cross-entry state sync, and IPC handlers automatically while the plugin is enabled.

You can also toggle either panel directly or bind them in your compositor:

```sh
noctalia msg panel-toggle ebadshelby/status-window:panel
noctalia msg panel-toggle ebadshelby/status-window:settings
```

## IPC

The background service (`engine`) exposes optional IPC actions for testing, keybinds, or automation:

```sh
# Preview the floating [ LEVEL UP! ] alert banner
noctalia msg plugin ebadshelby/status-window:engine all test-banner

# Set a custom profile picture directly from a local image path
noctalia msg plugin ebadshelby/status-window:engine all set-avatar ~/Pictures/avatar.png

# Trigger a manual daily reset check
noctalia msg plugin ebadshelby/status-window:engine all reset-daily

# Grant test XP (optionally targeting a stat code, e.g. 50:SKL)
noctalia msg plugin ebadshelby/status-window:engine all grant-xp 50:SKL
```

## Notes

- **Network access:** None. All state, images, and audio chimes are strictly local.
- **Files written:** Stores progress in `state.json` (plus `state.pre_import.json` before importing a backup), rendered radar charts (`radar_*.png`), and cropped avatars (`avatar_*.png`) inside Noctalia's plugin data directory (`noctalia.pluginDataDir()`). Exported backups are written only to the path chosen by the user.
- **Spawned processes:** Runs `python3` only on demand for three bundled scripts:
  - `scripts/render_radar.py`: renders the anti-aliased radar chart PNG when Radar View is enabled and stats/theme change.
  - `scripts/pick_avatar.py`: opens the desktop file chooser (`xdg-desktop-portal`, `zenity`, or `kdialog`) and crops the selected image (`Top` / `Center` / `Bottom` alignment) into a `192×192` Square or Circle PNG.
  - `scripts/backup_state.py`: opens the desktop file chooser to export or validate/import `state.json`.
- **Rank difficulty XP:** Fixed tiers `E = 10`, `D = 20`, `C = 35`, `B = 60`, `A = 100`, `S = 150`, `SS = 200`, `SSS = 300`. The first selected stat (Main) gains `100%` of the task's Rank XP and each additional Sub stat gains `+30%`; every `30` stat XP raises that stat by `+1`.
