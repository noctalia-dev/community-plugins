# Kanban

A kanban board for Noctalia, one click away in the bar. Drag cards between
columns, split work into workspaces, break tasks into subtasks and keep the
details in markdown. Everything is stored locally; there are no accounts and no
network access.

## Plugin

| Field | Value |
| --- | --- |
| ID | `sebastianll28/llkanban` |
| Entries | Bar widget: `toggle`; panel: `board` |

## Requirements

No external programs, accounts, network access or compositor-specific features
are required. The plugin needs Noctalia plugin API 43 (Noctalia v5.4.0 or
later).

## Usage

Add the `toggle` widget from Noctalia's widget picker and click it to open or
close the board. Next to its icon the widget shows how many tasks are pending
across all workspaces, meaning not in a closed column. Its tooltip breaks the
number down per workspace, and the number hides at zero. To open the board
from a compositor shortcut, bind:

```sh
noctalia msg panel-toggle sebastianll28/llkanban:board
```

The board takes the keyboard as soon as it opens, with the cursor in the new
task field, so a shortcut is enough to jot down a task: press it, type the
title and press **Enter**. Use `panel-open` instead of `panel-toggle` if the
shortcut should never close the board.

### Board

- Type a title in the top field and press **Enter** to add a task to the first
  column.
- Click a card to open the task. Drag it to another column, or between two
  cards to reorder it.
- A card shows the title on up to two lines, how many subtasks are left and
  an icon when the task has a description.
- Each workspace starts with **To do**, **In progress** and **Done**. Add a
  column with the **+** tile after the last one; the pencil in a column header
  renames it, moves it left or right, or deletes it. The last column cannot be
  deleted.
- Turn on **Closed** in a column's edit controls when its tasks are finished
  or discarded (for example **Done**, **Archived** or **Discarded**). Closed
  columns show a check icon and their tasks do not count as pending. A new
  workspace starts with **Done** closed.
- When tasks pile up, for example in **Done**, the checklist button in a
  column header starts a selection. Click cards to pick them, or tick
  **Select all** to pick every task in the column (tick it again for none),
  then hide, show again or delete the picked ones in one go. Deleting asks for
  confirmation first.
- Hidden tasks stay in the column and in the task list but leave the board. The
  column header counts them apart, as in **Done (3 + 9 hidden)**, and a
  **Show N hidden** button at the bottom of the column brings them back
  faded until the panel closes. A hidden task moved to another column shows
  again.

### Workspaces

The row under the title lists the workspaces. Click one to switch to it, **+**
to add one, and the buttons on the right to rename or delete the current one.
The last workspace cannot be deleted.

### Task detail

Opening a task replaces the board with its detail:

- **Title**: the pencil next to it renames the task and the trash deletes it.
- **Move**: a column selector and up/down buttons move or reorder the task
  without dragging. Up and down step over hidden tasks.
- **Subtasks**: add them with **Enter**, mark them done with the switch, rename
  or delete them. Subtasks have no subtasks of their own and do not appear in
  the task list.
- **Description**: free text in markdown, always ready to type in. The eye next
  to the heading shows it rendered and the pencil goes back to the text. It
  saves itself after a short pause, on **Ctrl+Enter**, when leaving the task and
  when the panel closes.

### Task list

The list button in the header shows every task of the current workspace in
board order, with its column and subtask progress. Type to filter by title.
Turn on **All workspaces** to include the other workspaces; opening one of
their tasks switches to that workspace.

### Import and export

The database button in the header opens **Import and export**. Type a path
that is absolute or starts with `~/` (the default is `~/llkanban-export.json`):

- **Export** writes every workspace, with its columns, tasks, subtasks and
  descriptions, to that JSON file. It asks first if the file already exists or
  if a workspace cannot be read and would be left out.
- **Import** reads such a file, up to 4 MB, and adds its workspaces as new ones.
  Existing workspaces are never changed; an imported workspace whose name is
  taken gets a suffix such as `(2)`. The active workspace stays the same.
- **Delete everything**, under **Delete all data**, removes every workspace
  and task and leaves an empty **Default** workspace, for example before
  importing a backup so its workspaces do not land next to the current ones.
  It stays disabled until `delete` is typed in the field next to it.

## Settings

| Setting | Type | Default | Description |
| --- | --- | --- | --- |
| `force_delete` | `bool` | `false` | Deletes columns and workspaces together with their tasks. When off, a column or workspace must be empty before it can be deleted. |

Deleting a task, or a column or workspace that still has tasks, asks for
confirmation first. Subtasks and empty columns or workspaces are deleted right
away.

### Panel position

Noctalia adds its standard panel settings to the board, under **Settings →
Plugins** (gear on the Kanban row):

| Setting | Default | Description |
| --- | --- | --- |
| Placement | `attached` | **Attached** opens the board against the bar; **Floating** opens it detached. |
| Position | `auto` | Where a floating board opens, such as `center` or `top_left`. An attached board only uses it to pick the end of the bar it aligns to. |
| Open Near Click | on | Opens the board next to the bar widget that toggled it instead of at **Position**. |
| Layer | `top` | `overlay` keeps a floating board above fullscreen windows. |

To open the board at a fixed spot, set **Floating**, choose a **Position** and
turn off **Open Near Click**.

## Notes

### Storage and side effects

- Data lives in the directory returned by `noctalia.pluginDataDir()`:
  `workspaces.json` holds the workspace list and the active one, and each
  workspace has its own `ws_<id>.json` with columns, tasks, subtasks and
  descriptions.
- Files are written to a temporary file and renamed over the original, so
  closing the shell during a save never leaves a half-written file.
- A workspace file that cannot be read is reported and left in place. If
  `workspaces.json` itself cannot be read, it is kept as
  `workspaces.json.<time>.bad` and the list is rebuilt from the workspace files.
- Data from versions before workspaces existed (`ws_default.json`) is adopted
  as the first workspace and the old file is removed.
- Outside that directory the plugin only touches the path typed in **Import
  and export**, and only when **Export** or **Import** is pressed. Export writes
  `<path>.tmp` next to it first and renames it into place.
- The plugin makes no network requests, starts no processes and runs no remote
  code.

### Limitations

- The panel is 1000 × 480 px. Noctalia fixes panel sizes in the manifest, so it
  cannot be resized.
- Drag and drop works with the pointer only; use the move controls in the task
  detail from the keyboard.
- The interface is in English only.

## License

MIT
