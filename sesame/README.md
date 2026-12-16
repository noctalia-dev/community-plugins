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

Sesame needs Noctalia 5.4.0 or newer and these commands on `PATH`:

- `gopass`, with a store under `~/.local/share/gopass/stores`.
- `wl-copy` and `wl-paste` from `wl-clipboard`, for clipboard access and image
  capture. Sensitive copies use `wl-copy --sensitive`, available in
  `wl-clipboard` 2.3.0 and newer; older versions refuse the secret copy and
  notify instead of writing a plain offer.
- `wtype` to type a value into the focused window. `ydotool` is used when
  `wtype` is absent or fails.
- `openssl`, for generated passwords and keys and for the encrypted history
  file.
- `file` to read image dimensions, `grep` for the niri focus check, and
  `coreutils` for `sha256sum`, `base64`, and `sleep`.
- `niri` is required for type and paste. Sesame records the focused window
  through its IPC socket when the panel opens, falling back to the most
  recently focused window when niri reports none, and polls the focused
  window id for up to one second after; without that confirmation it types
  nothing.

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
  loads the full entry with `gopass show -n --password=false` and masks the
  password line; the password is decrypted into memory. Copy, paste, type,
  reveal, edit a field, change the password, or create an entry with Ctrl+n.
  Ctrl+d asks for confirmation before it runs `gopass rm`.
- Up, Down, PageUp, and PageDown move the selection; PageUp and PageDown move by
  5. Ctrl+1 and Ctrl+2 switch views, and Esc closes the panel. Clicking a row
  selects it; clicking the selected row again pastes it.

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
  encrypted with AES-256-CBC and PBKDF2-SHA256 under a key read from gopass
  (`personal/sesame-history-key`). The ciphertext is not authenticated; the
  plugin data directory is owner-only (`0700`), so tamper detection is out of
  scope. The key is created on first use and never written to plugin data.
  Images are cached under `images/`, capped at 20, and deleted when they leave
  the list or the service stops.
- Clipboard text entries are capped at 16 KiB. Older saved entries up to 64 KiB
  still load.
- The picker keeps up to 100 matches and renders a 20-row window around the selection. Use the search to reach older entries.
- If the saved history cannot be loaded, the panel says so and keeps new copies
  in memory until the file or key is fixed.
- The service polls the clipboard once a second. Image capture runs `wl-paste`
  and `file`. Password actions run `gopass` and `openssl`. Sesame itself makes no
  network requests. gopass may push to its configured git remote after
  `gopass insert`, `gopass rm`, or the first-run `gopass generate` for the
  history key when `core.autopush` is enabled; Sesame does not change gopass
  settings.
- Type and paste record the focused window (or the most recently focused one
  when niri reports none) through `niri msg --json windows` when the panel
  opens, then poll the focused window id for up to one second. A mismatch copies
  the value for paste and types nothing; type writes nothing.
- Sesame is designed for Wayland. On compositors other than Niri, type and paste
  do not inject input because focus cannot be confirmed. Paste copies the value.
