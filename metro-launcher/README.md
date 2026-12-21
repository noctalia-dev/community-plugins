# **AI DISCLOSURE**
AI was used to code the plugin in its entirety. Yes, vibecoding bad, yes I hate it. I'm learning Luau while the AI makes this, and I'm going to be slowly replacing the code it wrote with likely worse amateur human code. This project was originally for my own use, but a few people showed interest in it.
Everything it does is checked by two other AIs, a friend who can read Luau, then me. Things slip through, things will break. I'll fix shit as I go.

## What isn't AI, then?

The icon and any art used inside of it - I can make that, I do make it. The current thumbnail uses Noctalia's generator.

ok apparently the ai has decided to EDIT THE README AND REPLACE MY OWN NOTES TO IT WITH ITS OWN SPELLING FIXES AND EM DASHES AND SHIT ;-;
i asked it to make sure it didnt include my weird spelling msitakes inside the code, because i had a stroke and if im not paying attention closely, i will have my hand lag and make typos alot. 
# Metro Launcher

A hybrid Windows 7 / Windows 8.1 style launcher for Noctalia Shell. It provides a searchable app list on the left and a fixed-slot tile grid on the right.

## Screenshots

![Launcher overview: app list, tile grid, and control column](screenshots/overview.jpg)

![Tile editor with the Panel buttons section](screenshots/editor.jpg)

![Extra foldout: Rescan, Scan games, bulk games actions](screenshots/extra.jpg)

![Bulk-tiling search results with a collapsed Games section](screenshots/bulk-collapse.jpg)

![Tiles toolbar: Collapse all and red Tidy](screenshots/toolbar.jpg)

![Command mode: prefix a search with `>` to run a command](screenshots/command-mode.jpg)

![Wallpaper scope: thumbnail grid from your configured wallpaper folder](screenshots/wallpaper-grid.jpg)

## Plugin

| Field | Value |
| --- | --- |
| ID | `dae/metro-launcher` |
| Entries | Bar widget: `metro`; panel: `mlauncher` |

## Requirements

- `python3` is used to scan desktop entries and AppImage files in the background.
- `gtk-launch` is used to launch desktop applications.
- `xdg-open` is used to launch Steam/Lutris games (protocol URLs) imported from alexander/game-launcher's cache. Heroic games are launched through Heroic itself (its AppImage, flatpak, or `heroic` on PATH) because AppImage installs register no `heroic://` handler, so `xdg-open` would fall back to the browser.
- `cc` is used only by the **Scan games** button to build alexander/game-launcher's scanner binary on first use, if it has not been built yet.

## Usage

Add the bar widget `dae/metro-launcher:metro` to your bar to toggle the launcher.

Open the panel from a command/keybind:

```sh
noctalia msg panel-toggle dae/metro-launcher:mlauncher
```

Example Umbriel bind:

```toml
"Mod+D" = { action = "spawn noctalia msg panel-toggle dae/metro-launcher:mlauncher", repeat = false }
```

### App list (left)

