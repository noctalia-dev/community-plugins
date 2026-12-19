# Unified Taskbar

Unified Taskbar puts an icon and title for each open window in your Noctalia bar. It groups windows by workspace, follows their order in the scrolling layout, and lets you switch windows and workspaces without leaving the bar.

## Plugin

| Field | Value |
| --- | --- |
| ID | `jslandau/unified-taskbar` |
| Entries | Bar widget: `taskbar`; service: `niri` |

## Requirements

- Noctalia v5.6.0 or later with plugin API 54 or later, and a horizontal bar.
- **Niri:** a running Niri session with window layout events. Click actions need the `niri` command on Noctalia's trusted `PATH` and access to the Niri socket.
- **Umbriel:** a running Umbriel session with workspace and window events. The plugin uses Noctalia's Umbriel IPC API; it does not require the `umbriel` command.

Noctalia selects the session compositor and owns its event connection. The plugin does not override that choice or fall back to another compositor.

## Usage

1. Enable **Unified Taskbar** in Noctalia's plugin settings, or run `noctalia msg plugins enable jslandau/unified-taskbar` after adding a source that contains it.
2. In the horizontal bar editor, add **Unified Taskbar** (`jslandau/unified-taskbar:taskbar`). The `niri` service starts automatically and serves whichever compositor you selected; it is not a separate widget.
3. Click a window to focus it, or click a workspace label to switch to that workspace on the bar's output. If you're short on space, the taskbar switches to icons only, then shows previous and next controls as needed.

## Settings

Settings apply per widget. Distances are in logical pixels.

| Setting | Type | Default | Description |
| --- | --- | --- | --- |
| `max_width` | Integer | `800` | Taskbar width cap (160–4096 px). It does not measure the space left by neighboring widgets. |
| `item_width` | Integer | `160` | Preferred total width of each window pill (64–400 px), including its icon and padding. |
| `item_gap` | Integer | `4` | Gap between window pills in a workspace (0–24 px). |
| `workspace_gap` | Integer | `6` | Gap between workspace groups (0–24 px). |
| `min_title_width` | Integer | `40` | Minimum space for each title (24–100 px). Below this threshold all windows switch to icons only. |
| `workspace_label_mode` | Select | `numerical` | Show the workspace index (`numerical`), the first code point of its name (`initial`), or its full name (`fullname`). Unnamed workspaces use their index; long names can be shortened. |

## Notes

- **Commands:** The service uses `noctalia.compositor.subscribe` rather than starting a subscriber process. Niri clicks can run `niri msg action focus-window --id <id>`, `niri msg action focus-workspace <name-or-index>`, or `niri msg action focus-monitor <output>` with direct arguments, not shell interpolation. The Niri monitor-then-workspace fallback is not atomic: a concurrent focus or workspace change can affect the result. Umbriel clicks use `noctalia.umbriel.action`, with workspace switches scoped to the bar's output.
- **Local data:** The plugin reads compositor window titles, application IDs, workspace and output details, layout and focus state, and displays relevant titles on the current output. It makes no network requests, writes no files, and does not log window titles or raw compositor events.
- **Recovery:** Noctalia reconnects a dropped subscription. While waiting for fresh workspace and window data, the taskbar disables actions against the old state. Disable and re-enable Unified Taskbar if the session does not recover.
- **Layout:** Vertical bars are unsupported. If a crowded bar hides nearby widgets, lower `max_width`. Leave widget scale at 1.0 and use font scale for larger text if Noctalia's hover outline does not line up.
