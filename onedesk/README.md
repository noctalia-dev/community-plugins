# OneDesk

A focused Noctalia v5 floating desk workspace for managing files in a configured folder, copying file references directly to your system clipboard for pasting into file managers, and displaying a compact configurable clock in the panel header.

![OneDesk panel](thumbnail.webp)

## Plugin

| Field | Value |
| --- | --- |
| ID | `sahulhustles/onedesk` |
| Version | `1.0.0` |
| Noctalia API | `plugin_api = 52` |
| License | `MIT` |
| Entries | Bar widget: `launcher` (`sahulhustles/onedesk:launcher`, `widget.luau`); Panel: `main` (`sahulhustles/onedesk:main`, `panel.luau`, `620x520`); Service: `service` (`sahulhustles/onedesk:service`, `service.luau`) |

## Overview & Features

- **Managed Files Workspace:** Browse any configured directory (`~/Desktop` by default), search incrementally by filename, extension, or folder tag, sort by name, modification date, or size, and pin important files to the top across restarts.
- **Native OS File-Copy:** Copy any regular file inside the desk folder directly to the Wayland/X11 file-manager clipboard (`Ctrl+V` paste into Nautilus, Dolphin, Thunar, etc.) without copying raw file contents into Luau memory.
- **Collision-Safe Multi-File Import:** Import files with automatic `stem (1).ext` deduplication, UTF-8 255-byte truncation safety, FIFO/non-regular file rejection, and atomic temp staging (`st_mode & 0o755`).
- **Safe File Opening & Removal:** Open items via `gio open` / `xdg-open` and remove items via `gio trash` with inline two-step confirmation (`Confirm` / `Cancel`).
- **Compact Header Clock:** Configurable 12-hour or 24-hour clock, optional seconds, date display, and optional IANA timezone inside the panel header, strictly gated so zero timer ticks fire while the panel is closed.

## Requirements

- **Noctalia v5** (`plugin_api = 52`)
- **Declared dependencies (`plugin.toml`):**
  - `gio` (GLib — `gio open` and `gio trash`)
  - `zenity` (GTK folder and multi-file import picker; manual path entry works without it)
  - `python3` (runs `helpers/fs_ops.py` for atomic binary import staging, collision handling, and native Wayland file-clipboard serving via `ext_data_control_manager_v1` / `zwlr_data_control_manager_v1`)
  - `realpath` (GNU coreutils — strict symlink/containment verification)
  - `mkdir` (GNU coreutils — missing desk directory initialization)
  - `xdg-open` (fallback file opener when `gio` is unavailable)
- **Optional clipboard fallbacks:**
  - `wl-clipboard` (`wl-copy`) on Wayland compositors without `ext_data_control_manager_v1` or `zwlr_data_control_manager_v1` (on Fedora: `sudo dnf install wl-clipboard`)
  - `xclip` on X11 sessions

## Installation

Install from the Noctalia Plugin Store, or install manually into your XDG data directory:

```sh
# Copy or symlink the plugin directory into Noctalia's user plugin folder
ln -s /path/to/onedesk "${XDG_DATA_HOME:-$HOME/.local/share}/noctalia/plugins/onedesk"

# Enable the plugin
noctalia msg plugins enable sahulhustles/onedesk
```

Validate the manifest, settings pairing, and English translations offline before enabling:

```sh
noctalia plugins lint /path/to/onedesk
```

## Usage

### Bar Widget & Opening the Panel

Add the **launcher** bar widget (`sahulhustles/onedesk:launcher`) in Noctalia Settings to open OneDesk from your bar, or toggle the `620x520` floating panel directly via CLI or compositor keybinding:

```sh
noctalia msg panel-toggle sahulhustles/onedesk:main
```

Example compositor bindings:

Hyprland:

```ini
bind = SUPER, D, exec, noctalia msg panel-toggle sahulhustles/onedesk:main
```

Niri:

```kdl
Mod+D { spawn "noctalia" "msg" "panel-toggle" "sahulhustles/onedesk:main"; }
```

Mango:

```ini
bind=SUPER,D,spawn,noctalia msg panel-toggle sahulhustles/onedesk:main
```

### Configuring the Desk Folder & Importing Files

- **Set folder:** Type a directory path in the top path bar (supports `~` and environment variables) and press **Apply** (or Enter), or click **Browse** to choose a folder with `zenity`.
- **Import files:** Click **Import** to select one or more files via `zenity`. Files are staged hidden in the destination folder and linked into collision-safe names (`stem (1).ext`, `stem (2).ext`, ...) without overwriting existing files.
- **Refresh:** Click the refresh button to re-scan immediately (`2,000` entry cap per directory).

### Searching, Sorting & Pinning

- **Search:** Type in `Filter files...` to filter interactively; click **Clear** (`x`) to reset.
- **Sort:** Switch between **Name**, **Date**, and **Size**.
- **Pin:** Click the pin icon on any row to keep that file sorted first across Noctalia restarts.

### Copying, Opening & Removing Files

