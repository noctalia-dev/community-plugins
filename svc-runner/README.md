# Service Runner

Start, stop and watch your background dev services from the bar: API servers,
workers, watchers, anything you'd otherwise leave running in a terminal tab.
Services are defined once in svc-runner's config and run as systemd user units,
so they keep running when you close the panel or restart the shell. The same
services can be controlled with the `svc` command and by AI agents through
`svc mcp`.

![Service Runner panel with the add-service form open](screenshots/panel.png)

## Plugin

| Field | Value |
| --- | --- |
| ID | `hb-hello/svc-runner` |
| Entries | Bar widget: `svc-runner`; panel: `panel`; service: `service` |

## Requirements

Install `svc` on `PATH`. It comes from the [svc-runner](https://github.com/hb-hello/svc-runner)
package and needs Python 3.11 or newer and systemd:

```sh
uv tool install svc-runner
# or
pipx install svc-runner
# or, with Nix
nix profile install github:hb-hello/svc-runner
```

Until `svc` is installed, the panel shows these commands with copy buttons.

## Usage

Add the `svc-runner` widget to a bar. Its icon is highlighted while services
are running, shows how many are running, and turns red when one has failed.
Hover it to see which services are running or failed. Left- or right-click it
to open the panel, or run:

```sh
noctalia msg panel-toggle hb-hello/svc-runner:panel
```

In the panel:

- **Start**, **Stop** or **Restart** a service. Stopping kills its whole
  process tree.
- **Logs** shows the service's recent output from the systemd journal, and
  reloads when the service starts or stops.
- **Remove** takes a service out of `services.toml` (click twice to confirm).
  A running service keeps running until you stop it.
- **Add service** adds a name, a command and a directory. For `pre` and
  `post` commands (for example starting a database container first), use the
  edit button, which opens `svc edit` in a terminal.
- **Stop all** stops every service svc-runner started.

Services defined with `svc add` in a terminal or by an agent show up in the
panel as well, and changes made anywhere update the widget within a moment.

## Settings

| Setting | Type | Default | Description |
| --- | --- | --- | --- |
| `notify_failures` | `bool` | `true` | Shows a notification when a service fails on its own: a crash, a non-zero exit, or a failed `pre` command. Failures of actions you start from the panel are always shown. |
| `show_count` | `bool` | `true` | Widget setting. Shows the number of running services next to the bar icon. |

## IPC

```sh
noctalia msg plugin hb-hello/svc-runner:service all refresh
```

Re-reads the service list. svc-runner's on-change hook (below) sends this
with a payload of `EVENT NAME SERVICE_RESULT EXIT_STATUS`, for example
`failed api exit-code 3`, which the plugin uses for failure notifications.

## Notes

- **File written outside the plugin folder:** on load, the service entry writes
  an executable hook script to `~/.config/svc-runner/on-change.d/noctalia`
  (next to svc-runner's config, so it follows `$SVC_RUNNER_CONFIG` and
  `$XDG_CONFIG_HOME`). svc-runner runs it whenever a service starts, stops or
  changes, and it runs `noctalia msg plugin hb-hello/svc-runner:service all refresh`.
  This is how the widget updates without polling. The plugin deletes the file
  when it is disabled or uninstalled.
- **Processes:** the plugin runs only `svc` (`svc ls --json`, `start`, `stop`,
  `restart`, `logs`, `add`, `rm`, and `svc edit` in a terminal) and `chmod`
  on the hook file. It reads state when it loads, when the panel opens, after
  each action and when the hook fires. While a service is starting or
  stopping it reads again after a short delay until it settles.
- **No network access.** No data is stored besides the hook file.
- Services started by an older svc-runner, before on-change hooks existed,
  don't notify the plugin until they are restarted once.
- systemd user services stop when you log out of your last session. To keep
  them running, enable lingering with `loginctl enable-linger`.
