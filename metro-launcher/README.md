# Metro Launcher

A hybrid Windows 7 / Windows 8.1 style launcher for Noctalia Shell. It provides a searchable app list on the left and a fixed-slot tile grid on the right.

## Plugin

| Field | Value |
| --- | --- |
| ID | `dae/metro-launcher` |
| Entries | Bar widget: `metro`; panel: `mlauncher`; launcher provider: `apps` |
| Launcher Prefix | `/m` |

## Requirements

- `python3` is used to scan desktop entries and AppImage files in the background.
- `gtk-launch` is used to launch desktop applications.

## Usage

Add the bar widget `dae/metro-launcher:metro` to your bar to toggle the launcher.

The launcher provider also appears in Noctalia's normal launcher search (`include_in_global_search = true`). You can also use the `/m` prefix to search apps from this plugin.

Open the panel from a command/keybind:

```sh
noctalia msg panel-toggle dae/metro-launcher:mlauncher
```

Example Umbriel bind:

```toml
"Mod+D" = { action = "spawn noctalia msg panel-toggle dae/metro-launcher:mlauncher", repeat = false }
```

### App list (left)

- Type to filter apps.
- Click an app to launch it.
- Drag an app to the tile grid to place it.
- Use `Edit` to open app details (path, name/icon/args overrides, add to tiles, open location, copy path, hide/unhide).
- Use `H` to hide/unhide an app from the list.
- Use `Rescan` to rebuild the app cache.

### Tiles (right)

- Tiles use a fixed-slot grid.
- Click a tile to select it; double-click to launch.
- Drag tiles to move them to a specific slot.
- Use `Arrange` to show empty grid slots.
- Selected tile controls: rename, resize (`S`/`M`/`W`), remove, icon path, launch args, open location.
- `+ Sep row` adds a separator row.

## Settings

| Setting | Type | Default | Description |
| --- | --- | --- | --- |
| `pinned` | string list | `["firefox", "org.kde.dolphin", "kitty", "code", "discord"]` | Legacy/default pinned app IDs used for initial migration when no grid layout exists. |
| `tile_columns` | number | `4` | Number of tile columns in the grid. |
| `max_results` | number | `10` | Maximum number of apps shown in the left list while filtering. |
| `list_action_size` | number | `24` | Size (px) of the small Hide/Edit buttons in the app list. |

## Notes

- App discovery scans common desktop entry locations (`/usr/share/applications`, `/usr/local/share/applications`, `~/.local/share/applications`, Flatpak/Snap export dirs, and XDG data dirs) and AppImages in `~/Applications`, `~/AppImages`, and `~/.local/bin`.
- The plugin writes cache/layout state in its plugin data directory (`apps-cache.json`, `grid.json`, `hidden.json`).
- No network calls are made by the plugin.
- The panel uses `noctalia msg settings-open` for the settings button and toggles the built-in `session` panel for the power button.
