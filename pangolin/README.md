# Pangolin

The Noctalia bar shows your Pangolin tunnel status and online peer count. In the launcher, find a private resource by hostname or label and open it over HTTPS or SSH.

## Plugin

| Field | Value |
| --- | --- |
| ID | `bovf/pangolin` |
| Entries | Bar widget `bar`, panel `panel`, background service `service`, launcher provider `resources` |
| Launcher prefix | `/pg` |

## Requirements

Noctalia needs `pangolin` on its `PATH` to check status and manage standalone tunnels. Install `xdg-open` to open the dashboard and private HTTPS links in your default browser.

Only `up`, `down`, and `reset-dns` use a privilege helper. Choose one of these options in `elevation`:

- `pkexec` (default) prompts through your desktop's Polkit agent.
- `sudo` runs `sudo -n`, so it needs permission to run the command without prompting.
- `none` runs the CLI directly if it already has the permissions it needs.

The optional `pangolin-client` command enables the **Open Client** button when the Pangolin Linux desktop daemon manages the active tunnel.

## Usage

Add `bovf/pangolin:bar` to your bar in Noctalia Settings. Left-click the Pangolin icon to toggle the panel or right-click to refresh. You can also bind this command to a key:

```sh
noctalia msg panel-toggle bovf/pangolin:panel
```

### Panel

Sign in with `pangolin login` to load your private aliases. If you're disconnected and signed out, **Log In** starts the command in a terminal.

Use the switch to connect or disconnect a standalone CLI tunnel. If the panel says **Desktop Client**, disconnect in the desktop app instead. Click the tunnel IPv4 address to copy it.

- **Resources** lists private aliases. Search hostnames and labels with space-separated terms. For example, `git !web` finds entries that contain `git` but not `web`. Each row lets you copy the hostname, open it over HTTPS, or start an SSH session.
- **Sites** shows which peers are offline, local, direct, or relayed. Check endpoints and round-trip times here, along with the tunnel's IPv4 routes and DNS servers.
- **Config** lets you change DNS, routing preferences, and MTU for standalone CLI tunnels. Choose **Global** or **This org** before editing, then reconnect to apply changes. Server-enforced settings are read-only. You can also reset organization overrides or switch organizations and exit nodes in a terminal.

Use the panel footer to reset DNS, open the dashboard, or refresh status.

### Launcher

Start with `/pg` in Noctalia's launcher. Pangolin results don't appear in global search.

| Type | What happens |
| --- | --- |
| `/pg` | See tunnel status, quick actions, and up to 15 aliases. Select the status row to toggle the panel. |
| `/pg <query>` | Search aliases, peers, and actions. Select an alias to copy its hostname or a peer to copy its endpoint if available. |
| `/pg ssh <query>` | Select an alias to run `pangolin ssh` in your terminal. |
| `/pg open <query>` | Select an alias to open `https://<alias>` in your browser. |

For example, `/pg git` lets you copy a matching hostname. Use `/pg ssh git` to connect instead.

## Settings

### Global settings

| Setting | Type | Default | Description |
| --- | --- | --- | --- |
| `refresh_interval` | `int` | `10` | Seconds between checks for status, aliases, and configuration. Range: 3 to 120. |
| `elevation` | `select` | `pkexec` | How to run `up`, `down`, and `reset-dns`: `pkexec`, `sudo`, or `none`. |
| `notify_on_state_change` | `bool` | `true` | Send a desktop notification when the tunnel connects or disconnects. |
| `pangolin_bin` | `string` | `pangolin` | Command name or absolute path to the Pangolin CLI for unprivileged actions (and `elevation = none`). Elevated `pkexec`/`sudo` actions always use a root-owned system binary. |
| `dashboard_url` | `string` | `""` | Override the dashboard URL. Leave empty to use the URL from `pangolin auth status`. |
| `ssh_user` | `string` | `""` | Username for `pangolin ssh`. Leave empty to pass just the hostname. |

### Bar widget settings

| Setting | Type | Default | Description |
| --- | --- | --- | --- |
| `show_counts` | `bool` | `true` | Show online and total peer counts beside the icon when status is available. |
| `hide_when_healthy` | `bool` | `false` | Hide the widget while the tunnel is connected and reports no errors. |
| `flag_problem` | `bool` | `false` | Use the error color for the status dot if the CLI is missing, the tunnel is disconnected, or the service reports an error. |

## IPC

For scripts and keybindings, pick one event from the list in angle brackets. For example, end the service command with `all refresh`.

```text
noctalia msg panel-toggle bovf/pangolin:panel
noctalia msg plugin bovf/pangolin:service all <refresh|up|down|toggle|reset-dns>
```

`refresh` checks status immediately. `up` and `down` start and stop a standalone tunnel. `toggle` switches between them based on the last known state. `reset-dns` clears Pangolin DNS overrides.

## Notes

When `pangolin status --json` reports `agent: "Pangolin Linux"` on a connected tunnel, the plugin shows **Desktop Client**. It won't start a second tunnel or stop the desktop daemon's tunnel. In standalone CLI mode, the switch runs `pangolin up --silent` or `pangolin down`.

In a non-TTY session, `pangolin down` can report a terminal error after the tunnel has stopped. The service checks `pangolin status --json` before reporting a failure.

Background commands use direct argv execution with no shell interpolation. The plugin quotes each argument separately for interactive terminal commands. For privileged `pkexec` and `sudo` actions, the plugin resolves only a verified, root-owned, non-writable system `pangolin` binary (`/run/current-system/sw/bin/pangolin`, `/usr/bin/pangolin`, `/usr/sbin/pangolin`, `/usr/local/bin/pangolin`, or `/usr/local/sbin/pangolin`), walks every directory and symlink hop from `/` to the final canonical executable using numeric POSIX `stat` mode bits, passes that canonical path to the elevation helper, and runs `pkexec` with a fixed root-owned system `PATH` rather than the desktop session's `PATH`. Custom `pangolin_bin` values are used only for unprivileged queries, config edits, terminal helpers, and `elevation = none`.

The plugin itself writes no files and stores no credentials. It reads aliases with `pangolin list aliases -L` and settings with `pangolin config effective --json`. It never runs `pangolin config show`. When you save or reset settings, `pangolin config set` or `pangolin config reset` writes the changes as your user, without elevation.
