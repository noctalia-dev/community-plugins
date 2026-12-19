# Pinboard

Desktop shortcut blocks for Noctalia: one block per shortcut, pinned wherever
you like on the desktop. Each block draws an entry that already lives in your
Desktop folder (a `.desktop` launcher, a folder or a plain file) and launches it
on click. Blocks are added from the desktop widget editor like any other widget
and placed independently.

## Plugin

| Field | Value |
| --- | --- |
| ID | `evergaster/pinboard` |
| Entries | Desktop widget: `icons` |

## Requirements

`xdg-utils` (`xdg-open`) on `PATH`, used to open folders and plain files. Entry
commands come from the user's own `.desktop` files, which they manage.

## Usage

1. Enable the plugin in **Settings -> Plugins**.
2. Add one block per shortcut you want: **Desktop widgets -> Add widget ->
   Pinboard** (type `evergaster/pinboard:icons`). Move and resize each block in
   the desktop widget editor.
3. Open the block's settings and set **Shortcut** to the entry it should show:
   the file or folder name in the Desktop folder (`Fortnite.desktop`, `Concat`),
   its visible name (`ATK HUB`, `Rocket League`), a full path, or a unique
   fragment of either (`rocket`).
4. Click the block to launch the shortcut.

With **Shortcut** empty the block lists what the Desktop folder holds: every row
launches its entry, and the list doubles as a reference for the setting. When
the value matches nothing, or several entries, the block says so instead of
launching something.

The Desktop folder comes from `XDG_DESKTOP_DIR` in `~/.config/user-dirs.dirs`,
falling back to `~/Escritorio`. The list refreshes every 3 seconds, so new or
removed entries show up without touching anything.

Entries are drawn from what the folder already contains:

- `.desktop` of type `Application`: its `Name` (localized `Name[<lang>]`
  following Noctalia's language), its `Icon` and its `Exec`. `Terminal=true`
  sends the command to Noctalia's terminal and `Path=` is entered first.
  Entries with `Hidden=true` or `NoDisplay=true` are skipped.
- `.desktop` of type `Link`: its `URL`, opened with `xdg-open`.
- Folders: folder icon, opened with `xdg-open`.
- Plain files: icon by extension, opened with `xdg-open`.

Dotfiles and dotfolders are ignored.

## Settings

| Setting | Type | Default | Description |
| --- | --- | --- | --- |
| `target` | `string` | empty | Entry to show: file or folder name in the Desktop folder, visible name, full path, or a unique fragment of either. Empty lists the available entries. |
| `icon_size` | `int` | `48` | Icon side in logical pixels (16 to 256). Applies with or without the background card. |
| `show_name` | `bool` | `true` | Draw the name under the icon. Turned off, the block shows the icon alone. |

### Background card

The card is not a plugin setting: every desktop widget gets Noctalia's own
`background` switch in the same widget inspector, together with
`background_color`, `background_opacity`, `background_radius` and
`background_padding`. With the card on, the host draws the card and its padding
around the icon and name. With it off there is no padding: the block shrinks to
the icon (plus the name line when `show_name` is on), and if the block has a
fixed box size the host scales the content to fill it.

## Notes

- **Read-only.** The plugin lists and reads the Desktop folder; it never
  creates, edits or deletes files.
- **Processes spawned.** Launching a `.desktop` `Application` runs its own
  `Exec` line through `/bin/sh -c` (or in Noctalia's terminal when
  `Terminal=true`, after a `cd` into `Path=` when present). `.desktop` `Link`
  entries, folders and plain files go through `xdg-open <path-or-url>`. Nothing
  is spawned for a `target` that matches nothing.
- **Files read.** `~/.config/user-dirs.dirs`, the entries of the Desktop folder
  and the `.desktop` files among them.
- No network access, no IPC events and no background service.
- On-screen text (settings labels, list hint, messages) follows Noctalia's
  language through `translations/`.
- Tested with Noctalia 5.8.0 on Umbriel.
