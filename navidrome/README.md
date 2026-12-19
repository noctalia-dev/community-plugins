# Navidrome

Browse the newest and recently played albums of a [Navidrome](https://www.navidrome.org)
server from a bar widget or the launcher, search albums and artists, and play
them with mpv. The bar shows the album art of whatever is playing.

## Plugin

| Field | Value |
| --- | --- |
| ID | `xsteadfastx/navidrome` |
| Entries | Bar widget: `bar`; panel: `albums`; launcher provider: `music`; service: `scrobble` |
| Launcher Prefix | `/music` |

## Requirements

A Navidrome (or any Subsonic-compatible) server reachable over HTTP. It works
against the public demo at <https://demo.navidrome.org> — user `demo`, password
`demo` — if you want to look before pointing it at your own.

Install these on `PATH`:

- `mpv` — plays the album. It is started once per album, not kept running.
- `mpv-mpris` — exposes mpv over MPRIS, which is where the transport controls in
  the panel header and the now-playing header itself come from.
- `playerctl` — stops the previous mpv before the next album starts.

## Usage

Enable **Navidrome** in Settings → Plugins and fill in **Server URL**, **User**
and one of the two password settings (see below).

### Bar widget

Add the `bar` widget to a bar in Settings → Bar. Clicking it opens the album
panel; middle click opens the widget settings as usual.

### Panel

```sh
noctalia msg panel-toggle xsteadfastx/navidrome:albums
```

The panel opens on **Newest** and carries three tabs: **Newest**, **Recent**
(what the server has played lately) and **Random**, which re-rolls on every
click and is the shuffle button. Typing in the search field switches to a
server search across albums and artists; emptying it goes back to the tabs.
The header shows what is playing and offers previous-free transport, a close
button and a refresh.

Clicking an album plays it from the first track. Clicking an artist searches
for the artist and plays the server's top songs for them.

![Album panel](screenshots/panel.webp)

### Launcher

Type `/music` for the newest albums, or `/music <text>` to search albums and
artists. Picking an album plays it; picking an artist plays that artist's top
songs.

## Settings

| Setting | Type | Default | Description |
| --- | --- | --- | --- |
| `server` | `string` | `""` | Base URL of the server, without `/rest`, for example `https://music.example.org`. |
| `user` | `string` | `""` | Navidrome user name. |
| `password_file` | `file` | `""` | File whose contents are the password, for example a sops-nix secret. Read directly, so nothing is spawned. |
| `password_command` | `string` | `""` | Shell command whose stdout is the password. Used when `password_file` is empty or unreadable. |

The password is never stored as a setting. Either point `password_file` at a
readable file (`chmod 600` it) or let `password_command` fetch it from your
secret manager — for example `pass show music/example.org`. The command runs
once per entry at the first request and gets ten seconds; if it asks for a
passphrase through a pinentry window, answer that window, or the plugin reports
the failure and retries on the next open.

## IPC

Besides opening the panel, its tab and refresh can be driven without a pointer:

```sh
noctalia msg plugin xsteadfastx/navidrome:albums all tab random
noctalia msg plugin xsteadfastx/navidrome:albums all refresh
```

`tab` takes `newest`, `recent` or `random`.

## Notes

- **Network**: every request is built from the server URL in the settings, against
  its Subsonic `/rest` API. Cover art is cached in the plugin data directory,
  three downloads at a time so a full grid does not starve the request that
  produced it.
- **Files written**: `<plugin data dir>/covers/*.jpg`, the album art cache.
- **Processes spawned**: `mpv`, `playerctl`, and `password_command` if you set
  one.
- **Playback reporting**: the `scrobble` service reports "now playing" when a
  track starts and the play itself once it is past half its length or four
  minutes, whichever comes first; that is Navidrome's own rule. Without it,
  Recent never moves for anything played here.
- **Authentication**: `/rest` rejects basic auth, and the salt-and-token form
  needs MD5, which the plugin sandbox does not have. Requests send the password
  as `p=enc:<hex>` instead.
- **Debugging**: requests and their results are logged, so
  `journalctl --user -u noctalia | grep script-runtime` shows what the plugin
  asked for and what came back.
