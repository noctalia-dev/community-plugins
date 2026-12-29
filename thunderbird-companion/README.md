# Thunderbird Companion

Show Thunderbird or Betterbird unread mail in the Noctalia bar and open a
compact recent-mail panel without configuring IMAP or SMTP twice. The mail
client remains responsible for accounts, credentials, synchronization,
composing, and message storage.

## Plugin

| Field | Value |
| --- | --- |
| ID | `mdj2812/thunderbird-companion` |
| Entries | Bar widget: `mail`; panel: `inbox`; service: `bridge` |

## Requirements

- `thunderbird or betterbird` (128 or newer) provides the mailbox and
  companion MailExtension APIs. Install either client.
- `python3` builds the bundled MailExtension, runs the bundled
  native-messaging host, and installs the bridge when you select **Set up bridge**.
- `xdg-open` opens the generated extension package directory on request.

The bridge currently targets a native Linux installation. Sandboxed
Flatpak and Snap builds may not be able to launch host native-messaging
applications.

## Setup

The default `auto` command looks for `thunderbird` first, then `betterbird`.
On Arch, `betterbird-bin` installs the `betterbird` executable. If both clients
are installed, set **Mail client command** to `betterbird` to prefer it.
Explicit commands, including wrappers and absolute paths, take precedence.
Install the extension in the chosen profile. Both clients share the bridge
and command queue, so run only one companion-enabled profile at a time.

1. Enable the plugin's `bridge` service entry and open the panel.
2. Select **Set up bridge**. No terminal interaction is required: the plugin
   validates the bundled bridge against `bridge-version.json`, installs the
   native host, builds the XPI from the readable bundled source, and shows the
   manual extension-installation actions in the panel. It does not open
   external windows automatically.
   Specifically, the setup:
   - installs the native host, release marker, and XPI under
     `$XDG_DATA_HOME/noctalia-thunderbird-companion/` (under
     `~/.local/share/` when `XDG_DATA_HOME` is unset);
   - registers it in `~/.mozilla/native-messaging-hosts/`; and
   - keeps the generated package as `thunderbird-companion.xpi` in that data
     directory.
3. Select **Open Add-ons** and **Open package folder** in the panel, then drag
   `thunderbird-companion.xpi` into the client's Add-ons Manager and approve
   its account/message/native-messaging permissions.

Both clients require you to approve the extension. The bridge connects
automatically after installation.

The bridge does not use an independent update channel. Its readable source and
compatibility metadata ship with the plugin. If you have companion 0.1.0,
you only need to update it to use **Move to Trash**.

When prompted, select **Update companion** and install the rebuilt XPI as
in step 3. You can leave Thunderbird or Betterbird running.
The installation buttons stay available until the updated extension connects.

The mail client must be running for live mailbox state and message actions.
The panel keeps the last snapshot when the client is closed.

## Usage

Add the **Thunderbird Companion** `mail` widget to the bar. It displays the
unread count; click it to open the recent unread-message panel. Right-click the
widget to compose a message.

The panel can also be opened with:

```sh
noctalia msg panel-toggle mdj2812/thunderbird-companion:inbox
```

Select a message to open it in the mail client. The row actions mark it as read
or archive it according to the client's account settings, or open a reply
compose window. The panel provides compose, mark-all-read, refresh, launch,
setup, and close actions as appropriate.

Enable **Replace Open with Move to Trash** to show Reply and Mark as read
above Archive and Move to Trash. Click the message text to open it in either
layout. Trash only moves unread messages to their own account’s unique Trash
folder.

## Settings

| Setting | Type | Default | Description |
| --- | --- | --- | --- |
| `show_trash` | `bool` | `false` | Replace Open with Move to Trash. |
| `notify_new` | `bool` | `false` | Show Noctalia notifications for newly reported unread messages. |
| `max_messages` | `int` | `20` | Recent unread rows shown in the panel (5–50). |
| `thunderbird_command` | `string` | `auto` | Client command for launch, Add-ons and fallback compose. |
| Widget `glyph` | `glyph` | `mail` | Bar icon. |

## IPC

```sh
noctalia msg plugin mdj2812/thunderbird-companion:bridge all refresh
noctalia msg plugin mdj2812/thunderbird-companion:bridge all compose
noctalia msg plugin mdj2812/thunderbird-companion:bridge all launch
noctalia msg plugin mdj2812/thunderbird-companion:bridge all setup
noctalia msg plugin mdj2812/thunderbird-companion:bridge all cmd '{"op":"mark_all_read"}'
noctalia msg plugin mdj2812/thunderbird-companion:bridge all cmd '{"op":"mark_read","id":123}'
noctalia msg plugin mdj2812/thunderbird-companion:bridge all cmd '{"op":"reply","id":123}'
```

`cmd` accepts `open_message`, `mark_read`, `archive`, and `reply` operations
with the current numeric MailExtension message `id`, plus `mark_all_read`
without an ID. Message IDs are session-scoped, so scripts should obtain them
from the latest bridge snapshot rather than storing them.

## Notes

- The MailExtension requests access to account/folder metadata, message
  headers, read-state updates, archiving, compose windows, and native messaging.
  It does not read or export message bodies.
- Snapshot files contain sender, subject, date, account, folder, and unread
  state. They are stored with user-only permissions under
  `$XDG_STATE_HOME/noctalia/thunderbird-companion/` (or
  `~/.local/state/noctalia/thunderbird-companion/`).
- Connected status comes from the native host's short-lived heartbeat, not from
  the cached snapshot. Removing the extension or closing the client therefore
  changes the plugin to offline while retaining cached messages.
- Setup copies the bundled native host, builds the bundled MailExtension, and
  writes the per-user native-host registration and XPI paths documented above.
  Panel buttons launch the selected client with `-chrome about:addons` or `xdg-open` only when
  selected.
- No mail-server credentials are exposed to Noctalia or the native host.
- The native host accepts messages only from the bundled extension ID and only
  exchanges snapshots and a small fixed command set.
