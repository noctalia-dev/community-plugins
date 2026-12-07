# Prompt Library

Keep reusable prompts in categories and subcategories, then copy them or paste
them straight into the window you were working in.

## Plugin

| Field | Value |
| --- | --- |
| ID | `ghillb/prompt-library` |
| Entries | Bar widget: `launcher`; panels: `library`, `editor` |

## Requirements

Noctalia v5 with plugin API 33 or newer.

Optional: `wtype` on `PATH` and a compositor with the Wayland virtual keyboard
protocol, such as Hyprland, Sway or niri, to paste into the previous window.
Paste is off by default; without it, prompts are copied to the clipboard and the
paste button is hidden.

## Usage

Enable the plugin and add its `launcher` widget to your bar. Click the widget,
then select **Add prompt**. Give the prompt a title and its text. Optionally pick
a category and subcategory, or choose **New…** in either list to name a new one.

Click a prompt or press Enter to use it. Each row has buttons to copy the prompt
and, with paste turned on, paste it into the previous window. **More actions** swaps them for edit, pin
and delete buttons; right-click it for the same actions as a menu. Deleting asks
for confirmation in the row. Type to search titles, categories
and prompt text. Up and Down move the selection; Shift+Enter copies the selected
prompt. Tab and Shift+Tab step through the selected row's buttons and then the
header buttons, and Enter presses the focused one. In Tree view, categories are selectable too: Right opens a category or
steps into it, Left closes it or steps out, and Enter or Tab toggles it.

The **Tree** and **List** buttons switch between categories and one flat list.
In Tree view, the expand button opens every category, or closes them all when
any is open. Pinned prompts and the three most recently used prompts appear at
the top; pinned prompts are left out of Recent unless you turn that off.

Paste is off by default. Turn it on with the `paste_shortcut` setting: pick a
shortcut, or **Follow Noctalia** to use the shortcut from Noctalia's clipboard
auto-paste setting (`[shell] clipboard_auto_paste`). Paste copies the prompt,
closes the panel and sends the shortcut to the window that had focus.

> [!WARNING]
> The plugin cannot check which window receives the paste. If focus moves
> during the delay, the prompt (and Enter, with `insert_press_enter` on) goes to
> that window instead.

```sh
noctalia msg panel-toggle ghillb/prompt-library:library
noctalia msg panel-toggle ghillb/prompt-library:editor   # add a new prompt
```

To open the library next to the bar icon from a keyboard shortcut, bind this
command in your compositor. It sends the bar widget a `toggle` event:

```sh
noctalia msg plugin ghillb/prompt-library:launcher focused toggle
```

## Settings

| Setting | Type | Default | Description |
| --- | --- | --- | --- |
| `row_action` | `select` | `insert` | Clicking a prompt or pressing Enter pastes it (`insert`) or copies it (`copy`). Paste falls back to copy while it is off or unavailable. |
| `paste_shortcut` | `select` | `off` | `off` hides paste. `follow` uses Noctalia's clipboard auto-paste setting; `ctrl_shift_v`, `ctrl_v` or `shift_insert` choose a shortcut. |
| `insert_press_enter` | `bool` | `false` | With paste on, press Enter right after pasting, for example to submit the prompt in a chat box. |
| `icon` | `select` | `books` | Icon for the bar widget and panel header: `books`, `prompt`, `library`, `message-chatbot`, `sparkles`, `bookmarks`, `quote`, `notes`, `script`, `ai`, `message-circle-bolt` or `clipboard-text`. |
| `show_view_switch` | `bool` | `true` | Show the Tree and List buttons in the panel header. |
| `open_in_list_view` | `bool` | `false` | Open in List view, with every prompt in one list. |
| `tree_open_state` | `select` | `collapsed` | Categories open `collapsed`, `expanded`, or as last left (`remember`). |
| `show_recent` | `bool` | `true` | List the three most recently used prompts at the top. |
| `recent_skip_pinned` | `bool` | `true` | Leave pinned prompts out of Recent, since they already appear at the top. |
| `paste_delay_ms` | `int` | `150` | Milliseconds to wait after closing the panel before pasting (0–2000). |
| `library_file` | `file` | empty | JSON file that stores prompts. Empty uses `prompts.json` in the plugin data folder. Keep it in a folder only you can write to. |

## Notes

Prompts are stored as JSON:

```json
{
  "version": 1,
  "prompts": [
    {
      "id": "unit-tests",
      "title": "Write unit tests",
      "category": "Coding",
      "subcategory": "Testing",
      "text": "Write unit tests for this function, covering edge cases and error paths.",
      "pinned": true
    }
  ]
}
```

`category`, `subcategory` and `pinned` are optional; a subcategory needs a
category. The panel reads the file each time it opens, so it can also be edited
by hand or kept in Git. Saving writes a temporary file beside it and renames it,
so keep the file in a folder only you can write to. Saving keeps fields and
records the plugin does not use. If the file cannot be read, the panel shows the
error and keeps the last valid prompts; the editor will not overwrite a file it
cannot read, or one with `null` values or empty lists.

The editor opens as a floating panel in the centre of the screen and closes
when you save, delete or cancel. Change its position with the `editor`
Placement and Position settings.

The plugin also writes `state.json` (recent prompts and expanded categories) to
its data folder. It runs `wtype -s 1` once to check paste support, and each paste
runs `sh -c 'sleep …; exec wtype …'` to send the shortcut. There is no network
access. Removing the plugin leaves your prompts in place.
