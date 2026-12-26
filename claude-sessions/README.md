# Claude Sessions

**Every [Claude Code](https://claude.com/claude-code) session at a glance, right in your Noctalia bar.**
See which sessions are working, which are waiting for you and what each one is doing, keep an eye on your plan limits,
and jump to any session's terminal in one click, down to the exact kitty tab.

![Claude Sessions panel with two accounts](images/panel.png)

## Features

- 🔔 **Know when you're needed.** Sessions waiting for a permission or an answer jump to the top, turn the bar icon
  into a red bell and send a desktop notification.
- ⚙️ **See what each session is doing.** The tool it's running (`Bash: npm test`, `Edit: src/app.ts`, …), its todo
  progress, your last prompt, model, permission mode, context size and estimated cost.
- 📊 **Plan limits.** 5-hour, 7-day and per-model weekly usage (e.g. Fable) with reset countdowns.
- 🎯 **Jump to the terminal.** Click a session to focus its window; on kitty it lands on the exact tab or split.
- 📱 **Remote Control.** Sessions shared with `/remote-control` get a *remote* chip and open on claude.ai/code in
  one click. Your Remote Control sessions on other machines show up under *Elsewhere* and notify you when they need
  input. See [Remote Control](#remote-control).
- ⏪ **Resume and start sessions.** Reopen recently closed sessions, or start a new one in a recent project.
- ⌨️ **Keyboard and launcher.** Navigate the panel without a mouse, or search sessions from the launcher with `/cs`.
- 👥 **Multiple accounts.** Sessions started with different `CLAUDE_CONFIG_DIR`s (e.g. personal and work) are
  detected automatically and shown per account, each with its own plan limits.
- 🖥️ **Works on Hyprland, niri, sway and Umbriel.**

## Plugin

| Field | Value |
| --- | --- |
| ID | `lfdominguez/claude-sessions` |
| Entries | Bar widget: `bar`; panel: `panel`; service: `poller`; launcher provider: `search` |
| Launcher Prefix | `/cs` |

## Requirements

| Requirement | Why |
| --- | --- |
| Claude Code 2.1+ | It writes the per-session state files this plugin reads. |
| `jq` | Reads session state and transcripts. |
| `curl` | Fetches plan limits when `claude-dashboard` isn't installed (see [Privacy](#notes)). |
| `xdg-open` | The "open folder" and "open transcript" actions. |
| `hyprctl`, `niri`, `swaymsg` or `umbriel` | Focusing a session's window on Hyprland (classic or Lua config), niri, sway or Umbriel. On other compositors everything else still works. |
| `kitty` *(optional)* | Exact tab/split focusing, and opening new or resumed sessions as kitty tabs. |
| `tmux` *(optional)* | Focusing sessions that run inside tmux, down to the exact pane. |
| `zellij` *(optional)* | Focusing sessions that run inside Zellij, with the **Terminal multiplexer** setting on Zellij. |

### kitty integration (optional)

kitty sessions get the best experience: clicking one switches to its exact tab or split, and new or resumed sessions
open as tabs in your most recently used kitty. Enable remote control in `kitty.conf`, then restart kitty:

```conf
allow_remote_control socket-only
listen_on unix:@kitty-{kitty_pid}
```

Sessions running in any other terminal (or in kitty without remote control) still work: clicking one focuses its
terminal window, and new sessions open in Noctalia's configured terminal.

### tmux

Sessions running inside tmux, in any terminal, need no setup: clicking one selects its window and pane, switches a
tmux client to its tmux session, and focuses that client's terminal window. The plugin prefers a client that
already shows the session, and otherwise switches the most recently active client. If that client runs in kitty
with remote control enabled, the plugin also switches to its exact kitty tab or split.

### Zellij

Set **Terminal multiplexer** to Zellij. Clicking a session that runs inside Zellij focuses its tab and pane, then the
window showing its Zellij session. If no window shows that session, the most recently focused Zellij window switches to
it. Windows are matched by the title Zellij sets (`<session> | <pane title>`).

## Usage

### Bar widget

Add **Claude Sessions** to a bar from the widget picker.

![Bar widget with one account](images/bar-single.png)

It shows one dot per session, sorted by status:

| Dot | Meaning |
| --- | --- |
| Red (with a bell icon) | Needs you: waiting for a permission or an answer |
| Accent color | Working |
| Grey | Idle |

On a left or right bar, the dots sit two per row under the icon.

After the dots it shows your plan usage, colored by how close it is to the limit. By default that's the 5-hour window,
as in the image above. Choose which windows with **Bar limits**, and a linear bar or a ring with **Bar limits style**.
Here it shows the 5-hour and 7-day windows as rings, for two accounts:

![Bar widget with two accounts and ring gauges](images/bar-accounts-rings.png)

Prefer numbers? Set **Bar style** to *Counts* to show the number of sessions waiting, then busy/total:

![Bar widget in counts style](images/bar-counts.png)

Hover the widget for a summary of every session and your plan limits. Click it to open the panel.

### Panel

Open it from the bar widget, or bind this to a key:

```sh
noctalia msg panel-toggle lfdominguez/claude-sessions:panel
```

From top to bottom:

1. **Plan limits.** One meter per usage window, with a reset countdown.
2. **Sessions.** Grouped into *Needs you*, *Working* and *Idle*. Each card shows the task title, project folder and
   git branch, what Claude is doing right now (or what it's waiting for), todo progress, your last prompt, and chips
   for terminal, model, permission mode, context size, cost, running subagents and last turn time.
3. **Recent.** Closed sessions you can resume (click the header to expand).

**Click a card** to jump to its terminal. **Hover it** (or select it with the keyboard) to reveal its actions:

![A selected card showing its actions](images/panel-actions.png)

| Action | What it does |
| --- | --- |
| Open on claude.ai *(Remote Control only)* | Opens the session on claude.ai/code |
| ▶ Resume *(recent only)* | Reopens the session with `claude --resume` in a new terminal tab |
| Shell | Opens a shell in the project folder |
| Folder | Opens the project folder in your file manager |
| Copy | Copies a `cd … && claude --resume …` command |
| Transcript | Opens the session's transcript file |
| Stop *(live only)* | Stops the session; click twice to confirm |

The **+** button in the header starts a new Claude session in one of your recent projects. With several accounts you
also choose which account it runs under:

![New session picker](images/panel-new-session.png)

#### Keyboard

| Key | Action |
| --- | --- |
| `↑` / `↓` | Select a session |
| `Enter` | Jump to the selected session |
| `1`–`9` | Jump straight to that session |
| `n` | New session |
| `r` | Show or hide Recent |
| `Esc` | Close |

### Multiple accounts

Claude Code keeps each account in its own config dir: `~/.claude` by default, or whatever `CLAUDE_CONFIG_DIR`
points at. For example:

```sh
CLAUDE_CONFIG_DIR=~/.claude-work claude
```

The plugin picks up the config dir of every running session automatically and remembers it, so that account's
recent sessions stay available after you close it. To show an account before you start any session in it, add its
dir to **Extra Claude config dirs**. If you keep all your accounts in one folder (e.g. `~/Claudes/work`,
`~/Claudes/client`), add that folder to **Additional paths for Claude workspaces** instead: every config dir inside it
shows up, including ones you add later.

Sessions that get their account by bind-mounting another dir over `~/.claude` in their own mount namespace (for
example `bwrap --bind ~/.claude-work ~/.claude claude`) are detected too: the plugin reads the mount from
`/proc/<pid>/mountinfo`.

Config dirs may share one `projects` dir (for example through a symlink, so that `claude --resume` sees every
session from every account). Recent sessions are still attributed to the account that started them, using the
`session-env/<session id>` dir Claude Code creates in the config dir a session starts in.

With more than one account:

- **Panel.** Each account gets its own section with its name, email, session counts and plan limits. Click an
  account's header to fold it.
- **Bar widget.** Each account gets its own group, starting with a name tag (`personal`, `work`) followed by that
  account's dots and plan limits.
- **Tooltip and notifications.** Session titles are prefixed with the account name.
- **Recent sessions.** Each card is tagged with its account and resumes under it.
- **New sessions.** The **+** picker lets you choose which account to start the session in.

![Accounts folded, with Recent sessions open](images/panel-recent.png)

An account's name comes from its dir: `~/.claude` is *default*, and `~/.claude-work` is *work*. To rename one, use
**Account names**.

### Remote Control

Remote Control lets you drive a Claude Code session from
claude.ai/code or the Claude app. The plugin handles it in two ways.

**Sessions on this machine.** A session you shared with `/remote-control` (or started with
`claude --remote-control`) gets a *remote* chip and an **Open on claude.ai** action. Clicking the card still jumps
to its terminal. If it has no terminal window to focus, as with a headless `claude remote-control`, it opens on
claude.ai instead.

**Sessions on other machines.** Every account's live Remote Control sessions that aren't running here are listed
under **Elsewhere** at the end of that account's section:

- Each card shows the session's title, what it's waiting on (or its latest status line), and its model, permission
  mode and context use.
- Clicking a card opens the session on claude.ai/code. Its actions are **Open on claude.ai** and **Copy link**.
- Sessions waiting for you are sorted first, get a red border, turn the bar's bell red and send a
  *Claude needs you (elsewhere)* notification (if **Notify when a session needs you** is on).
- They're in the bar tooltip and the `/cs` launcher too, but don't get dots on the bar.

The list is checked once a minute per account, and again whenever you open the panel, so it can lag a little behind
claude.ai. Claude doesn't report which machine a session runs on, so cards just say *elsewhere*.

> [!NOTE]
> The list comes from the internal endpoint Claude Code uses for its own session list, not a public API, so a Claude
> Code update can change or break it. If it fails, the *Elsewhere* group just disappears and the reason goes to the
> log. Turn it off with **Show Remote Control sessions on other machines**.

### Launcher

Type `/cs` followed by part of a session title or project path, for example `/cs api`. Live sessions are listed
first: activating one jumps to it. Activating a recent session resumes it in a new terminal.

![Launcher search](images/launcher.png)

## Settings

Open them from **Settings → Plugins → Claude Sessions**.

| Setting | Type | Default | Description |
| --- | --- | --- | --- |
| `notify_waiting` | `bool` | `true` | Desktop notification when a session starts waiting for input or a permission. |
| `notify_finished` | `bool` | `true` | Desktop notification when a session goes from working to idle. |
| `finished_min_minutes` | `int` | `2` | Only send the "finished" notification for turns at least this many minutes long. |
| `show_elsewhere` | `bool` | `true` | List your live Remote Control sessions running on other machines (checked every minute). See [Remote Control](#remote-control). |
| `hide_idle_hours` | `int` | `0` | Hide live sessions that have been idle longer than this many hours. `0` shows all. |
| `multiplexer` | `select` | `tmux` | `zellij` enables focusing sessions inside [Zellij](#zellij). tmux sessions are focused with either value. |
| `recent_count` | `int` | `8` | Closed sessions listed under Recent and in the launcher. `0` disables Recent. |
| `bar_style` | `select` | `dots` | `dots`: one dot per session. `counts`: waiting count and busy/total. |
| `bar_limits` | `select` | `5h` | Plan usage shown on the bar after each account's dots: `5h`, `7d`, `5h_7d`, `all` (every window, including per-model ones like Fable 7d) or `none`. |
| `bar_limits_style` | `select` | `bar` | How each limit is drawn on the bar: a linear `bar` or a circular `ring`. |
| `config_dirs` | `string_list` | empty | Claude config dirs (`CLAUDE_CONFIG_DIR`) to always show, one per account. Dirs of running sessions are detected automatically. |
| `workspace_dirs` | `string_list` | empty | Folders that hold one config dir per account (e.g. `~/Claudes`). Every subfolder with a `projects` or `sessions` dir is shown as an account. |
| `account_labels` | `string_map` | empty | Display name per config dir, e.g. `~/.claude-work` → `Work`. *(Advanced)* |
| `work_root` | `folder` | empty | Project paths under this folder are shown relative to it (e.g. `~/Work`). Empty shows full paths. |
| `context_window` | `int` | `1000000` | Context window size in tokens, used to draw the context gauge. |

## IPC

```sh
# Toggle the panel from the bar widget on the focused output (handy for a compositor keybind)
noctalia msg plugin lfdominguez/claude-sessions:bar focused click

# Re-scan sessions and plan limits now
noctalia msg plugin lfdominguez/claude-sessions:poller all refresh
```

## Notes

### Privacy and data access

Everything is read locally, except for two calls to `api.anthropic.com` described below: plan limits, and the
list of Remote Control sessions on other machines.

| What | Where it comes from |
| --- | --- |
| Accounts | `~/.claude`, the `config_dirs` setting, config dirs inside the `workspace_dirs` folders, and the `CLAUDE_CONFIG_DIR` of running `claude` processes (or, in a separate mount namespace, the dir mounted over `~/.claude`, from `/proc/<pid>/mountinfo`), found by `running.sh` once a minute. The account email is read from `.claude.json`. |
| Live sessions | `<config dir>/sessions/*.json`, written by Claude Code and read every 2 seconds. Leftover files from crashed sessions are ignored by checking `/proc/<pid>`. |
| Session details | The session transcript in `<config dir>/projects/` and its subagent transcripts, read by `details.sh` only when they change and only from where the previous read stopped. |
| Recent sessions | Transcripts in `<config dir>/projects/`, plus whether `<config dir>/session-env/<session id>` exists and when it was created, to tell which account a session belongs to when config dirs share a `projects` dir. Read by `recent.sh` once a minute; a session is read again only when its transcript's mtime or size changes. |
| Last prompt | `<config dir>/history.jsonl` |
| Cost | Estimated from token usage and `pricing-cache.json`. |
| Terminal | The session process's environment (`/proc/<pid>/environ`), checked once for `KITTY_PID`, `KITTY_WINDOW_ID` and `TERM_PROGRAM`, and for `TMUX` and `TMUX_PANE` when you click a session. With `multiplexer` set to `zellij`, `ZELLIJ_SESSION_NAME` and `ZELLIJ_PANE_ID` are read on click. For a session inside tmux, the tmux client's environment is also checked for `KITTY_PID` and `KITTY_WINDOW_ID` when you click it. Nothing else from either is kept. |
| Remote Control | `bridgeSessionId` in `<config dir>/sessions/*.json` for sessions on this machine. Other machines: see below. |
| Plan limits | See below. |

**Plan limits** are fetched separately for each account. If the
[`claude-dashboard`](https://github.com/uppinote20/claude-dashboard) Claude Code plugin is installed and the account's
cache file is less than 5 minutes old, it is used as-is. That file is `~/.cache/claude-dashboard/cache-<hash>.json`,
where the hash is the first 16 hex characters of the SHA-256 of the account's token, computed locally the same way
`claude-dashboard` does. Otherwise `limits.sh` calls `https://api.anthropic.com/api/oauth/usage`, at most once every
5 minutes per account, with that account's own OAuth token from `<config dir>/.credentials.json`. The token is:

- only read, never refreshed or written;
- passed to `curl` on stdin, so it doesn't appear in the process list;
- never logged or handed to the plugin's Luau code.

If the token has expired, the call is skipped until Claude Code refreshes it.

**Remote Control sessions on other machines** (if `show_elsewhere` is on) come from `remote.sh`, which calls
`https://api.anthropic.com/v1/code/sessions` once a minute per account. It uses the same OAuth token, handled the
same way as above, plus the account's organization ID from `.claude.json`. Only live Remote Control sessions are
kept, and only their title, status summary, model, permission mode, context use and branch.

**Processes it runs:**

- `jq`, `grep`, `tail`, `head`, `tac`, `stat`, `find` and `sha256sum` to extract data;
- `pgrep` (in `running.sh`) to find running `claude` processes;
- `kitty @`, `tmux`, `zellij`, `hyprctl`, `niri msg`, `swaymsg` or `umbriel` to focus windows, panes and tabs, and to open
  tabs;
- `xdg-open`;
- `kill -TERM <pid>` when you stop a session;
- `claude --resume` when you resume one.

**Files written:** `accounts.json` in the plugin's data dir, which lists the config dirs seen so far. Under
`~/.cache/noctalia-claude-sessions/` (or `$XDG_CACHE_HOME`): `details/<session id>.json`, each transcript's read
offset plus the summary built so far (title, mode, tool, todos, token totals), and `recent/<session id>`, one cached
recent-sessions entry. Files untouched for 30 days are deleted.

### Troubleshooting

- **Clicking a kitty session doesn't switch tabs.** Remote control isn't enabled for that kitty. Add the two lines
  above to `kitty.conf` and restart kitty; windows opened before the change keep the old behaviour.
- **Plan limits are missing.** Make sure Claude Code is logged in. If you rely on `claude-dashboard`, its cache only
  refreshes while a session is redrawing its status line.
- **No Elsewhere group, although a session is running on another machine.** It has to have Remote Control on and be
  connected, and be logged in to the same account. Errors from `remote.sh` are logged as
  `claude-sessions: remote sessions (<account>)`.
- **Logs.** Script errors are logged to `~/.cache/noctalia/noctalia.log` under `[luau]`.
