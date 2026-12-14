# Todoist Manager

Manage your Todoist tasks from the Noctalia panel and capture new ones from the
launcher — without leaving the shell. Read, complete, edit, move, delete, and
quick-add tasks.

## Screenshots

Inbox view with filter tiles, priority flags, due dates and per-task actions:

![Todoist panel showing the Inbox tab with priority flags, due dates and quick actions](screenshots/panel-inbox.webp)

Edit form for a task: title, description, priority, due date, project, section and
labels:

![Todoist panel edit form with title, description, priority, due date, project, section and labels](screenshots/panel-edit-task.webp)

Completed view:

![Todoist panel Completed tab listing tasks completed in the last 7 days](screenshots/panel-completed.webp)

Quick capture from the launcher with the `/td` prefix:

![Launcher showing the /td prefix and Todoist task results](screenshots/launcher-capture.webp)

## Plugin

| Field | Value |
| --- | --- |
| ID | `snowballons/todoist-manager` |
| Entries | Bar widget: `button`; panel: `manager`; launcher provider: `capture`; service: `core` |
| Launcher Prefix | `/td` |

## Requirements

- Noctalia v5.4.0 or newer (`plugin_api = 56`).
- A Todoist account and an API token (Settings → Integrations → Developer → API
  token). Provide the token in one of these places; the first match wins:
  1. `TODOIST_API_TOKEN` in the environment Noctalia runs in.
  2. The **Token file** setting, for example `~/.config/todoist/token`. The file
     may hold the bare token or a line such as `TODOIST_API_TOKEN = …`;
     `export`, quotes, and `#` comment lines are handled.
  3. The **Token** setting — plain text, stored in Noctalia's settings.
- `chmod` — used to restrict permissions on the plugin data directory and
  cached snapshot.
- `xdg-open` — used to open task links in the browser.

Restrict the token file yourself:

```sh
chmod 600 ~/.config/todoist/token
```

## Usage

Enable **Todoist Manager** in Settings → Plugins, then use any of the entries
below.

### Panel

Open the panel from the bar widget or with:

```sh
noctalia msg panel-toggle snowballons/todoist-manager:manager
```

The panel opens centered, dismisses on outside clicks, and preserves session state
and draft input text across closes.

- **Onboarding** — if opened before configuring a token, the panel presents a guided
  onboarding screen with quick links to Todoist Developer Settings and Noctalia Settings.
- **Header** — includes **Refresh** (full re-fetch), **Help (?)** (keyboard shortcuts and
  natural language syntax cheat sheet), **Settings**, and **Close**.
- **Filter tiles & Navigation** — filter tiles (**Overdue**, **Due today**, **Priority 1**)
  display live task counts. The segmented navigation bar switches between **Today**, **Inbox**,
  **Projects**, and **Completed** with dedicated icons.
- **Task rows** — each row shows a priority flag, a circle checkbox (click to expand
  Complete / Reopen action pair), title, `project · due`, inline description expander
  (with full word wrapping for multiline notes), and quick actions:
  **add sub-task**, **Open in Todoist**, **copy link**, **edit** (pencil), **delete** (trash).
- **Sub-tasks** — Todoist returns children in the same list as their parent, so the
  panel rebuilds the tree: children are indented under their parent, ordered by their
  own sort order, and a child whose parent is not in the current view (an overdue child,
  say) is labelled **Sub-task** so it cannot be mistaken for a top-level task. The
  add-sub-task button on a row opens an inline input that creates the child in the
  parent's project. Completing a parent also completes its children server-side; the
  button says so (`Complete (+N)`) and the children leave the view with it.
- **Completing** a task removes it from the current view and shows a 5-second
  **Undo** toast. Click Undo to reopen it immediately.
- **Select mode** — the circle-check button in the header switches the list into a
  checkbox list. Pick any number of tasks and press **Complete** once: the panel sends
  a single Sync request (up to 100 tasks) instead of one request per task, then offers
  a batch **Undo**. A selected child of a selected parent is left out, because closing
  the parent already closes it. Partial failures keep the failed rows selected and say
  how many succeeded.
