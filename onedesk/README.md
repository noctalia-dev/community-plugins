# OneDesk

A focused Noctalia v5 floating desk workspace for managing files in a permanent internal XDG data workspace, copying file references directly to your system clipboard for pasting into file managers, and displaying a compact configurable clock in the panel header.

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

- **Dedicated File Workspace:** Manages your desk files in a single workspace configured through Noctalia's **Plugin Settings** (`storageDir`), defaulting automatically to OneDesk's XDG data directory (`$XDG_DATA_HOME/onedesk`, or `$HOME/.local/share/onedesk` when `XDG_DATA_HOME` is unset or empty) with zero folder-configuration clutter in the panel UI. Search incrementally by filename, extension, or folder tag, sort by name, modification date, or size, and pin important files to the top across restarts.
- **Native OS File-Copy:** Copy any regular file inside OneDesk directly to the Wayland/X11 file-manager clipboard (`Ctrl+V` paste into Nautilus, Dolphin, Thunar, etc.) without copying raw file contents into Luau memory.
- **Collision-Safe Multi-File Import:** Browse source directories natively inside OneDesk (zero GTK/Zenity dependency) to select multiple files with `stem (1).ext` deduplication, literal filename preservation (spaces, Unicode, `$`, newlines), FIFO/non-regular file rejection, and `0o700` / `0o600` private atomic staging (`st_mode & 0o755`).
- **Safe File Opening & Removal:** Open items via `gio open` / `xdg-open` and remove items via `gio trash` with inline two-step confirmation (`Confirm` / `Cancel`).
- **Compact Header Clock:** Configurable 12-hour or 24-hour clock, optional seconds, date display, and optional IANA timezone inside the panel header, strictly gated so zero timer ticks fire while the panel is closed.

## Requirements

- **Noctalia v5** (`plugin_api = 52`)
- **Declared dependencies (`plugin.toml`):**
  - `gio` (GLib — `gio open` and `gio trash`)
  - `python3` (runs `helpers/fs_ops.py` for private `0o600` atomic binary import staging, collision handling, and native Wayland file-clipboard serving via `ext_data_control_manager_v1` / `zwlr_data_control_manager_v1`)
  - `realpath` (GNU coreutils — strict symlink/containment verification)
  - `mkdir` (GNU coreutils — automatic private `0700` storage directory initialization)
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

### Storage Location & Importing Files

OneDesk's storage directory is configured in **Noctalia Plugin Settings -> OneDesk -> Storage directory** (`storageDir`), not inside the OneDesk panel:

1. **Custom directory:** If `storageDir` is set in Noctalia Plugin Settings, OneDesk uses that directory (must be an existing or creatable absolute path without `.` / `..` traversal or NUL bytes; invalid configured paths fail safely without falling back).
2. **XDG fallback (default when `storageDir` is empty):** Uses `$XDG_DATA_HOME/onedesk`, or `$HOME/.local/share/onedesk` when `XDG_DATA_HOME` is unset or empty. Missing directories are created automatically with `0700` permissions.
3. **Switching locations:** Changing `storageDir` immediately switches the active workspace view to the new directory, clears stale file rows/cache, and rejects pending delete confirmations from the previous directory. **Files in the previous location are never moved, deleted, overwritten, or merged automatically** — copy or **Import** any files you want in the new directory manually. Pinned filenames and sort order remain preserved across location changes.

- **Import files:** Click **Import** to open the built-in multi-file browser (`noctalia.listDir` / `noctalia.fileInfo`), navigate source directories (**Up** / **Home** / hidden toggle / filter, or manual source path entry via **Go**), toggle multiple files (with **Select All** and **Clear**), and click **Import (N)**. Selected source paths are passed literally to `helpers/fs_ops.py` without trimming or variable expansion, staged privately (`0o700` dir, `0o600` temp file), and linked into collision-safe names (`stem (1).ext`, `stem (2).ext`, ...) inside the active storage directory without overwriting existing files.
- **Refresh:** Click the refresh button to re-scan immediately (`2,000` entry cap).

### Searching, Sorting & Pinning

- **Search:** Type in `Filter files...` to filter interactively; click **Clear** (`x`) to reset.
- **Sort:** Switch between **Name**, **Date**, and **Size**.
- **Pin:** Click the pin icon on any row to keep that file sorted first across Noctalia restarts.

### Copying, Opening & Removing Files

- **Copy file:** Click the copy icon beside any regular file row to publish `x-special/gnome-copied-files`, `text/uri-list`, and `application/x-kde-cutselection` to the system clipboard, then press `Ctrl+V` in your file manager (`Nautilus`, `Dolphin`, `Thunar`, etc.) to paste the file.
- **Open:** Launches the contained file or subfolder with `gio open` (or `xdg-open`).
- **Trash / Delete:** With `useTrashOnRemove = true` (default), clicking the trash icon asks for inline **Confirm** / **Cancel** before moving the item to Trash via `gio trash --`. With `useTrashOnRemove = false`, confirmation shows **Confirm Delete** and permanently deletes only contained regular files or symlink entries (never directories) via `noctalia.removeFile`. Missing `gio` fails closed rather than silently deleting.

### Panel Header Clock

