# Luciole Scripts Store

Enable, disable, and read the documentation for Luciole file-manager scripts from
a Noctalia panel, without opening the scripts folder by hand.

## Plugin

| Field | Value |
| --- | --- |
| ID | `zatan16/luciole-scripts-store` |
| Entries | Panel: `panel`; bar widget: `widget`; documentation layer: `doc` |

## Requirements

The plugin needs the standard `sh`, `stat`, `chmod`, and `ln` commands. Opening
the scripts folder tries `xdg-open` first, then `gio open`, then `luciole`; these
three are alternatives, so only one of them needs to be available.

## Usage

Add the `widget` to the bar, or open the panel with:

```sh
noctalia msg panel-toggle zatan16/luciole-scripts-store:panel
```

The list has one row per script:

- **Local scripts** show a `(local)` tag. The toggle runs `chmod` on the file in
  Luciole's scripts folder.
- **Plugin scripts** have no tag. Enabling one installs a managed copy into the
  scripts folder; disabling it removes that copy again.

A managed copy is tracked by the plugin, so editing it turns it into a local
script. If a file with the same name already exists, that row is shown as a
collision and its toggle is disabled, so the plugin never overwrites your file.

When a bundled script has a Markdown document in the plugin's `readme/` folder,
an info button appears at the right edge of its row. Clicking it dims the panel
and opens the document in a centered card. Close the card with its close button
or by clicking the dimmed background.

The search field filters by script name. The folder button opens the scripts
folder, and the refresh button rescans it; with **Watch for changes** turned on,
the panel also rescans every two seconds while it is open.

**NOTE:** To share your scripts, open a pull request against the community
plugins repository: add each script to `luciole-scripts-store/scripts/` and,
optionally, a Markdown document with the same name plus `.md` (for example
`File Options.md`) to `luciole-scripts-store/readme/`.

## Bundled scripts

The plugin ships three scripts. The panel's info button opens the same guide
that is linked here.

- **Browse KDE Connect Device** browses the files on a paired KDE Connect
  device without leaving Luciole.
  Dependencies: `sh`, `kdeconnect-cli`, the KDE Connect daemon, and `busctl`;
  `noctalia` when multiple devices need a picker; `wtype` and niri, Hyprland, or
  Umbriel IPC to reuse the current window; `luciole` for the new-window
  fallback; `sshfs` (with the phone's Filesystem plugin enabled) for mounting.
  [Read the guide](readme/Browse%20KDE%20Connect%20Device.md).
- **File Options** converts, compresses, resizes, rotates, crops, merges, and
  organizes selected files and folders. Its crop dialog supports pixel nudging,
  Shift+arrow resizing, draggable handles with move/resize cursors, aspect-ratio
  presets, and batch reuse for same-size images; **Resize images** offers
  percentage, max-long-edge, and exact-size presets; merge-order grids prepare
  thumbnails in parallel with a progress notification. Video Tools can also
  transcode to H.264/H.265/VP9/AV1 video codecs or AAC/Opus/MP3/FLAC/Vorbis
  audio codecs, listing only codecs the installed FFmpeg supports.
  Dependencies: `sh`, core file utilities (`find`, `file`, `stat`, `mktemp`,
  `setsid`), `noctalia`, and `busctl`. Actions additionally use ImageMagick
  (`magick`/`convert`), `img2pdf`, `ffmpeg`/`ffprobe`, `qpdf`, `pdfinfo`, `gs`,
  `ocrmypdf`, `pdftoppm`, `pdftotext`, and `pdfimages` as needed.
  `python3` with PyGObject and GTK 3 is required for cropping, resizing, and the
  image/PDF merge-order grid; `pdftoppm` builds PDF thumbnails there. `gio` and
  `dbus-monitor` enable the opt-in **Move originals to Trash** notification
  action, and `flock` is optional for concurrent usage counts.
  [Read the guide](readme/File%20Options.md).
- **Send via KDE Connect** shares selected files to a paired KDE Connect
  device.
  Dependencies: `sh`, `kdeconnect-cli`, the KDE Connect daemon, and `busctl`;
  `noctalia` when multiple devices need a picker. The phone must be paired and
  reachable with the Share plugin available.
  [Read the guide](readme/Send%20via%20KDE%20Connect.md).

## Settings

| Setting | Type | Default | Description |
| --- | --- | --- | --- |
| `scripts_dir` | `folder` | empty | Luciole's scripts folder. Empty auto-detects `$XDG_DATA_HOME/luciole/scripts`, then `~/.local/share/luciole/scripts`. |
| `watch` | `bool` | `true` | Rescan the scripts folder while the panel is open. |
| `glyph` | `glyph` | `script` | Glyph shown in the bar widget. |

## Notes

- Managed copies are installed atomically with mode `744`. New copies use a
  no-clobber hard link, so an existing file is never replaced. Local scripts are
  enabled with `chmod u+x,go-w` and disabled with `chmod a-x`.
- Provenance records live in the plugin data folder and contain the device and
  inode of each installed copy. A file you paste into the scripts folder
  yourself stays local even when its name and contents match a bundled script.
  Updates and removals re-check that device and inode before touching a copy.
- Symlink rows are read-only: the panel refuses to change permissions through a
  symlink, because that would affect the link's target.
- Documentation files are optional and follow the bundled script's name:
  `readme/File Options.md`, `readme/Browse KDE Connect Device.md`, and
  `readme/Send via KDE Connect.md` document the bundled scripts.
- Luciole hides scripts that are writable by group or others, or owned by
  another user. It only lists 64 scripts and inspects 1024 folder entries, so the
  panel warns when those limits are exceeded.
- The plugin writes only inside the scripts folder and its own plugin data
  folder. It spawns `sh`, `stat`, `chmod`, and `ln`, and one of `xdg-open`,
  `gio`, or `luciole` when you open the folder. It makes no network requests.
