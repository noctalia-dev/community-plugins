# Proton Mail for Noctalia

[![Version](https://img.shields.io/github/v/release/ModernByte/noctalia-proton-mail?label=version)](https://github.com/ModernByte/noctalia-proton-mail/releases)
[![CI](https://github.com/ModernByte/noctalia-proton-mail/actions/workflows/ci.yml/badge.svg?branch=main)](https://github.com/ModernByte/noctalia-proton-mail/actions/workflows/ci.yml)
[![License](https://img.shields.io/github/license/ModernByte/noctalia-proton-mail)](https://github.com/ModernByte/noctalia-proton-mail/blob/main/LICENSE)

A Noctalia bar widget and inbox panel for the free
[`proton-mail-web`](https://github.com/ModernByte/proton-mail-web) wrapper. It
shows unread mail from the wrapper's inbox snapshot and runs mail actions
through the wrapper CLI without requiring an open Proton Mail window.

![Proton Mail for Noctalia](thumbnail.webp)

## Plugin

| Field | Value |
| --- | --- |
| ID | `modernbyte/proton-mail` |
| Version | `0.4.0` |
| Noctalia API | `plugin_api = 43` |
| Author | Modern Byte |
| License | `MIT` |
| Entries | Bar widget: `mail`; panel: `inbox`; service: `snapshot` |

## Features

- bar widget with unread badge and connection status indicator;
- inbox panel with recent messages, unread highlighting, compose, refresh,
  mark as read, mark all as read, and open message actions;
- works with the background `proton-mail-web` runtime — the GUI window does
  not need to be open;
- distinguishes online, stale, offline, `auth_required`, and
  `service_unavailable` states;
- localized in every locale supported by Noctalia core (30 languages, English default);
- no network access or Proton credentials in the Luau plugin itself.

## Screenshots

Screenshots use demo inbox data.

![Proton Mail for Noctalia social preview](social-preview.jpg)

![Proton Mail inbox panel](screenshots/panel.png)

![Proton Mail bar widget](screenshots/widget.png)

## Requirements

- Noctalia with plugin API level 43 or newer (`plugin_api = 43`).
- [`proton-mail-web`](https://github.com/ModernByte/proton-mail-web) installed
  and available on `PATH` (declared dependency `proton-mail-web`). A custom
  executable name or path can be configured with the `binary` setting.
- `setsid` (declared dependency `setsid`) to detach launched commands from the
  plugin service.
- `sh` (declared dependency `sh`) to redirect the spawned process stdio to
  `/dev/null`; if `setsid` or `sh` is unavailable, the plugin falls back to
  direct invocation.
- A signed-in Proton Mail session in the `proton-mail-web` WebKit profile. For
  automatic updates without an open window, run `proton-mail-web --background`
  or enable the `proton-mail-web.service` systemd user unit from the wrapper
  repository.

## Installation

Install the wrapper first:

```bash
curl -fsSL https://raw.githubusercontent.com/ModernByte/proton-mail-web/main/install.sh | bash
```

Then install the plugin from the Noctalia Plugin Store or with the one-line
installer:

```bash
curl -fsSL https://raw.githubusercontent.com/ModernByte/noctalia-proton-mail/main/install.sh | bash
```

The installer places the plugin in
`${XDG_DATA_HOME:-$HOME/.local/share}/noctalia-plugins/proton-mail` and reloads
Noctalia if it is running. To pin a release:

```bash
curl -fsSL https://raw.githubusercontent.com/ModernByte/noctalia-proton-mail/main/install.sh \
  | VERSION=v0.4.0 bash
```

Enable the plugin in `~/.config/noctalia/conf.d/90-plugins.toml` by adding
`"modernbyte/proton-mail"` to `plugins.enabled`, add the
`"modernbyte/proton-mail:mail"` widget to the bar, then run:

```bash
noctalia msg plugins update local-patched
noctalia msg config-reload
```

For development, you can symlink a checkout instead:

```bash
mkdir -p ~/.local/share/noctalia-plugins
ln -sfn /path/to/noctalia-proton-mail \
  ~/.local/share/noctalia-plugins/proton-mail
```

## Usage

### Bar widget

Add the `mail` widget (`modernbyte/proton-mail:mail`) to a Noctalia bar. It
shows the `mail` glyph, an unread count badge, and a status dot:

- left click opens the inbox panel;
- right click requests a new message (`compose`).

### Inbox panel

Open the panel from the widget or with:

```bash
noctalia msg panel-toggle modernbyte/proton-mail:inbox
```

The panel shows the recent messages from the snapshot. Unread messages are
highlighted. Controls:

- **Compose** opens a new message composer in Proton Mail;
- **Refresh** requests an inbox refresh;
- **Mark as read** marks a message as read (`--mark-read <id>`);
- **Mark all as read** marks all unread inbox messages as read
  (`--mark-read __grouped__`);
- **Open message** opens the message in Proton Mail
  (`--open-message <id> --conversation-id <cid>`);
- when offline or the service is unavailable, the last saved messages remain
  visible with an action to open Proton Mail.

## Settings

| Setting | Scope | Type | Default | Description |
| --- | --- | --- | --- | --- |
| `binary` | Plugin | `string` | `proton-mail-web` | Name or path of the `proton-mail-web` CLI executable. |
| `glyph` | Bar widget | `glyph` | `mail` | Icon rendered by the bar widget. |

## IPC

The service entry (`snapshot`) handles Noctalia plugin IPC events:

```bash
# Request an inbox refresh
noctalia msg plugin modernbyte/proton-mail:snapshot all refresh

# Open the composer
noctalia msg plugin modernbyte/proton-mail:snapshot all compose

# Send a structured command payload
noctalia msg plugin modernbyte/proton-mail:snapshot all cmd '{"op":"open-app"}'
```

The `cmd` payload is a JSON object with an `op` field. Supported operations are
`compose`, `mark-read` (with optional `id`), `mark-all-read`,
`open-message` (with `id` and optional `conversationId`), `refresh`, and
`open-app`. The payload `seq` field prevents duplicate execution of a command
left in state across service restarts.

## Background Service and Synchronization

The plugin itself does not talk to Proton. It reads the inbox snapshot written
by the `proton-mail-web` runtime:

```
$XDG_DATA_HOME/dev.modernbyte.protonmail/inbox.json
```

The default is `~/.local/share/dev.modernbyte.protonmail/inbox.json`. The
snapshot contains `schemaVersion`, `updatedAt`, `connected`, `unreadCount`,
`totalCount`, and up to 50 recent messages with sender, subject, unread flag,
and timestamp.

- The wrapper refreshes the snapshot every 20 seconds after sign-in, on
  focus/visibility changes, and after actions.
- The plugin checks the snapshot every 1.5 seconds using file `mtime`/`size`
  and publishes state to the widget and panel.
- A snapshot older than 180 seconds is shown as `stale`.
- If the runtime Unix socket is missing, the plugin reports
  `service_unavailable`; an expired Proton session reports `auth_required`.
- Commands are executed through the `proton-mail-web` CLI. When the runtime is
  running, the CLI communicates over its local Unix socket; otherwise action
  flags can start the application.

## Notes

### Filesystem access

- Reads `$XDG_DATA_HOME/dev.modernbyte.protonmail/inbox.json` (fallback
  `~/.local/share/dev.modernbyte.protonmail/inbox.json`).
- Checks for the runtime socket at
  `$XDG_RUNTIME_DIR/proton-mail/service.sock` (fallback
  `/tmp/proton-mail-$USER/proton-mail/service.sock`).
- Does not write files or read Proton credentials; all account data and
  tokens remain owned by `proton-mail-web` and its WebKit profile.

### Network behavior

The plugin makes no network requests and contains no HTTP client code. The
spawned `proton-mail-web` executable connects to Proton Mail web/API endpoints
through its WebKitGTK view, as described in the wrapper repository.

### Spawned processes

All commands are executed with argument arrays, not shell concatenation. The
plugin checks for `setsid` and `sh`; when both exist it runs:

```text
setsid -f sh -c 'exec "$@" </dev/null >/dev/null 2>&1' sh proton-mail-web <args>
```

Otherwise it falls back to `setsid -f proton-mail-web <args>` or directly to
`proton-mail-web <args>`. The `<args>` are one of `--compose`,
`--mark-read <id>` (or `--mark-read __grouped__` for all unread),
`--open-message <id> [--conversation-id <cid>]`,
`--refresh-inbox`, or `--open`. The wrapper writes the snapshot and manages
notifications; the plugin only requests these actions.

### Privacy and security

The plugin stores only snapshot metadata in Noctalia state; it never reads or
logs authentication headers, cookies, or tokens. Error notifications contain
only the command failure summary, not message content.

## Troubleshooting

- **Binary not found** — install `proton-mail-web` on `PATH` or set the
  `binary` setting to its absolute path.
- **`service_unavailable`** — start `proton-mail-web --background` or enable
  `proton-mail-web.service`; run `proton-mail-web status --json` to inspect the
  runtime.
- **`auth_required`** — open Proton Mail, sign in again, and wait for the next
  snapshot update.
- **`stale` data** — the runtime is not refreshing; check
  `systemctl --user status proton-mail-web` and
  `journalctl --user -u proton-mail-web`.
- **No unread badge** — verify the widget `mail` is added and the plugin is
  enabled in Noctalia; run `noctalia plugins lint` on the plugin directory for
  manifest diagnostics.

## License

MIT. See the repository [LICENSE](https://github.com/ModernByte/noctalia-proton-mail/blob/main/LICENSE).

## Developer

Maintained by **Modern Byte**.

- GitHub: [ModernByte](https://github.com/ModernByte)
- Contact: [@CodeWarlord](https://t.me/CodeWarlord)

---

**Modern Byte** — *The Art Of Code In Every Byte*

Developed by [@CodeWarlord](https://t.me/CodeWarlord)
