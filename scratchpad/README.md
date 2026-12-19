# Scratchpad

Plain-text sticky notes for the Noctalia bar: a stack of notes on the left, a
big editor on the right. A note is just text — no titles, no extra fields; the
first non-blank line of the body automatically becomes its name in the list.
Changes auto-save as you type, and the pad follows your shell theme (or stays
in a fixed light/dark palette). Everything is stored locally: no network
access, no model, no external helper beyond one declared command.

## Plugin

| Field | Value |
| --- | --- |
| ID | `xinghui/scratchpad` |
| Entries | Bar widget: `launcher`; panel: `pad`; shortcut: `open` |

## Requirements

- `xdg-open` — only used by the data-folder button in the editor footer; declared in
  `dependencies` in plugin.toml.

## Usage

Open the pad from the bar button (add "Scratchpad" from the widget picker),
from the control-center tile, or with:

```sh
noctalia msg panel-toggle xinghui/scratchpad:pad
```

- **New note** — the `+` button in the slim toolbar, or `Ctrl+N` while the
  panel has keyboard focus.
- **Edit** — type in the editor; changes auto-save within a second or two
  after you stop typing. The list name follows the first non-blank line as you
  type.
- **Paste** — ordinary `Ctrl+V`: the editor is a plain text field, so any
  formatting is dropped automatically and only the text lands at the caret.
  Invisible leftovers from web copies (zero-width spaces, BOM, soft hyphens,
  CRLF endings) are stripped silently on every edit; composed emoji are safe.
  Emoji and other Unicode work normally.
- **List rows** — one-line: the note title (first non-blank line). Hovering
  reveals a squared-off delete button.
- **Delete** — hover a row, click the delete button (it turns solid red), then
  click it again to confirm. A click within 400 ms of arming counts as a
  double-click and is ignored, so two fast clicks never delete in one motion.
  The request cancels itself after about 4 seconds, when you click the row, or
  when you switch notes.
- **Data folder** — the folder icon in the editor footer opens the plugin's
  data directory in your file manager (via `xdg-open`).
- **Colour mode** — set `color_mode` in the plugin settings to `auto` (follow
  the shell theme), `dark`, or `light`. Pinned modes keep the pad in one
  palette even when the shell uses the other.

## Settings

| Key | Type | Default | Description |
|---|---|---|---|
| `label` | string | `Scratchpad` | Text shown on the bar button. |
| `color_mode` | select | `auto` | `auto` follows the shell palette; `dark` / `light` pin the pad to a fixed palette. |

## IPC

All events target the panel and require it to be open:

```sh
P="noctalia msg plugin xinghui/scratchpad:pad all"
$P list              # notify with the note list
$P new "first line"  # create a note (payload becomes its body)
$P select 2          # switch to note 2
$P add "more text"   # append text to the current note
$P delete            # delete the current note immediately
$P confirm-delete    # two-step delete: first call arms, second deletes
```

The `delete` event executes immediately (a typed command is explicit intent),
while the UI button and `confirm-delete` use the two-step confirmation.

## Notes

- Data lives in the plugin's private directory:
  `~/.local/state/noctalia/plugins/data/xinghui/scratchpad/`
  - `notes.json` — all notes: `[{ id, text, time, mtime }, …]`
  - `state.json` — `{ lastId }`; the pad reopens on the note edited last
  - `notes.json.bak` — written before a corrupt, unreadable, or partly invalid
    `notes.json` is rebuilt or repaired (an unreadable original is moved aside
    intact first)
  - `notes.json.tmp` — short-lived write buffer, renamed over `notes.json` only
    after a complete write succeeds
- Recovery and repairs are backup-gated: invalid entries, duplicate ids, null
  array slots, and non-string `text` fields are handled without losing the
  original file. The raw `notes.json` is copied to `notes.json.bak` before any
  repair is saved; if that backup fails, every overwrite stays blocked and is
  retried on the panel tick. A non-string `text` is kept as text (objects and
  arrays as their JSON source) instead of being discarded.
- Writes are atomic (`notes.json.tmp` → rename); a failed write keeps edits
  dirty across close/reopen and retries with a ~3 s back-off.
- Privacy: fully offline. No network calls, no model, and the only spawned
  process is `xdg-open` on the data-folder button. Notes never leave the
  machine.
- Single instance: opening one panel position closes the others — two panels
  never run side by side, so their lists can never go stale or overwrite each
  other's saves.
- Typing repaints immediately: the list name and character count follow every
  keystroke. Auto-save is an idle debounce: it writes on the panel tick once
  typing has been quiet for ~0.9 s, checkpoints roughly every 5 s while you
  type non-stop, and retries a failed write with a ~3 s back-off.
- Saved state is silent by design (auto-save is assumed); the footer only
  shows "Unsaved" while typing and "Save failed" if a write fails.
- Opening the panel and switching notes use a short (~150–180 ms) fade/slide
  driven by `onFrameTick`; frame callbacks stop as soon as the animation ends.
- The panel's one-second update tick only runs while the panel is open;
  closing it saves pending edits, and edits are also flushed on reload,
  disable and shutdown.
- The panel is declared `persistent`: closing it only hides the surface
  instead of destroying it, so reopening is instant and the close animation
  never waits on a layer-surface teardown.