- **Copy file:** Click the copy icon beside any regular file row to publish `x-special/gnome-copied-files`, `text/uri-list`, and `application/x-kde-cutselection` to the system clipboard, then press `Ctrl+V` in your file manager (`Nautilus`, `Dolphin`, `Thunar`, `Luciole`, etc.) to paste the file.
- **Open:** Launches the contained file or subfolder with `gio open` (or `xdg-open`).
- **Trash / Delete:** With `useTrashOnRemove = true` (default), clicking the trash icon asks for inline **Confirm** / **Cancel** before moving the item to Trash via `gio trash --`. With `useTrashOnRemove = false`, confirmation shows **Confirm Delete** and permanently deletes only contained regular files or symlink entries (never directories) via `noctalia.removeFile`. Missing `gio` fails closed rather than silently deleting.

### Panel Header Clock

The compact header badge renders current time and date (`%H:%M` or `%I:%M %p`, optional seconds, and optional IANA timezone). `service.luau` checks `STATE_PANEL_OPEN` on every tick and returns immediately when the panel is closed.

## Settings

| Key | Scope | Type | Default | Description |
| --- | --- | --- | --- | --- |
| `defaultDeskFolder` | Plugin | `string` | `"~/Desktop"` | Initial or fallback desk folder path (supports `~` and env vars). |
| `showHiddenFiles` | Plugin | `bool` | `false` | Include dotfiles when scanning the desk folder. |
| `useTrashOnRemove` | Plugin | `bool` | `true` | Move removed files to Trash via `gio trash` instead of permanent deletion. |
| `autoSyncIntervalSec` | Plugin | `int` | `5` | Desk directory `mtime` check interval in seconds while open (`0` disables; `0`–`60`, step `5`). |
| `clockUse24h` | Plugin | `bool` | `true` | Format header clock in 24-hour time instead of 12-hour AM/PM. |
| `clockShowSeconds` | Plugin | `bool` | `false` | Show seconds in the panel header clock while open. |
| `timezone` | Plugin | `string` | `""` | Optional IANA timezone (for example, `America/New_York`); empty uses system local time. |
| `glyph` | Bar Widget | `glyph` | `"folder"` | Icon rendered on the `launcher` bar widget. |

## IPC

```sh
# Toggle the floating panel
noctalia msg panel-toggle sahulhustles/onedesk:main

# Toggle or refresh via the bar widget
noctalia msg plugin sahulhustles/onedesk:launcher focused toggle
noctalia msg plugin sahulhustles/onedesk:launcher focused refresh

# Refresh files or run the in-host self-test suite (writes selftest.json)
noctalia msg plugin sahulhustles/onedesk:service all refresh
noctalia msg plugin sahulhustles/onedesk:service all self-test
```

## Notes

### Data Storage

All persistent files are stored inside `noctalia.pluginDataDir()` (`$XDG_STATE_HOME/noctalia/plugins/data/sahulhustles/onedesk/`):

- `preferences.json` — custom desk folder, sort mode, and pinned filenames (written atomically via `.tmp` + rename).
- `desk-cache.json` — normalized cache of up to `500` entries for fast panel open.
- `file-clipboard.pid` — `0o600` lockfile for clean replacement of the native file-clipboard server process.
- `selftest.json` — JSON report emitted by `onIpc("self-test")`.
- `.migrated-from-mydesk` — idempotent marker written once after migrating from `community/mydesk`.

### Upgrading from MyDesk (`community/mydesk`)

1. Disable and remove the legacy `mydesk` plugin folder so both cannot load simultaneously:
   ```sh
   noctalia msg plugins disable community/mydesk
   rm -rf "${XDG_DATA_HOME:-$HOME/.local/share}/noctalia/plugins/mydesk"
   ```
2. Install and enable `sahulhustles/onedesk`.
3. On first launch, `service.luau` copies and normalizes `preferences.json` (preserving your desk folder, sort order, and pinned files) and `desk-cache.json` from `community/mydesk`, leaving legacy `community/mydesk` files untouched on disk.

### Privacy & Security

- **Containment & symlink isolation:** `open` and `copy-file` resolve targets via `realpath -e --` and verify strict containment inside the desk root (`resolveContainedTarget`). `trashFile` verifies only the parent directory (`resolveContainedEntry`) so trashing an in-desk symlink removes the symlink itself without affecting its target.
- **No clipboard monitoring & no shell interpolation:** Clipboard activity happens solely when you click **Copy file**, and every subprocess runs with explicit argument arrays (`runAsync({...})`).

### Performance

Directory scans cap at `2,000` entries, stat files in batches of `25` via `noctalia.state.watch` step callbacks, run sorting in a separate callback step, memoize filtered lists across clock ticks, and render file rows progressively (`24` initially, `+40` per step) to stay within Noctalia's ~25 ms callback CPU budget.

### Troubleshooting

- **Folder or file picker does not open:** Ensure `zenity` is installed, or enter paths directly in the path bar and click **Apply**.
- **Copy file reports missing clipboard protocol:** Install `wl-clipboard` on Fedora (`sudo dnf install wl-clipboard`) if your compositor does not expose Wayland `data-control`.
- **Trash fails on `/tmp` or virtual mounts:** `gio trash` does not support `tmpfs` system mounts on Fedora; choose a directory on a regular filesystem or set `useTrashOnRemove = false`.
- **Slow or network mounts:** Set `autoSyncIntervalSec = 0` in plugin settings and refresh manually.

### Known Limitations

- The `620x520` panel size is statically declared in `plugin.toml` (Noctalia v5 has no runtime panel resize API); displays narrower than `620px` logical width depend on compositor clamping.
- Directories exceeding `2,000` entries are truncated at `2,000` scanned items.

## License

MIT — see [LICENSE](LICENSE).