- **Reminders** — when enabled, the service notifies you `reminder_lead_minutes`
  before a task's timed due date. The toast offers **Complete**, **Snooze 10 min**,
  and **Open panel**. A once-a-day digest reports overdue tasks at `digest_time`
  and an optional preview does the same for tomorrow. The bar widget shows the
  overdue count next to its glyph. Notifications are toast-only, so an overdue
  task is announced at most once a day; a restarted service or a wake from sleep
  does not repeat an announcement for the same due date.
- **Edit form** — the pencil opens a form with title, description, priority, due
  date, project, section, and labels. **Save** sends only the changed fields.
  Use **Move** when the project or section changes (the API requires a separate
  endpoint for that). Cancel discards all edits.
- **Completed view** — the Completed nav tab lists tasks completed in the last
  7 days. Click the circle-check on any row to reopen it.
- **Pinned Quick Add Dock** — pinned permanently to the footer so it never scrolls
  away behind long task lists. Supports expanding multiline text, `Ctrl+Enter` submission,
  and a toggled multiline description field (icon or setting). Todoist parses the text,
  so `buy milk tomorrow p1 #Errands` works as-is.
- **Offline** — with `offline_mode` set to *Read cached data*, a failed request
  shows an **Offline — showing data from HH:MM** banner with a Retry button, and
  the last loaded tasks stay on screen. With *Read and queue changes*, new tasks
  and completes are accepted anyway: they are written to an on-disk outbox, shown
  as **Pending sync** rows, and sent automatically when a probe succeeds (5 s,
  15 s, 60 s, then every 5 min). Nothing is retried blindly: a queued create is
  replayed through Todoist's Sync endpoint with a client uuid, so a lost response
  cannot duplicate it, and a queued complete of a task that is already gone counts
  as done. Edits and deletes are not queued. A rejected write is dropped with a
  banner rather than retried forever, and the queue is capped at 100 items.
- **Structured composer** — the four chips under the dock (`#` project, `/`
  section, `@` label, `p` priority) open filterable pickers. Picking anything
  switches the dock from Quick Add to a structured create, which also shows a due
  field and sends project/section/label ids instead of relying on Todoist's text
  parser. Labels are multi-select. Typing `#`, `@` or `/` at the end of the text
  suggests matches and turns the chosen one into a chip; the token is removed from
  the text. A project, section, or label that does not exist yet can be created
  from its picker; an existing name is reused rather than duplicated. With no
  selection the text still goes through Quick Add unchanged.
- **Default chips** — `apply_defaults` pre-selects `default_project`,
  `default_labels`, and `default_priority` in the composer. They stay hints only
  when the setting is off.

### Launcher

Type `/td` in the Noctalia launcher, then:

- Pick an existing task from the list to jump to it in the panel.
- Type a new task name and pick **Add "…"** to quick-add it.

For example, `/td call the bank friday p2` offers **Add "call the bank friday
p2"**. Todoist's own parser handles `#project`, `@label`, `p1`–`p4`, and dates
in the text — no rewriting is done.

### Bar widget

Add the **Todoist Manager** widget (`snowballons/todoist-manager:button`) from
Settings → Bar. Its checklist glyph toggles the panel.

## Settings

