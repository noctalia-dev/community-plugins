# Vikunja

Today's and overdue Vikunja tasks on the bar, a panel to add, complete and postpone them, and a
`/vk` launcher provider for quick capture.

## Attribution

This is an independently maintained enhanced version of the original
[Vikunja Noctalia plugin](https://github.com/noctalia-dev/community-plugins/tree/main/vikunja),
originally created by **omertahaoztop**. The original plugin's MIT licence is
declared in its manifest. This version retains that attribution and builds
upon the original implementation with additional task-management features.

## Plugin

| Field | Value |
| --- | --- |
| ID | `ahutch000/vikunja-manager` |
| Entries | Bar widget: `status`; panel: `manager`; service: `service`; launcher: `vk` |
| Launcher Prefix | `/vk` |

## Requirements

- Network access to a Vikunja instance (developed and tested against **v2.6.0**; the plugin uses the
  `/api/v1/tasks` filter API, which older releases spell differently)
- An API token from **Settings → API Tokens** in Vikunja. Reading needs `projects:read` and
  `tasks:read`; add/complete/postpone additionally need `tasks:create` and `tasks:update`.
- `xdg-open` on `PATH` (opens a task or project in Vikunja; declared in `plugin.toml`)

## Usage

Configure **Base URL** (origin only, no `/api`) and **API token** under plugin settings.

Add the **status** bar widget (`ahutch000/vikunja-manager:status`). It counts the tasks due **today** plus
the ones already **overdue**, turns red while anything is overdue, and lists the next tasks in its
tooltip. Click opens the manager panel, right-click refreshes.

Tabs sit in the panel header next to the title.

Panel tabs:

- **Today** — overdue first, then what is due today. Pick a row for **Complete**, **+1 day**,
  **+3 days**, **Open in Vikunja**, **Copy title**, and **Edit**.
- **Upcoming** — everything inside the **Upcoming window** (`soon_days`).
- **Projects** — every project with its open-task count (counted on demand, one sweep of the open
  tasks). Pick a project (or **Show tasks**) to browse **that project's** open tasks: kanban
  projects are grouped by their own bucket names, everything without a bucket lands under
  **No bucket**, and tasks without a due date are included — so a “Plans” or “Book list” project is
  just as browsable as the due-date driven views. **Open in Vikunja**, **← Projects** and every row
  action work there too; a task's own **Project tasks** button jumps straight to its project.
  Rows can be **dragged onto another bucket** to move the task. In the board view the selected task's
  toolbar replaces **Postpone** with a button for each bucket the task is not already in, which also
  reaches buckets below the fold — dragging only works between buckets that are currently visible,
  because Noctalia does not scroll the list while a drag is in progress. A board always shows every task state —
  finished tasks stay in their bucket with a check mark — so the different states a task can be in
  remain visible. The toolbar button reads **Reopen** for a completed task instead of **Complete**.
  The **Compact** toggle (header icon) removes the vertical gaps between tasks in every view.

**Task editing** (Today, Upcoming, and project board view):

- **Edit** button on each task opens a detail view where you can modify:
  - Task title
  - Description
  - Due date (set specific date in YYYY-MM-DD format, or clear)
  - Priority (None, Low, Medium, High, Urgent, DO NOW)
- Updated HH:MM:SS timestamp appears in the header next to the server host and the today/overdue counts (under the title/tabs); the "Tasks due today and overdue" subtitle text is gone.
- All changes are saved together in a single request, with immediate feedback.

**Filtering & sorting** (Today and Upcoming tabs):

- **Filter input** — type to filter tasks by title, project, or due date text.
- **Show completed** toggle — fetch and include completed tasks in the list.
- **Sort by** — Due date, Priority, or Title.
- Completed tasks show a tick in the Today tab when "Show completed" is on. Overdue tasks
  show a red circle instead of the normal green one.
- **Sort order** — Ascending or Descending.

Task rows show a coloured priority badge before the title when a task has one — green for Low,
amber for Medium, orange for High, red for Urgent and DO NOW. Action feedback
(e.g. “Completed …”) hides itself after three seconds.

**Multi-selection & bulk actions** (all tabs and project board view):

- **Left-click** a task — selects only that task (existing behaviour).
- **Right-click** a task — toggles it in/out of the multi-selection.
- **Ctrl+A** — select all visible tasks; press it again to deselect them all.
- **Escape** — clear the selection.
- Selection is cleared when you close the panel, switch tabs, or when the selected tasks disappear.
- Clicking empty space (not a button) clears the selection.

> The Noctalia panel API does not report mouse modifier keys (`UiClickHandler` takes no
> arguments and there is no modifier-state query), so Ctrl+click and Shift+click cannot be
> detected. Right-click is the reliable toggle gesture; there is no mouse range-select.
- When more than one task is selected, a **bulk-action toolbar** appears with:
  - **Complete selected** — completes all incomplete tasks in the selection.
  - **Reopen selected** — reopens all completed tasks in the selection.
  - **Postpone selected +1 day / +3 days** — postpones tasks that have a due date.
  - **Move selected to …** — moves selected tasks to another bucket (project board view only).
  - **Open in Vikunja** — opens the first selected task.
  - **Copy titles** — copies all selected task titles to the clipboard.
- Mixed selections (completed + incomplete, with/without due dates) are handled sensibly:
  actions only apply to tasks where they are valid.
- Selection is cleared when changing tabs, projects, or when the visible task list changes.

The add controls are grouped in a box at the top of the panel. The top row holds the settings
selectors — priority (None / Low / Medium / High / Urgent / DO NOW), project, due-offset menu
(Today / Tomorrow / +3 days / +7 days / Custom — Custom covers the menu's text with a typeable
days field while keeping its arrow, so the arrow still opens the preset menu), and the bucket selector when the project has a kanban view — followed
by the **Add** button. The task title input sits on its own full-width row below them. Enter and the
**Add** button do the same. New tasks are created with the chosen priority and due today at the due
hour in the selected project (the **Default project** when none is selected). When the project has a
kanban view, the bucket selector lets the new task be filed straight into a bucket (default: no
bucket). The old 'added to {project}, due today' hint is no longer shown.

Launcher:

- `/vk <text>` — the first row adds `<text>` (due today, default project), the following rows are
  matching open tasks; activating one opens it in Vikunja.
- `/vk done <text>` — completes the best match.
- `/vk projects` — projects with their open counts.

```sh
noctalia msg panel-toggle ahutch000/vikunja-manager:manager
```

### Today

![Today tab](screenshots/today.png)

### Upcoming

![Upcoming tasks](screenshots/upcoming.png)

### Projects

![Projects with open counts](screenshots/projects.png)

### Task editing

![Task editing](screenshots/todayTaskEdit.png)

### Multi-selection

![Selected tasks and bulk actions](screenshots/todayTaskSelected.png)



## Settings

| Setting | Type | Default | Description |
| --- | --- | --- | --- |
| `base_url` | `string` | `https://vikunja.example.com` | Vikunja origin, no trailing `/api`. |
| `api_token` | `string` | _(empty)_ | API token used as `Authorization: Bearer …`. |
| `default_project` | `string` | _(empty)_ | Project name or numeric id that quick add and `/vk add` use; empty takes the first project Vikunja returns. |
| `soon_days` | `int` | `7` | Days ahead covered by the Upcoming tab and the widget's lookahead (1–60). |
| `timezone` | `string` | `Europe/Istanbul` | Time zone used for “today”, day boundaries and the due dates sent to Vikunja. |
| `refresh_interval` | `int` | `60` | Poll interval in seconds (15–3600). |
| `notify_on_due` | `bool` | `true` | Notify once when a task becomes overdue. |
| `default_sort` | `select` | `due` | Initial sort field in the panel (due date, priority, or title); the panel's Sort by control overrides it for the session. |
| `default_sort_order` | `select` | `asc` | Initial sort order (ascending/descending). |
| `compact_default` | `bool` | `false` | Start the panel in compact (gapless) task list mode. |
| `show_completed_default` | `bool` | `false` | Start the panel with completed tasks shown (Today/Upcoming). |
| `add_priority_default` | `int` | `0` | Default priority preselected for new tasks (0=None … 5=DO NOW). |
| `add_due_default` | `select` | `0` | Default due offset preselected for new tasks (today, tomorrow, +3 or +7 days). |
| `show_label` | `bool` (widget) | `true` | Show the count next to the glyph. |
| `ok_color` | `select` (widget) | `tertiary` | Bar colour while nothing is due. |
| `warn_color` | `select` (widget) | `error` | Bar colour while something is overdue. |

## IPC

```sh
noctalia msg panel-toggle ahutch000/vikunja-manager:manager
noctalia msg plugin ahutch000/vikunja-manager:service all refresh
noctalia msg plugin ahutch000/vikunja-manager:service all projects
noctalia msg plugin ahutch000/vikunja-manager:service all open_project 1
noctalia msg plugin ahutch000/vikunja-manager:service all close_project
```

`open_project <id>` loads a project (`projects` first, to have the list), `close_project` returns to it.
`add <title>` captures a task (due today, default project), `complete <id>` ticks one off and
`postpone <id> <days>` pushes a due date back and `move <id> <bucket>` files a task into a kanban
bucket of the open project — handy from a keybinding or a script.
- Moving a task to the bucket it is already in is a silent no-op (no notification, no request).

New IPC commands:
- `update_title <id> <title>` — update task title
- `update_description <id> <description>` — update task description
- `update_due_date <id> <YYYY-MM-DD>` — set task due date (empty to clear)
- `update_priority <id> <0-5>` — set task priority (0=None, 1=Low, 2=Medium, 3=High, 4=Urgent, 5=DO NOW)

## Notes

- **Network calls.** Each poll is one filtered `GET /api/v1/tasks` (lookahead window, 50 per page,
  paginated) plus one `GET /api/v1/projects`. Counting per project adds one paginated sweep over the
  open tasks (`done = false`, cached for five minutes and re-run only when you refresh by hand).
  Opening a project adds `GET /api/v1/projects/{id}/views` to retrieve its views. The plugin then
  retrieves buckets with `GET /api/v1/projects/{id}/views/{view}/buckets` and tasks separately
  with `GET /api/v1/projects/{id}/views/{view}/tasks`. A list/table/gantt project uses the
  task list without kanban bucket grouping. Browsing a project never changes it.
- **Mutations.** Only what you ask for: `PUT /projects/{id}/tasks` (add, with `bucket_id` when a
  bucket is chosen), `POST /tasks/{id}` (complete, postpone), `PUT /tasks/{id}/comments` (a
  `+Nd (Noctalia)` note when postponing) and
  `POST /projects/{id}/views/{view}/buckets/{bucket}/tasks` (moving between kanban buckets). The
  plugin never deletes anything and never touches a task it did not list.
- **Due dates.** Add and postpone write the due hour (09:00) of the target day in the configured time
  zone and convert it to UTC in plain Luau (`os.date`/`os.time`, with the runtime's table-fields-are-UTC
  misbehaviour probed once at startup), so a task stays a “today” task in your own day. No helper
  process is involved.
- **Filter.** The lookahead query is `done = false && due_date < now/d+(soon_days+1)d` with
  `filter_timezone` set, which is why dateless open tasks never inflate the counter.
- **Token.** Stored like any other plugin setting in Noctalia's configuration; a token scoped to the
  four permissions above is enough.
