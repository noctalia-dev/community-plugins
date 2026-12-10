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
- `xdg-open` is used to launch games (protocol URLs) imported from alexander/game-launcher's cache.
- `cc` is used only by the **Scan games** button to build alexander/game-launcher's scanner binary on first use, if it has not been built yet.

## Usage

Add the bar widget `dae/metro-launcher:metro` to your bar to toggle the launcher.

The launcher provider also appears in Noctalia's normal launcher search (`include_in_global_search = true`). You can also use the `/m` prefix to search apps from this plugin. It works on a fresh install too: if no app cache exists yet, it starts the same background scan the panel uses (`scan_apps.py`) and refreshes its results when the scan finishes. It also reloads the cache when it changes on disk, so a panel **Scan apps** is picked up by `/m` without reloading anything.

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
- Use `Scan apps` to rebuild the app cache. It has a 4-second cooldown: after a scan the button is disabled and shows a countdown (`Scan apps (Ns)`) until it can be used again. If alexander/game-launcher is installed and enabled, a separate **Scan games** button appears in the footer: it builds Game Launcher's scanner with `cc` on first use, runs it, then rescans Metro. A failed game scan still rescans apps.
- Use `Remove duplicates` to hide entries that duplicate another visible entry under the same normalized name, preferring Steam game entries over Lutris/Heroic games, desktop apps, and AppImages. The count in the button label shows how many would be removed. Removed entries are hidden (not deleted) and can be restored with `Show hidden` + `Unhide`.

### Tiles (right)

- Tiles use a fixed-slot grid.
- Click a tile to select it (this does not open editing); double-click to launch. Each tile also has a small `…` menu button in its bottom-right corner that opens its edit controls (click it again to close them).
- Drag tiles to move them to a specific slot. Dragging a tile onto another tile of the same size swaps their places.
- Use `Arrange` to show empty grid slots.
- Selected tile controls: rename, resize (`S` small 1x1, `W` wide 2x1, `L` large 2x2; neighbours reflow when resizing), remove, icon path, launch args, open location.
- `+ Sep row` adds a separator row.

## Settings

| Setting | Type | Default | Description |
| --- | --- | --- | --- |
| `pinned` | string list | `["firefox", "org.kde.dolphin", "kitty", "code", "discord"]` | Legacy/default pinned app IDs used for initial migration when no grid layout exists. |
| `tile_columns` | int | `4` | Initial tile columns used when creating a new layout. Existing saved layouts keep their saved column count; changing this does not rearrange a saved layout. |
| `max_results` | int | `10` | Maximum number of apps shown in the left list while filtering. |
| `list_action_size` | int | `24` | Size (px) of the small Hide/Edit buttons in the app list and the tile menu (`⋮`) buttons. |

## Notes

- App discovery scans common desktop entry locations (`/usr/share/applications`, `/usr/local/share/applications`, `~/.local/share/applications`, Flatpak/Snap export dirs, and XDG data dirs) and AppImages in `~/Applications`, `~/AppImages`, and `~/.local/bin`.
- Games from [alexander/game-launcher](https://noctalia.dev/plugins/community/game-launcher) also appear in the list, tiles, and `/m` results when its scanner cache (`$XDG_CACHE_HOME/gamelauncher/games.json`, written after you first open Game Launcher or search `/g` in the built-in launcher) is present. There is no API for a panel to query other plugins' launcher providers directly, so Metro reads that cache file and launches the validated `steam://` / `lutris:` / `heroic://` URLs it contains. To refresh that cache itself, use **Scan games** (or open Game Launcher once, since its panel scans on open), then **Scan apps** re-imports it. Custom tile launch args do not apply to game protocol launches.
- The plugin writes cache/layout state in its plugin data directory (`apps-cache.json`, `grid.json`, `hidden.json`).
- No network calls are made by the plugin.
- The panel uses `noctalia msg settings-open` for the settings button and toggles the built-in `session` panel for the power button.
- Tile launch args are split into an argv vector (single/double quotes group words) and passed as arguments to the app — for desktop apps the `.desktop` file's `Exec=` line is resolved and run directly, because `gtk-launch` treats extra words as URIs. Args are never run through a shell, so characters like `$`, `;` and `|` are literal. They are not applied to `Terminal=true` apps.
