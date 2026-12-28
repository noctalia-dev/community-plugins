# Todo.txt on Panel

Manage a Todo.txt file directly from Noctalia's top bar and side panel. A lightweight
Noctalia plugin that adds a **top-bar active-task counter** and a panel where you can
**add**, **complete**, and **return** tasks — without leaving the panel.

> Requires the Noctalia plugin API **v59+**.

## Plugin

| Field | Value |
| --- | --- |
| ID | `riodevelop/todotxt-on-panel` |
| Entries | Bar widget: `tasks`; panel: `tasks-panel` |

## Features

- **Top-bar widget** — a `clipboard`-glyph counter showing the number of active tasks
  (`open: N`, with `N / M` in the tooltip). Click it to open or close the task panel.
- **Task panel** (360 px wide)
  - **Add** a task: type into the input and press `Enter`.
  - **Complete / Return**: a `Done`/`Return` button on every task toggles the `x ` prefix.
  - **Open tasks first**, completed tasks below — a separator is drawn only when both
    groups are non-empty.
  - **Footer** with the configured file path and an **Open file** button. If the file
    doesn't exist yet, the button creates an empty file and opens it in your default editor.
- **Live refresh** — the panel and widget re-read the file on every Noctalia update tick
  and re-render when the content changes (e.g. you edited it in an editor or another tool).
- **Safe writes** — every mutation re-reads the file and verifies the in-memory model still
  matches before writing, so line numbers can't go stale.

## Usage

After installing, the widget appears automatically in the Noctalia top bar.

- **Toggle the panel** by clicking the counter, or from a terminal:

  ```sh
  noctalia msg panel-toggle riodevelop/todotxt-on-panel:tasks-panel
  ```

- **In the panel**
  - **Add**: type a task into the input and press `Enter`.
  - **Complete / return**: click **Done** or **Return** on a task row.
  - **List**: open tasks are listed first, completed tasks below (hide them via the
    `hide_completed` setting).
  - **Open the file**: click **Open file** in the footer to open the todo file in your
    default editor.

## Settings

| Setting | Type | Default | Description |
| --- | --- | --- | --- |
| `file` | file | `~/Tasks.todotxt` | Path to your Todo.txt file. `~` expands to your home directory. |
| `hide_completed` | bool | `false` | Show only open/active tasks; hide completed ones. |
| `hide_open_file` | bool | `false` | Hide the file-path label **and** the "Open file" button from the panel footer. |
| `open_prefix` | string | `open: ` | Prefix for the open-task count, shown in the bar counter and panel header, e.g. `open: ` → `open: 3` (bar) / `open: 3 / 5` (panel). |

Configure them under **Noctalia → Settings → Todo.txt on Panel**. Changes apply on the
next panel render (open, tick, add, or toggle) — no reload needed.

## How it works

The widget and panel share a single pure Luau parser (`lib/parse.luau`) with **no**
Noctalia imports, so it is trivially testable.

- `M.parse(content)` → `(tasks, openCount, totalCount)`. Each non-empty, non-`#` line is a
  task; a task is *done* when its line (after leading whitespace) starts with `x `.
  Each task is `{ line, text, done }` where `line` is the 1-based file line number.
- `M.toggleDone(content, lineNum)` adds or removes the `x ` prefix on a specific line.
- `M.append(content, text)` appends `text` as a new task line, preserving the file's
  trailing-newline convention.

The panel ticks via `update()` on every Noctalia update interval: it re-reads the file,
re-parses, and re-renders only when the content has changed.

## Todo.txt format

Standard Todo.txt conventions:

```
buy milk
call dentist
x finish readme
# this is a comment (skipped)
```

- Lines starting with `#` are comments and are ignored.
- A task is **completed** when it (after leading whitespace) starts with `x `.
- Blank lines are ignored.

## Notes

- The plugin reads and writes the file configured by the `file` setting (default
  `~/Tasks.todotxt`).
- If the file does not exist, **Open file** creates an empty one and opens it in your
  default editor via the OS file opener.
- Every mutation re-reads the file and verifies the in-memory model before writing; if the
  file changed on disk since the last render, the action is skipped and the panel refreshes
  instead, so stale line numbers can't corrupt the file.

## Installation

**Via the Noctalia plugin store**

1. Search for `riodevelop/todotxt-on-panel` in the Noctalia plugin manager.
2. Click **Install**.

**Manually**

1. Copy the `todotxt-on-panel` folder into Noctalia's plugins directory.
2. Reload/restart Noctalia.

The widget (`tasks`) and the panel (`tasks-panel`) appear automatically.

## Project structure

```
todotxt-on-panel/
├── plugin.toml          # Manifest: id, version, settings, widget + panel entries
├── widget.luau          # Top-bar active-task counter widget
├── panel.luau           # Main task panel (add / complete / return + list)
├── lib/
│   └── parse.luau       # Pure Todo.txt parsing + string-mutation helpers
└── translations/
    └── en.json          # Localized labels and help text
```