| Setting | Type | Default | Description |
| --- | --- | --- | --- |
| `token` | `string` | *(empty)* | Plain-text API token — stored in Noctalia's settings. Prefer `token_file` or the environment variable. |
| `token_file` | `file` | *(empty)* | Path to a file holding the token. Accepts the bare token or a line like `TODOIST_API_TOKEN = xxx`. |
| `default_project` | `string` | *(empty)* | Shown as a hint under the panel's Quick Add field. Not appended to the text. |
| `default_labels` | `string_list` | *(empty)* | Shown as a hint under the panel's Quick Add field. Not appended to the text. |
| `default_priority` | `select` | `none` | Shown as a hint under the panel's Quick Add field. Not appended to the text. |
| `apply_defaults` | `bool` | `false` | Pre-select the three defaults above in the structured composer instead of only showing them as hints. |
| `offline_mode` | `select` | `read` | `off`: ignore connectivity; `read`: banner plus last loaded data; `queue`: also accept and queue creates and completes. |
| `cache_tasks` | `bool` | `false` | Cache the last loaded tasks to disk so the panel paints before the first request completes. |
| `reminders_enabled` | `bool` | `false` | Notify before timed due dates and run the overdue digest. |
| `reminder_lead_minutes` | `int` | `15` | Minutes before a timed due date to notify; `0` means at the due time. |
| `daily_digest` | `bool` | `true` | One notification a day with the number of overdue tasks. |
| `digest_time` | `string` | `09:00` | Local `HH:MM` time for the daily digest and tomorrow preview. |
| `tomorrow_preview` | `bool` | `false` | One notification a day with the number of tasks due tomorrow. |
| `confirm_delete` | `bool` | `true` | Ask for confirmation in the panel before deleting a task. |
| `quick_add_description` | `bool` | `false` | Show a secondary description input field by default in Quick Add. |
| `max_retries` | `int` | `1` | How many times a failed read or idempotent write is retried (0–3). Create is never retried. |

## IPC

```sh
noctalia msg plugin snowballons/todoist-manager:core all ping
noctalia msg plugin snowballons/todoist-manager:core all refresh
```

`ping` checks the API token and publishes a status. `refresh` forces a full
re-fetch of all views, equivalent to clicking the refresh button in the panel.

## Notes

**Token handling** — the token comes from the first source listed under
Requirements. It is used only in the `Authorization` header to
`api.todoist.com`, and is never logged, written to the cache file, or published
to other plugin entries.

**Cache** — with `cache_tasks` enabled, task data (titles, descriptions, due
dates, projects) is written in plain text to Noctalia's plugin data directory
(directory mode `700`, file mode `600`). Nothing is sent anywhere except the
Todoist API.

**Reminder ledger** — `reminders.json` in the same directory records which
task/due-date pairs were already announced (mode `600`). It stores task ids and
timestamps, not titles, and is pruned after 30 days. Turning reminders off stops
both the polling and the toasts.

**Offline outbox** — `outbox.json` in the same directory (mode `600`) holds the
creates and completes made while offline, including their text, until they are
sent. It is removed item by item as they land, or when the plugin refuses an
item Todoist rejects. Turning `offline_mode` back to *Read cached data* does not
discard it; it is replayed the next time the connection returns.

**Why a reminder might not fire on time** — a floating due time is scheduled in
the system's local zone. A due date with a `Z` or a numeric offset is converted
exactly; a due date carrying an IANA timezone that does not match the local
zone is left to the next daily digest rather than fired at the wrong hour.

**Retry policy** — reads and idempotent mutations (update, move, complete,
reopen, delete) are retried up to `max_retries` times on network errors, server
errors, or 429 rate-limit responses (429 uses a 10-second backoff). Create
(Quick Add) is never retried — a retried POST would duplicate the task. When a
write's response is lost, one `GET /tasks/{id}` settles the outcome instead of
replaying the write. Batch completion goes through the Sync endpoint, where each
command carries a client uuid; a retried batch reuses those uuids, so a lost
response cannot close a recurring task twice. If Sync refuses the request itself,
the batch degrades to sequential REST closes rather than failing.

**Processes** — `chmod` runs when the service starts and after a cache write.
`xdg-open` runs when you choose **Open in Todoist**; if it is missing, the link
is copied instead.

**Search** — the magnifier in the panel header searches as you type. Matches
come first from the tasks already loaded, so the list responds immediately and
works offline; after a short pause the same words are sent to Todoist's
`search:` filter and the results are merged in (marked "all tasks" instead of
"loaded tasks"). Filter-syntax characters in your query are escaped, so a
typed `&` or `#` is searched literally.

**Known limits** — Quick Add returns no task id, so the plugin refreshes its
views after adding instead of inserting the task locally. There is no
background sync; data is as fresh as the last open or manual refresh. The bar
widget shows only the overdue count, not the full list. Remote search is one
request per pause in typing, not a live index. Reminder toasts have no history
centre, so they are missed if you are away when they appear. Labels are editable but not shown on task
rows. Sections are assignable but project views are not grouped by them. The
UI is English only.
