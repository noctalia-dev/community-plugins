# FocusBoard

![FocusBoard](thumbnail.webp)

A minimal, zero-dependency productivity hub for Noctalia v5 combining multi-board **TODO / DOING / DONE** Kanban boards, recurring daily habits, countdown timers, and a 30-week GitHub-style consistency heatmap.

## Plugin

| Field | Value |
| --- | --- |
| ID | `ebadshelby/focusboard` |
| Entries | Bar widget: `bar`; panel: `panel`; service: `engine` |

## Usage

Add the `bar` widget from Noctalia's bar widget picker.

- **Left-click `bar` widget:** Toggle the main FocusBoard panel (`panel`) on the **Board** tab:
  - **Board (`TODO`, `DOING`, `DONE`):** Drag and drop tasks within or across columns, click `+ Add task` to capture inline, click a task to edit subtasks, Markdown notes, tags, or set a target date/time countdown (`18h`, `3d`, auto-cleared when moved to `DONE`). Use `+` next to the board title to create and switch between multiple boards. `DONE` keeps your 5 latest completions visible (`Show N more`), plays a subtle chime, and archives completed tasks into Heatmap history.
  - **Daily & Activity:** Track recurring daily habits (`Every day`, `Weekdays`, `Weekends`, or custom `M–S`) with optional checkable checklist items (click any habit to add items), drag-to-reorder, midnight auto-reset, and off-day-aware streaks. Inspect past completions on the clickable 30-week consistency heatmap and restore archived tasks back to `TODO`.
  - **Settings (`⚙`):** Manage boards (rename, switch, create, delete), toggle **Show subtasks on board**, **Show task count in bar**, and **Completion sound**, manage theme-native Category Tags, Export/Import local backups, or **Reset All Data**.
- **Right-click `bar` widget:** Open FocusBoard directly on the **Daily & Activity** tab.
- **Background service (`engine`):** Runs midnight daily habit resets, auto-archiving of old `DONE` tasks, one-shot countdown expiry notifications, bar summary sync, and IPC handlers automatically while the plugin is enabled.

Toggle the panel directly or bind it in your compositor:

```sh
noctalia msg panel-toggle ebadshelby/focusboard:panel
```

## Settings

| Setting | Type | Default | Description |
| --- | --- | --- | --- |
| `wip_limit` | `int` | `3` | Soft task limit on `DOING` before highlighting the counter (`0` disables). |
| `auto_archive_done` | `select` | `midnight` | Automatically move completed tasks from `DONE` into Heatmap history: `midnight`, `week` (7 days), or `manual`. |
| `confirm_delete` | `bool` | `true` | Require a second confirmation tap before deleting tasks, habits, tags, or boards. |
| `bar_display` *(widget)* | `select` | `counts` | Bar capsule display mode: `counts` (`active · daily`), `doing` (top active task), or `icon` (icon only). |

## IPC

The background service (`engine`) exposes optional IPC commands for keybinds or scripts:

```sh
# Toggle FocusBoard panel
noctalia msg plugin ebadshelby/focusboard:engine all toggle

# Open directly on the Daily & Activity tab
noctalia msg plugin ebadshelby/focusboard:engine all toggle-daily

# Quick-add a task to TODO on the active board (or "Title | column | tag")
noctalia msg plugin ebadshelby/focusboard:engine all add "Fix weak humidifier"
noctalia msg plugin ebadshelby/focusboard:engine all add "Turn website live | doing | WORK"

# Mark an active task done by title substring
noctalia msg plugin ebadshelby/focusboard:engine all done "humidifier"

# Toggle a daily habit by title substring
noctalia msg plugin ebadshelby/focusboard:engine all habit "Deep Coding"

# Archive all DONE tasks into Heatmap history now
noctalia msg plugin ebadshelby/focusboard:engine all archive-done

# Force a midnight rollover check
noctalia msg plugin ebadshelby/focusboard:engine all reset-daily
```

## Notes

- **External dependencies:** None. 100% pure Luau using native Noctalia UI components, theme color roles, and built-in PipeWire audio (`noctalia.sound`).
- **Network access:** None. All state is stored locally.
- **Files written:** Persists board/habit/activity data atomically to `state.json` (plus per-card `sub_<cardId>.json` sidecar files when total subtasks exceed 250, and `state.pre_import.json` before importing a backup) inside `noctalia.pluginDataDir()`. Exported backups are written only to the user-chosen path.
- **Spawned processes:** None.
- **Heatmap weighting:** Daily habit = `1`, Subtask = `1`, Completed task = `2`. Undoing a habit/subtask or moving a task back out of `DONE` removes that activity entry cleanly.
