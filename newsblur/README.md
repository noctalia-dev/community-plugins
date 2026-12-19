# NewsBlur

Read your NewsBlur river from Noctalia: a bar badge, a keyboard-first triage
panel, and a reading view, without opening a browser.

## Plugin

| Field | Value |
| --- | --- |
| ID | `snowballons/newsblur` |
| Entries | Bar widget: `button`; panels: `quick`, `reader`, `auth`; service: `core`; launcher: `feeds`; shortcut: `tile` |
| Launcher Prefix | `/nb` |

## Requirements

- `curl` on `PATH` for password sign-in. The paste-cookie tab works without it.
- `xdg-open` to open a story in your browser.
- A NewsBlur account. Free accounts can read every individual feed; the
  combined river is limited to three stories, and the plugin says so instead of
  pretending the list ended.
- A server reachable over HTTPS. Self-hosted servers are supported; plain HTTP
  is refused.

## Usage

Add the **NewsBlur** widget (`snowballons/newsblur:button`) to a bar. It shows
the unread count (capped at `999+`), hides it when the count is zero, and shows
`!` when the session has expired.

Click the widget to open the quick panel, right-click it for the reader panel.
The control-center tile does the same (click quick, right-click reader). From a
terminal:

```sh
noctalia msg panel-toggle snowballons/newsblur:quick
noctalia msg panel-toggle snowballons/newsblur:reader
noctalia msg panel-toggle snowballons/newsblur:auth
```

Or open the launcher and type `/nb` to search your feeds: typing narrows the
matches, Enter opens the quick panel on that feed. An empty `/nb` lists the
Unread, Focus and Saved tabs first, then your busiest feeds.

The first time, the panel offers **Sign in**; the `auth` command above opens that
panel directly at any time. The sign-in panel has two tabs:
username and password, or a pasted `newsblur_sessionid` cookie. On success it
closes and the quick panel opens.

![quick panel](screenshots/quick-panel.png) 

![save panel](screenshots/save-panel.png)

Quick panel keys:

| Key | Action |
| --- | --- |
| `j` / `k` | Next / previous story (auto-repeat is fine) |
| `J` / `K` | Next / previous feed |
| `g` / `G` | First / last story |
| `Enter` / `space` | Open the reading view |
| `h` | Back to the list |
| `m` | Toggle read |
| `u` | Mark unread |
| `s` | Toggle saved |
| `o` | Open the reading view; in the reading view, open the original in the browser |
| `t` | Fetch NewsBlur's extracted full text |
| `y` | Copy the story link |
| `f` | Feed picker |
| `r` | Open the reader panel at the selected story |
| `1` / `2` / `3` | Unread / Focus / Saved |
| `ctrl+r` | Sync now |

Opening a story marks it read after about a second in the reading view.
Moving the selection with `j`/`k` never marks anything.

### Reader panel

`r` in the quick panel promotes the selected story to the reader: the list on
the left, the article on the right, 880 × 620. The widget's right-click opens
it too. It keeps its own page and article state, so switching between the two
panels never loses a list.

| Key | Action |
| --- | --- |
| `j` / `k` | Next / previous story; the preview follows after 200 ms |
| `J` / `K` | Next / previous feed |
| `Enter` | Mark the selected story read |
| `m` / `u` | Toggle read / mark unread |
| `s` | Toggle saved |
| `t` | Fetch NewsBlur's extracted full text |
| `o` | Open the original in the browser |
| `y` | Copy the story link |
| `f` | Feed picker |
| `1` / `2` / `3` | Unread / Focus / Saved |
| `ctrl+r` | Sync now |

The article marks read after the preview has been on screen for about a second.
The reader has no keyboard scrolling: `ui.scroll` exposes no programmatic
scroll offset in this plugin API, so the article is scrolled with the pointer.

### Mouse

Rows are clickable. One click selects a row (and previews it in the reader); a
second click on the same row within 400 ms opens it — the reading view in the
quick panel, the browser in the reader. Each row ends in a `⋯` glyph: right-click
it for **Mark read/unread**, **Save/Unsave** and **Browser**. The shell only
raises `onRightClick` on a `ui.button`, so the glyph is the right-click target
rather than the whole row.

## Settings

| Setting | Type | Default | Description |
| --- | --- | --- | --- |
| `server` | `string` | `https://www.newsblur.com` | Base URL of your NewsBlur server. HTTPS only. |
| `sync_minutes` | `int` | `5` | How often unread counts refresh. The minimum is 1 minute. |
| `mark_read_on_open` | `bool` | `true` | Mark a story read after the dwell in the reading view. Turn off to mark only with `m`. |
| `show_badge` | `bool` | `true` | Show the unread count next to the bar glyph. |
| `notifications` | `bool` | `false` | One toast when new Focus stories arrive: title and feed names only, with Open and Mark read actions. Never on the first sync after boot, sign-in or resume, and at most one toast per 30 minutes. |

## Notes

- **Network.** The plugin talks only to the configured NewsBlur server:
  `/api/login`, `/api/logout`, `/reader/feeds`, `/reader/refresh_feeds`,
  `/reader/river_stories`, `/reader/feed/:id`, `/reader/starred_stories`,
  `/reader/unread_story_hashes` and `/reader/mark_feed_as_read`,
  `/reader/mark_story_hashes_as_read`, `/reader/mark_story_hash_as_unread`,
  `/reader/mark_story_hash_as_starred`, `/reader/mark_story_hash_as_unstarred`,
  `/rss_feeds/original_text` and `/profile/is_premium`.
- **Credentials.** The password is written once to a 0600 temp file for `curl`
  and deleted immediately; it never appears in argv, settings or logs. The
  session cookie lives in `session.json` (0600) in the plugin data directory and
  is never published to the shell's state. Signing out deletes it, the caches
  and the unsent queue.
- **Files.** `session.json`, `feeds.json`, `pages.json`, `articles.json`,
  `queue.json` and `meta.json` are 0600 in the plugin data directory. Snapshots
  are bounded: feeds 1 MB, pages 2 MB, articles 4 MB, queue 1000 intents.
- **Offline.** Unread and saved marks are applied locally and queued. The queue
  survives a restart, flushes on reconnect, and the footer reports how many
  marks are waiting. NewsBlur de-duplicates read marks, so replaying a queue is
  safe.
- **Rate limits.** One request is in flight at a time. A 429 pauses the whole
  plugin with exponential backoff (60 s, 2 min, 5 min, up to 15 min), shown as a
  countdown in the footer.
- **Not in this release.** Training, feed management and images are still
  to come.
- **Attribution.** Data from NewsBlur. This plugin is not affiliated with
  NewsBlur.
