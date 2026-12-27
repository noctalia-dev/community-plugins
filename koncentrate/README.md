# Koncentrate

Koncentrate combines a customizable Pomodoro timer with a grouped To-Do list in one cohesive workspace across your Noctalia status bar, attached popup panel, and desktop.

## Plugin

| Property | Value |
| :--- | :--- |
| Plugin ID | `ram-gold/koncentrate` |
| Service entry | `service` |
| Bar widget entry | `widget` |
| Panel entry | `panel` |
| Desktop widget entry | `desktop` |
| Panel command | `noctalia msg panel-toggle ram-gold/koncentrate:panel` |

## Usage

### Pomodoro Timer

- Switch between **Pomodoro**, **Short Break**, and **Long Break** directly from the phase pills at the top.
- Adjust the active countdown on the fly with **+1** and **-1** minute controls, reset the current phase, or skip ahead to the next phase.
- Choose between the **Circle** progress ring and the **Progress Bar** timer layout in plugin settings.
- Receive an optional chime sound (bundled chime or custom audio path) and desktop notification whenever a phase completes.
- Left-click the bar widget to toggle the popup panel, or right-click the bar widget to play or pause immediately.

### To-Do List

- Add standalone tasks or organize tasks inside collapsible groups with per-group completion badges.
- Click any task or group title to rename it, and optionally pick a due date using the built-in quick-pick pills and month calendar.
- Right-click any task or group in the panel to pick from 12 color tags, edit, toggle completion, or delete.
- Drag items by their grip handle to reorder tasks and groups, or drop a task directly onto a group to nest it inside.
- Click the trash button in the footer to clear all completed tasks at once.

## Settings

| Setting | Description | Default |
| :--- | :--- | :--- |
| `timer_style` | Display timer as a circular ring (`circle`) or horizontal bar (`progress_bar`). | `circle` |
| `focus_time` | Focus session duration in minutes (1–120). | `25` |
| `short_break_time` | Short break duration in minutes (1–60). | `5` |
| `long_break_time` | Long break duration in minutes (1–120). | `15` |
| `number_of_sessions` | Number of focus sessions before a long break (1–10). | `5` |
| `play_chime` | Play an audio chime when a phase finishes. | `true` |
| `chime_path` | Plugin-relative or absolute path to a custom chime audio file. | `assets/chime.mp3` |
| `show_notifications` | Send a desktop notification when each phase finishes. | `true` |
| `bar_style` (bar widget) | Display the bar indicator as a circular ring (`circle`), horizontal progress bar (`progress_bar`), or hide it (`none`). | `circle` |
| `show_time` (bar widget) | Show the countdown text beside the bar indicator. | `true` |
| `panel_height` (panel) | Height of the popup panel in pixels (400–860). | `580` |
| `widget_width` / `widget_height` (desktop widget) | Customize desktop widget width (260–720 px) and height (380–960 px). Background opacity, padding, and corner radius are controlled by Noctalia's desktop widget editor. | `320` / `540` |

### IPC Commands

Control the background timer service from keybinds or scripts:

```sh
noctalia msg plugin ram-gold/koncentrate:service all toggle
noctalia msg plugin ram-gold/koncentrate:service all reset
noctalia msg plugin ram-gold/koncentrate:service all skip
noctalia msg plugin ram-gold/koncentrate:service all add-minute
noctalia msg plugin ram-gold/koncentrate:service all sub-minute
noctalia msg panel-toggle ram-gold/koncentrate:panel
```

## Notes

- Tasks and groups are persisted locally in `tasks.json` inside Noctalia's plugin data directory (`noctalia.pluginDataDir()`).
- Koncentrate makes no network requests and spawns no external processes.
- Popup panel width is set in the panel manifest (`320` px); popup panel height and desktop widget width/height are configurable in Settings.