- Type to filter apps. Browsing (empty search) lists the whole visible library; searching caps at `max_results`. Typo-tolerant: if nothing matches literally, the host fuzzy scorer gets a vote (ranked below every literal match, so `ffox` still finds Firefox without ever outranking a real substring hit). Within the same match strength, apps you launch more often rank first (counts live in `usage.json` on this machine only; browsing stays alphabetical). Start with `>` to run a command instead of searching (`>ls ~/Downloads`, URLs open in the browser — same rules as command tiles; bare `>` shows a hint). Scope prefixes restrict a search: `game:`/`g:` games, `appimage:`/`img:` AppImages, `flatpak:`/`fp:` Flatpaks, `desktop:`/`native:` plain desktop entries, `group:<name>` apps in a matching list group, `tile:` apps already placed on tiles or inside folders, `wall:` wallpapers from your configured wallpaper directory (Enter applies one), `action:` every app's Desktop Actions (matched on action name, or "app action"). A bare prefix (`game:`) lists its whole scope; unknown prefixes (e.g. `C++:`) are searched literally. Typing `/` alone lists these scopes. Keyboard: `Up`/`Down` move through the list (wrapping), `Right` jumps to the tiles, `Enter` launches the focused pane's selection (list result or selected tile — apps launch, folders expand, separators open editing).
- In the tile grid, arrows move the tile selection (skipping covered cells, snapping to separators); `Left` at the grid's left edge hands focus back to the list.
- Right-click an app row's `…` (or eye) button for its menu: `Open`, the app's Desktop Action jump-list entries (e.g. Firefox's New Window / New Private Window, read from its `.desktop` file), then `Add to tiles`, `Edit details…`, `Hide`/`Unhide`, `Open file location`, `Copy path`. (Right-click needs a button, so the row body itself can't open it — host API limitation.)
- The **Library** section's **Places** list shows Home, Documents, Pictures, Music, and Downloads (from your XDG user dirs) inline in the third column; clicking one opens it in your file manager. Its **Edit** button lets you add your own folder shortcuts (name + path; blank names use the folder name) and remove them with the **X** on each custom row — custom shortcuts persist in `places.json`, while the built-in XDG places stay fixed.
- Apps installed or updated in the last 14 days (by desktop-file/AppImage mtime from the scan) also appear under **Recently added** at the top of the list (newest first, up to the `recent_added_max` setting, default 4; the `show_recent_added` toggle hides the section entirely). Games are excluded (their cache carries no install date).
- In the unfiltered list, the letter rail on the right edge jumps to the first app starting with that letter.
- Click an app to launch it.
- When a search has results, **+ Tiles** next to the result count tiles everything at once (already-placed apps are skipped with a count; the `>` command row can't be tiled).
- Drag an app to the tile grid to place it.
- Organize the list with user-made groups: use **+ Group** to create one, drag apps onto a group header to move them in (drag onto **Ungrouped** to move them back out, or use **Add to group** in the app's edit panel), and drag a group header onto another group to swap their positions (dropping on **Ungrouped** sends it last), drag it onto the tile grid for a folder tile of the whole group (named after the group; dropping it on a folder files the members in instead), and use the header's chevron to collapse it or its `…` menu to rename/delete it. Groups are a browsing aid only — they disappear entirely while a search is typed (results show their group name as a subtitle), and they are independent of tile folders on the right. Click a group header to select it, then press `Delete` to delete it, the same as tiles.
- Use `Edit` to open app details (path, name/icon/args overrides, add to tiles, open location, copy path, hide/unhide).
- Use `H` to hide/unhide an app from the list.
- Use the footer's **Extra** toggle (`Rescan` button, plus **Scan games** when alexander/game-launcher is installed and enabled) to rebuild the app cache. Both scan buttons share the same 4-second cooldown: after a scan the button is disabled and shows a countdown (`Rescan (Ns)`) until it can be used again. A failed game scan still rescans apps. Its **Games to group** button moves every game into a `Games` list group (created if missing; members are pulled out of other groups), and **Games as folder** tiles them all inside one `Games` folder tile (already-placed games are skipped with a count).
- Use `Remove duplicates` to hide entries that duplicate another visible entry under the same normalized name, preferring Steam game entries over Lutris/Heroic games, desktop apps, and AppImages. The count in the button label shows how many would be removed. Removed entries are hidden (not deleted) and can be restored with `Show hidden` + `Unhide`.

### Tiles (right)

- Tiles use a fixed-slot grid.
- Click a tile to select it (this does not open editing); double-click to launch (action/command tiles run, folders expand). With the `single_click_launch` setting on, one click launches instead — a drag is never mistaken for a click, since the host only reports taps released before the drag threshold. Each tile also has a small `…` menu button in its bottom-right corner that opens the tile editor (see below); right-clicking it opens a menu instead (`Open`/`Run now`, Desktop Actions for app tiles, then edit/remove — separators get `Add row`).
- Tile kinds: apps (dragged from the list), folders, separators, **action tiles** (Lock, Suspend, Log out, Reboot, Shut down, Settings — one system action each, run over the shell's session controls), and **command tiles** (a custom shell-free command run as argv, or an `https://` URL opened in the browser). Action and command tiles are created in the editor, behave like apps for moving/swapping/resizing/deleting, and carry an optional icon override. Same host limitation as rows: only the `…` button itself receives right-click, not the tile body.
- Drag tiles to move them to a specific slot. Dragging a tile onto another tile of the same size swaps their places. Pressing `Delete` while a tile is selected removes it (a folder unpacks its tiles into the grid instead of deleting them).
- Folders: use **+ Folder** in the tiles toolbar to create one, drag apps/tiles onto it to file them inside (dragging the folder itself onto a same-size app tile swaps their places, like app-to-app drags), and double-click it to expand its apps in place in the grid, wrapping within the grid rows (click again to collapse; drag expanded items onto the grid to pull them out; removing a folder unpacks its tiles into the grid). Folder tiles preview their first contained apps' icons, or a custom icon path set in the editor (blank restores the preview). Tiles above the first separator always get a `Main` separator above them on open (renameable like any separator), so every area of the grid has a drop target. Click a separator's chevron to collapse its section (persisted; selection and open folders move out of the way, keyboard nav skips hidden rows, and new tiles never land invisibly — implicit placement avoids collapsed rows), or use **Collapse all** / **Expand all** in the tiles toolbar for all of them at once. Dragging onto a collapsed separator reopens it first. Dragging an app or tile onto a separator places it in that separator's section (first fitting free slot, or appended at the section end); dragging it onto the thin zone at the left edge of the section's first row instead inserts it at the first slot, pushing the rest forward. A separator's edit controls also have **Add row**, which inserts a blank row at the end of its section. Below-the-fold sections stay reachable without scrolling.
- The third column on the right is a user panel by default: your avatar (or a user glyph), display name, `user@host`, and uptime, with an Actions section underneath (Lock, Log out, plus any buttons you add), followed by a **Library** section (Places). The column has no title and its text is right-aligned. A small footer at the bottom of the column holds the app count, hidden-items eye toggle and Remove duplicates on the first row, and Extra, Edit, Settings and Power menu buttons on the second (Extra's Rescan/Scan-games/Games-to-group/Games-as-folder foldout opens above them), all right-aligned. The footer's **Edit** button turns the column into the tile editor instead, with an **Add tiles** section (`+ Folder`, `+ Sep row`, an action picker with `+ Action`, label/command fields with `+ Command`; apps are still added by dragging them from the list), a **Panel buttons** section (an action picker with `+ Add action`, label/command fields with `+ Add command`, and an `X` per row to remove — these become the Actions-section buttons in the user panel), and a **Selected tile** section whose controls adapt to the selected tile's kind: rename, resize (`S` small 1x1, `W` wide 2x1, `L` large 2x2; neighbours reflow when resizing), icon path, launch args and open location (apps), action picker (action tiles), command/URL field (command tiles), icon path (folders), `Add row` (separators), and remove. Opening the editor also reveals empty grid slots for precise drops. `Tidy` compacts every section upward, closing the gaps left by dragging and resizing (order and sections kept, trailing empty rows trimmed; the red button warns it EDITS ORDER — tile positions change). Panel buttons persist in `grid.json`.
- `+ Sep row` adds a separator row.

## Settings

| Setting | Type | Default | Description |
| --- | --- | --- | --- |
| `compact_tiles` | bool | `false` | 80%-size tiles (96×88) in 5 columns so more fit on screen. Toggling this repacks your existing layout into the matching column count (5 on, 4 off). |
| `single_click_launch` | bool | `false` | Launch tiles on a single click instead of selecting, then double-clicking. Dragging is unaffected. |
| `tile_columns` | int | `4` | Initial tile columns used when creating a new layout. Existing saved layouts keep their saved column count; changing this does not rearrange a saved layout. |
| `max_results` | int | `10` | Maximum number of apps shown in the left list while filtering. |
| `recent_added_max` | int | `4` | Maximum apps shown in Recently added at the top of the list. `0` hides the section. |
| `show_recent_added` | bool | `true` | Show the Recently added section. |
| `list_action_size` | int | `24` | Size (px) of the small Hide/Edit buttons in the app list and the tile menu (`…`) buttons. |
| `panel_opacity` | int | `100` | Opacity (percent) of tile and card backgrounds; text stays opaque. For a translucent panel frame, also set **Settings → Panels** transparency to Soft or Glass (the host owns the panel background). `100` is unchanged. |

## Notes

- App discovery scans common desktop entry locations (`/usr/share/applications`, `/usr/local/share/applications`, `~/.local/share/applications`, Flatpak/Snap export dirs, and XDG data dirs) and AppImages in `~/Applications`, `~/AppImages`, and `~/.local/bin`.
- Games from [alexander/game-launcher](https://noctalia.dev/plugins/community/game-launcher) also appear in the list and tiles when its scanner cache (`$XDG_CACHE_HOME/gamelauncher/games.json`, written after you first open Game Launcher or search `/g` in the built-in launcher) is present. There is no API for a panel to query other plugins' launcher providers directly, so Metro reads that cache file and launches the validated `steam://` / `lutris:` / `heroic://` URLs it contains. To refresh that cache itself, use **Scan games** (or open Game Launcher once, since its panel scans on open), then **Rescan** re-imports it. Custom tile launch args do not apply to game protocol launches.
- The plugin writes cache/layout state in its plugin data directory (`apps-cache.json`, `grid.json`, `hidden.json`).
- No network calls are made by the plugin.
- The panel uses `noctalia msg settings-open` for the settings button and toggles the built-in `session` panel for the power button.
- Tile launch args are split into an argv vector (single/double quotes group words) and passed as arguments to the app — for desktop apps the `.desktop` file's `Exec=` line is resolved and run directly, because `gtk-launch` treats extra words as URIs. Args are never run through a shell, so characters like `$`, `;` and `|` are literal. They are not applied to `Terminal=true` apps.
