# Wallpaper Station

One place for your wallpapers: browse your folders and Wallhaven, rotate through weighted sources, and play animated GIFs through awww while Noctalia keeps generating your theme colors.

## Plugin

| Field | Value |
| --- | --- |
| ID | `ashmitw/wallpaper-station` |
| Entries | Service: `core`; panel: `grid`; layers: `deck`, `gallery`, `strip`, `identify`; bar widget: `widget`; shortcut: `tile` |

## Features

- Grid panel, coverflow deck, filmstrip and fullscreen gallery, all virtualized for large libraries.
- Local library with thumbnails, favorites, never-show, folder tags, sorting and a color ribbon.
- Wallhaven search with purity, category, toplist, ratio and color filters, saved searches and collections.
- Weighted rotation over folders, saved searches, collections and Picks (wallpapers you add by hand), with Local, Wallhaven, Mixed and Picks only presets. Picks stay on in every preset: Local uses your local picks, Wallhaven your Wallhaven picks, Mixed both.
- Select several wallpapers (the circle on a card, `s`, Shift with the arrow keys, `a`) and favorite, add to Picks, hide, save or move them to the Trash together.
- A Settings screen in the panel with every setting in tabs, a search, and changes that are saved together.
- Per-monitor wallpapers matched to each monitor's shape, with the theme colors taken from the monitor you choose.
- GIFs play through awww and are pre-scaled per monitor; rotation pauses while a window is fullscreen, and a GIF can freeze on the monitor that shows the fullscreen window while the others keep animating (off by default).
- Video to GIF converter with size and memory estimates, and crop to monitor.
- Status screen with a self-test.

## Requirements

- `find` and `coreutils` for the library scan and cache (required).
- `awww` for GIFs. Without it, everything is drawn by Noctalia and GIFs show their first frame.
- `ffmpeg` and `ffprobe` for thumbnails, picture colors (read in the background for the color ribbon and sort), GIF preparation, the converter and cropping.
- `python3` for the crop tool, and to read picture sizes from file headers (so portrait monitors get portrait pictures from the start; without it sizes come from thumbnails, slowly).
- `hyprctl` for the fullscreen check on Hyprland, and to keep a rotated monitor's shape right.
- `xdg-open` to open Wallhaven pages (otherwise the link is copied).
- `gio` (glib2) to move files to the Trash.

Fedora: `sudo dnf install awww ffmpeg python3` · Arch: `sudo pacman -S awww ffmpeg python`

## Usage

Click the bar widget (`ashmitw/wallpaper-station:widget`) or toggle the panel:

```sh
noctalia msg panel-toggle ashmitw/wallpaper-station:grid
```

On its first start the plugin sends one notification with an Open button, and the panel opens on a welcome card that walks through your folder, what rotates, the rotation switch and how to open the panel next time.

The control center tile pauses rotation on click and cycles presets on right click; with rotation off it reads "Rotation off" and a click opens the Rotation screen. Noctalia shows at most 6 control center shortcuts, so add the tile in place of a default one. In the grid, arrows or `hjkl` move, Enter applies, Shift+Enter applies to the focused monitor, Space previews, `f` favorites, `p` adds to Picks, Ctrl+K keeps, `x` hides ("Never show"; hidden items move to a Hidden tab, where `x` or Show again brings them back), `c` crops, `/` searches and `.` opens the actions (arrows or `jk` and Enter pick one). The crop box starts as the largest monitor-shaped box that fits the image; drag to move it and scroll or use the slider to zoom in.

Selecting several: hover a card and click the circle at its top-left, or press `s` (or Insert). While anything is selected, a click on a card adds or removes it (it never applies), Shift with the arrow keys, Home, End, Page Up or Page Down selects a range, `a` selects everything in the view (again clears), and `f`, `p` and `x` act on the whole selection. The pane on the right lists what can be done to all of them; `.` opens the same actions plus Select up to here. Noctalia does not tell plugins whether Ctrl or Shift is held during a click, so Ctrl+click and Shift+click work like a plain click.

## Settings

The Settings chip in the panel shows every setting in tabs (General, Rotation, Library, Sources, Display, Converter, Advanced) with a search across all of them. Changes are staged: changed rows are marked, a bar counts them, and Save writes them all at once. Noctalia closes a plugin's panel whenever its settings change, so the panel opens again by itself on the same tab. Leaving Settings with unsaved changes asks first; closing the panel keeps them for the next open. The API key is never shown, only whether one is saved; Manage key opens Noctalia's settings, where the key is set.

Noctalia's own settings page has the same settings, most important first, with rare ones under "show advanced" and dependent ones shown only when they matter.

The Rotation screen has the rotation switch, the interval and (with more than one monitor) the scope. Turning rotation on also turns off Noctalia's own wallpaper rotation, says so, and offers Undo. Sources, weights and presets are edited there too. Folders added there can be removed there (trash button); folders from the Library folders setting are removed in Settings (the gear button opens them). Turn on Dry run for a first test: rotation and Apply then only log what they would do.

## IPC

```sh
noctalia msg plugin ashmitw/wallpaper-station:core all <verb> [payload]
```

