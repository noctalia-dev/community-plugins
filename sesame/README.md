# Sesame

Sesame combines a gopass picker and a clipboard history in one keyboard-driven
panel, so you can find a password or an earlier copy and act on it without
leaving the window you are working in.

## Plugin

| Field | Value |
| --- | --- |
| ID | `harukizmoe/sesame` |
| Entries | Bar widget: `bar`; panel: `pick`; service: `history` |

## Requirements

Sesame needs Noctalia 5.6.0 or newer and these commands on `PATH`:

- `gopass`, with a store under `~/.local/share/gopass/stores`.
- `wl-copy` and `wl-paste` from `wl-clipboard`, for clipboard access and image
  capture.
- `wtype` to type a value into the focused window. `ydotool` is used when
  `wtype` is absent.
- `openssl`, for generated passwords and keys and for the encrypted history
  file.
- `file` to read image dimensions, and `coreutils` for `sha256sum`, `base64`,
  and `sleep`.
- `niri` is optional; when present, Sesame restores keyboard focus before
  pasting.

## Usage

Install Sesame from the plugin store, or add
`https://github.com/harukizmoe/sesame` as a plugin source and enable
`harukizmoe/sesame`.

Open the picker with:

```sh
noctalia msg panel-toggle harukizmoe/sesame:pick
```

You can bind that command to a shortcut, or call
`noctalia.togglePanel("harukizmoe/sesame:pick")` from a bar widget. The plugin
also ships a `bar` widget: add it from the bar's Add widget dialog, then click
its key glyph to open the picker.

- **Clipboard** lists copied text and images. Type to filter, press Enter to
  copy, or Ctrl+Enter to type the value into the focused window. Ctrl+p pins or
  unpins a row, and Ctrl+d deletes it.
- **Passwords** lists gopass entry names from `gopass ls --flat`. Selecting a row
  loads its fields with `gopass show -n`, without decrypting the password. Copy,
  paste, type, reveal, edit a field, change the password, or create an entry with
  Ctrl+n. Ctrl+d asks for confirmation before it runs `gopass rm`.
- Up and Down move the selection, Ctrl+1 and Ctrl+2 switch views, and Esc closes
  the panel. Clicking a row selects it; clicking the selected row again pastes
  it.

## Settings

| Setting | Type | Default | Description |
| --- | --- | --- | --- |
| `history_limit` | `int` | `200` | Clipboard entries kept before old unpinned rows are dropped. |
| `copy_clear_seconds` | `int` | `45` | Seconds before a password copied from gopass is removed from the clipboard. `0` keeps it. |
| `default_action` | `select` | `copy` | What Enter does with the selected row: copy it or type it into the focused window. |
| `persist_history` | `bool` | `true` | Save clipboard text history to disk, encrypted. Turning it off deletes the saved file. |

## Notes

- Values copied from gopass are excluded from the clipboard history by digest.
  The clipboard is cleared after `copy_clear_seconds` if it still holds that
  value.
- Text history is written to the plugin data directory as `history.enc`,
  encrypted with AES-256-CBC under a key read from gopass
  (`personal/sesame-history-key`). The key is created on first use and never written to
  plugin data. Images are cached under `images/`, capped at 20, and deleted when
  they leave the list or the service stops.
- The service polls the clipboard once a second and runs
  `niri msg --json focused-window` to track the window that opened the panel.
  Image capture runs `wl-paste` and `file`. Password actions run `gopass` and
  `openssl`. Nothing is sent over the network.
- Sesame is designed for Wayland. On compositors other than Niri, paste still
  works through `wtype`, but the panel cannot restore focus to the window it was
  opened from.
