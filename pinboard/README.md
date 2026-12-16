# Pinboard

Keep the clipboard content you want to use again. Pinboard saves text and images from the clipboard to a
persistent list, and adds simple coloured notes next to it.

## Plugin

| Field | Value |
| --- | --- |
| ID | `torvaldz/pinboard` |
| Entries | Bar widget: `widget`; panel: `panel`; shortcut: `tile`; service: `service` |

A **pinned item** is a text or an image saved from the clipboard. A **NoteCard** is a note with a title, a text and
one of six colours.

## Requirements

- `wl-paste` and `wl-copy`, from the `wl-clipboard` package: pin and copy images, and create a NoteCard from the
  selected text. Without them only text can be pinned and copied.
- `sha256sum`, from `coreutils`: recognise an image that is already pinned. Without it images cannot be pinned.

Pinboard works on any compositor supported by Noctalia.

## Usage

Enable the plugin, then use any of its entries:

- **Bar widget** (`torvaldz/pinboard:widget`): add it to a bar in Settings. Left click opens the panel, right click
  pins the clipboard.
- **Shortcut** (`torvaldz/pinboard:tile`): add it under Home Shortcuts in Settings. It opens the panel on the Pinned
  tab.
- **Panel** (`torvaldz/pinboard:panel`): open it with the command below, for example from a key binding.

```sh
noctalia msg panel-toggle torvaldz/pinboard:panel
```

The `service` entry runs in the background and needs no setup.

### Pinned tab

- Press **Pin current clipboard** to save what you copied last. Pinning the same content again moves it to the top.
- Click an item to copy it back and close the panel.
- Drag an item to reorder the list.
- Delete an item with the trash button. The notification has an **Undo** button.
- Search looks in the full text of every item. It ignores case for unaccented letters only, and hides images.

### Notes tab

- Press **New** to write a NoteCard. It is saved while you type.
- Click a card to open it, or drag it to another position.
- Export one card or all of them as `.txt` files.

### Clipboard history column

The panel shows Noctalia's clipboard history beside the tabs only when Noctalia exposes the
`noctalia.clipboardHistory` API to plugins. No released version does yet: see
[noctalia-dev/noctalia#3947](https://github.com/noctalia-dev/noctalia/issues/3947). Without it the tabs use the whole
panel, and everything else works the same.

## Settings

| Setting | Type | Default | Description |
| --- | --- | --- | --- |
| `max_image_mb` | `int` | `10` | Largest image that can be pinned, in MiB, from 1 to 100. |
| `export_dir` | `folder` | `~/Documents/Pinboard` | Folder for exported NoteCards. It is created at the first export. |
| `show_count` | `bool` | `false` | Bar widget setting: shows the number of pinned items next to the icon. Nothing is shown when there are none. |

## IPC

```sh
# Pin the current clipboard
noctalia msg plugin torvaldz/pinboard:service all pin

# Create a NoteCard from the selected text (primary selection)
noctalia msg plugin torvaldz/pinboard:service all note-from-selection

# Export every NoteCard to the export folder
noctalia msg plugin torvaldz/pinboard:service all note-export-all

# Write the ids of the pinned items and of the NoteCards to the Noctalia log
noctalia msg plugin torvaldz/pinboard:service all dump
```

These commands act on one item, with an id taken from `dump`:

| Event | Payload | Effect |
| --- | --- | --- |
| `copy` | `<id>` | Copies the item to the clipboard. |
| `delete` | `<id>` | Deletes the item. |
| `restore` | `<id>` | Restores a deleted item, until the plugin or Noctalia restarts. |
| `move` | `<id> before:<other-id>` or `<id> after:<other-id>` | Moves the item. |
| `note-delete`, `note-restore`, `note-export` | `<id>` | The same for one NoteCard, or exports it. |
| `note-move` | `<id> before:<other-id>` or `<id> after:<other-id>` | Moves the NoteCard. |
| `pin-history` | `<entry-id>` | Pins a text entry of the clipboard history, with an id from `noctalia msg clipboard-list`. Needs the API described above. |

### Key bindings on Niri

Add these lines inside the `binds` section of `~/.config/niri/config.kdl`:

```kdl
Mod+P { spawn "noctalia" "msg" "panel-toggle" "torvaldz/pinboard:panel"; }
Mod+Shift+P { spawn "noctalia" "msg" "plugin" "torvaldz/pinboard:service" "all" "pin"; }
Mod+Shift+N { spawn "noctalia" "msg" "plugin" "torvaldz/pinboard:service" "all" "note-from-selection"; }
```

## Notes

### Privacy

Pinned texts, images and NoteCards are stored as **plain, unencrypted files**. Do not pin passwords or other secrets.
Pinning an entry of the clipboard history copies its text out of Noctalia's own history storage.

### Processes and files

- **Network**: none.
- **Processes**: `wl-paste` reads the clipboard and the selected text, `wl-copy` copies an image back, `sha256sum`
  compares images. Some of these commands run through the shell to redirect their input or output to a file.
- **Data folder**: `~/.local/state/noctalia/plugins/data/torvaldz/pinboard`, or the same path under `$XDG_STATE_HOME`.

| Path in the data folder | Content |
| --- | --- |
| `pins.json` | The list of pinned items, with a short summary of each text. |
| `texts/` | One plain text file for each text. |
| `images/` | The pinned images. |
| `notes/`, `notes-order.json` | The NoteCards and their order. |
| `trash/` | Deleted items, kept for Undo and removed at the next start. |
| `*.tmp`, `images/.incoming-*` | Temporary files of a save or a pin in progress. |
| `recovered/`, `*.corrupt*` | Only after damage: files that were kept instead of being removed. |

- **Export folder**: the `.txt` files of the NoteCards you export. Existing files are not replaced: a number is added to
  the name.

Pinboard makes no backups. To make one, copy the whole data folder while the plugin is disabled. Pinboard never empties
`recovered/`, which can hold texts you have deleted since: remove it yourself when you no longer need it.

### Limits

- 150 pinned items, and 1 MiB for each text.
- 150 NoteCards, with 4 KiB of text each.
- 256 bytes for the search text.