The compact header badge renders current time and date (`%H:%M` or `%I:%M %p`, optional seconds, and optional IANA timezone). `service.luau` checks `STATE_PANEL_OPEN` on every tick and returns immediately when the panel is closed.

## Settings

| Key | Scope | Type | Default | Description |
| --- | --- | --- | --- | --- |
| `storageDir` | Plugin | `folder` | `""` | Storage directory for imported and managed files; empty uses `$XDG_DATA_HOME/onedesk` or `~/.local/share/onedesk`. |
| `showHiddenFiles` | Plugin | `bool` | `false` | Include dotfiles when scanning OneDesk storage. |
| `useTrashOnRemove` | Plugin | `bool` | `true` | Move removed files to Trash via `gio trash` instead of permanent deletion. |
| `autoSyncIntervalSec` | Plugin | `int` | `5` | Storage directory `mtime` check interval in seconds while open (`0` disables; `0`–`60`, step `5`). |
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

When `storageDir` is empty in Noctalia Plugin Settings, managed workspace files live inside OneDesk's XDG data directory (created automatically with mode `0700` if missing):

- `${XDG_DATA_HOME:-$HOME/.local/share}/onedesk/` — default storage directory (overridden when `storageDir` is configured in Plugin Settings).

All plugin state and metadata are stored inside `noctalia.pluginDataDir()` (`$XDG_STATE_HOME/noctalia/plugins/data/sahulhustles/onedesk/`):

- `preferences.json` — sort mode and pinned filenames (written atomically via `.tmp` + rename).
- `desk-cache.json` — normalized cache of up to `500` entries for fast panel open.
- `file-clipboard.pid` — `0o600` lockfile for clean replacement of the native file-clipboard server process.
- `selftest.json` — JSON report emitted by `onIpc("self-test")`.
- `.migrated-from-mydesk` — idempotent marker written once after migrating from `community/mydesk`.
- `.migrated-permanent-storage` — idempotent marker written once after preserving any previous custom folder metadata cleanly.

### Migrating from Previous Versions or Custom Folders

1. Existing `pinnedFiles` and sort preferences in `preferences.json` are preserved automatically without deleting or overwriting any previously configured folder (for example, `~/Desktop` or a custom directory from an earlier OneDesk/MyDesk version).
2. Because moving an entire directory like `~/Desktop` automatically could duplicate unrelated personal files or hit conflicts, OneDesk leaves your previous folder untouched.
3. To bring specific files from an older folder into OneDesk's permanent workspace, click **Import** in OneDesk and select them (or copy them manually into `${XDG_DATA_HOME:-$HOME/.local/share}/onedesk/`).
4. If upgrading from legacy `community/mydesk`, disable and remove the old directory first (`noctalia msg plugins disable community/mydesk` and `rm -rf "${XDG_DATA_HOME:-$HOME/.local/share}/noctalia/plugins/mydesk"`).

### Privacy & Security

- **Containment & symlink isolation:** `open` and `copy-file` resolve targets via `realpath -e --` and verify strict containment inside the desk root (`resolveContainedTarget`). `trashFile` verifies only the parent directory (`resolveContainedEntry`) and enforces expected-root matching so stale confirmations from a previously selected folder are rejected safely.
- **Private import staging & literal paths:** `helpers/fs_ops.py` stages file contents inside a `0o700` private temporary directory with a `0o600` temporary file (independent of process umask) before linking to the destination. Selected source paths from the native browser are passed verbatim without trimming or `$VAR`/`~` expansion.
- **No clipboard monitoring & no shell interpolation:** Clipboard activity happens solely when you click **Copy file**, and every subprocess runs with explicit argument arrays (`runAsync({...})`).

### Performance

Directory scans cap at `2,000` entries, stat files in batches of `25` via `noctalia.state.watch` step callbacks, run sorting in a separate callback step, memoize filtered lists across clock ticks, and render file rows progressively (`24` initially, `+40` per step) to stay within Noctalia's ~25 ms callback CPU budget.

### Troubleshooting

- **Inaccessible folder in the import browser:** Use the **Up** (`..`), **Home**, or manual source path bar inside the Import view to navigate to a readable directory.
- **Storage initialization failure:** Ensure `storageDir` in Plugin Settings (if set) is a valid absolute path without `.` / `..` segments, or clear it to use writable `$XDG_DATA_HOME` / `$HOME`. OneDesk fails closed without silently falling back on invalid or inaccessible paths.
- **Copy file reports missing clipboard protocol:** Install `wl-clipboard` on Fedora (`sudo dnf install wl-clipboard`) if your compositor does not expose Wayland `data-control`.
- **Trash fails on non-trashable mounts:** Set `useTrashOnRemove = false` in plugin settings only if your XDG data filesystem does not support desktop Trash (`gio trash`).
- **Slow or network mounts:** Set `autoSyncIntervalSec = 0` in plugin settings and refresh manually.

### Known Limitations

- The `620x520` panel size is statically declared in `plugin.toml` (Noctalia v5 has no runtime panel resize API); displays narrower than `620px` logical width depend on compositor clamping.
- Directories exceeding `2,000` entries are truncated at `2,000` scanned items.

## License

MIT — see [LICENSE](LICENSE).
