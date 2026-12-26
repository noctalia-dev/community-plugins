# Zoombriel

Zoombriel toggles and controls the native GPU desktop zoom of the Umbriel Wayland compositor directly from your Noctalia bar.

## Plugin

| Field | Value |
| :--- | :--- |
| ID | `abrasion66/zoombriel` |
| Entries | Bar widget: `zoom` |

## Requirements

Install and run the `umbriel` Wayland compositor with Noctalia IPC enabled (`noctalia.umbriel.action`).

## Usage

Add the `zoom` widget (`abrasion66/zoombriel:zoom`) to a Noctalia bar:

- **Left-click:** Toggle desktop zoom on or off (`search-off` when disabled, `search` when active), restoring your last used zoom level.
- **Global shortcuts:** On enable, Zoombriel automatically registers `Mod+Ctrl+WheelUp` (zoom in), `Mod+Ctrl+WheelDown` (zoom out), and `Mod+Ctrl+0` (toggle) in your Umbriel configuration, and removes them cleanly when disabled or uninstalled.

## Notes

Zoombriel reads and updates `~/.config/umbriel/config.toml` (or `umbriel.conf`) within `# BEGIN ZOOMBRIEL` / `# END ZOOMBRIEL` markers to manage global zoom keybinds, and triggers `reload-config` via `noctalia.umbriel.action`.