Verbs: `open [grid|deck|strip|gallery] [tab]` (tab: local, wallhaven, favorites, picks, history, hidden, rotation, status or settings), `close`, `next`, `prev`, `pause`, `resume`, `toggle-pause`, `preset local|wallhaven|mixed|picks|custom`, `cycle-preset`, `keep`, `favorite`, `never` (hides the current wallpaper; the notification offers Show again), `unhide <path|wallhaven:id|all>`, `open-source`, `apply <path|wallhaven:id> [output]`, `convert <file> [start]` (opens the converter on the file, or with `start` converts it right away with the default settings; quote paths with spaces; unquoted ones are joined back, but runs of spaces collapse), `rescan`, `clear-cache [thumbs|wallhaven|gif-scaled|crops-tmp|convert-tmp]`, `save-cached`, `selftest`, `identify` (shows each monitor its name for two seconds), `restore` (show Noctalia's wallpaper on every monitor and stop awww; a wallpaper still in the plugin's cache is first copied to the save folder, so Noctalia does not point at a file the cache may delete).

The deck, strip and gallery open with an empty search field and keep their own search text; in the empty field `.` or `>` and `,` or `<` browse. Commands that take an output accept a connector (`DP-6`) or a monitor name: Left, Right, Middle, Top, Bottom, Monitor 2, or a name from the Monitor names setting (case and spaces ignored, so `monitor2` works), or `focused` for the monitor with keyboard focus. Calling `open` again closes the layout, which is also how to close the deck, strip and gallery from the keyboard. With a tab, `open` closes the layout only when that tab is already showing, and otherwise switches to it, so a key bound to `open grid wallhaven` opens and closes the Wallhaven tab like Noctalia's own Super+Shift+W.

## Keybinds

The grid panel opens attached to the bar, like Noctalia's own panels (switch to Floating under Settings → Plugins → Wallpaper Station → grid). For Hyprland, in `hyprland.lua`:

```lua
local mainMod = "SUPER"
local ipc = "noctalia msg "
local ws = ipc .. "plugin ashmitw/wallpaper-station:core all "

hl.bind(mainMod .. "+W", hl.dsp.exec_cmd(ipc .. "panel-toggle ashmitw/wallpaper-station:grid"))
hl.bind(mainMod .. "+SHIFT+W", hl.dsp.exec_cmd(ws .. "open grid wallhaven"))
hl.bind(mainMod .. "+ALT+N", hl.dsp.exec_cmd(ws .. "next"))
hl.bind(mainMod .. "+ALT+P", hl.dsp.exec_cmd(ws .. "prev"))
hl.bind(mainMod .. "+ALT+K", hl.dsp.exec_cmd(ws .. "keep"))
hl.bind(mainMod .. "+ALT+Space", hl.dsp.exec_cmd(ws .. "toggle-pause"))
hl.bind(mainMod .. "+ALT+M", hl.dsp.exec_cmd(ws .. "cycle-preset"))
```

Escape always closes the whole panel (Noctalia keeps it); `.` closes the action menu and Space the large preview.

When the plugin is switched off while Noctalia keeps it running (a config reload after editing or restoring the settings file), it stops rotating, stops its awww and shows Noctalia's wallpaper again where no other wallpaper tool draws. Otherwise its awww keeps drawing until another wallpaper tool starts or Noctalia exits, so no monitor is left blank. Run `restore` first for a clean hand-back.

## Notes

What this plugin does on your system:

- Network: only `wallhaven.cc` (API), `w.wallhaven.cc` (images) and `th.wallhaven.cc` (thumbnails). The API key is sent only in the `X-API-Key` header. Noctalia 5.6.0 shows the key in plain text on its settings page (the `secret` flag only keeps it out of exported configs), so mind screen sharing while that page is open; the panel's Settings screen never shows it. The plugin never writes it to its own state, cache or logs. The key is only ever set on Noctalia's page: the panel never passes it to `noctalia msg config-set`, whose command line other local processes could read.
- Writes: its data folder from Noctalia (`~/.local/state/noctalia/plugins/data/ashmitw/wallpaper-station`: state, library index, and the cache in `cache/`), the save folder when you keep, download or crop, and the converter output folder. Saves there never replace a file, except a crop you choose to Replace; a name already taken gets `-2`, `-3`, and so on. While a file is being saved, a hidden `.wallpaper-station-*.tmp` exists next to it for a moment.
- Cache: thumbnails, Wallhaven downloads and GIF copies sized for each monitor, all of which can be made again. It stays under Cache limit (2048 MB by default) and is cleared from the Status screen. It is not removed when the plugin is uninstalled; delete the folder above by hand if you want the space back.
- Runs: `sh` (bundled scan, color and save scripts, the save script using `mktemp`, `cat`, `ln`, `mv` and `rm`; a process wrapper; and a small watcher that stops the plugin's awww after a disable, using `setsid`, `pgrep` and `pkill`), `awww-daemon` and `awww` in their own `wallpaper-station` namespace, `ffmpeg`/`ffprobe`, `find`, `chmod`, `kill` (to cancel conversions), `hyprctl`, `python3` (bundled crop helper and size reader), `xdg-open`, `gio trash` (Move to Trash, only after you confirm), `noctalia msg config-set 'plugin_settings."ashmitw/wallpaper-station"' …` when you save settings in the panel or use the Rotation screen's switch, interval or scope, and `noctalia msg config-set wallpaper.automation.enabled false` when you turn rotation on (or click "Turn off Noctalia rotation") while Noctalia's own rotation is on (Undo sets it back to true).

Credits: Wallhaven API handling and the crop helper are adapted from the official `noctalia/wallhaven` plugin (MIT). License: MIT.
