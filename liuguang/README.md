# Liuguang Control

Control the [Liuguang](https://github.com/suluoMISS/liuguang) live-wallpaper engine from
Noctalia: a status capsule in the bar and a five-page console panel. Browse the Steam
Workshop, subscribe or unsubscribe items, and download video wallpapers without leaving
the shell.

## Plugin

| Field | Value |
| --- | --- |
| ID | `lovesion/liuguang` |
| Entries | Bar widget: `liuguang`; panel: `panel`; service: `service` |

## Requirements

- `liuguangctl` on `PATH` (the CLI shipped by [Liuguang](https://github.com/suluoMISS/liuguang)); the daemon must be running.
- `ffmpeg` for library thumbnails.
- `python3` for workshop page parsing.
- `curl` for Steam Web API calls.
- `steamcmd` for workshop downloads. Optional: subscribing through the Steam client also works.
- A Steam account that owns Wallpaper Engine for workshop downloads, and a
  [Steam Web API key](https://steamcommunity.com/dev/apikey) for subscribe/unsubscribe.

## Usage

Add the **Liuguang Control** capsule from *Settings → Bar*. Left click opens the console,
right click pauses or resumes playback. Open the panel directly with:

```sh
noctalia msg panel-toggle lovesion/liuguang:panel
```

The panel has five pages:

- **1 Overview** — fps, presented frames, dropped/failed counts, media, decoder, output,
  uptime; pause/resume, next, refresh.
- **2 Library** — media files from Liuguang's `[library].root` as a paged thumbnail grid;
  click a tile to apply it.
- **3 Outputs** — outputs reported by `liuguangctl outputs`.
- **4 Settings** — transition effect, reload config, rescan.
- **5 Workshop** — Steam Workshop with type filter (Video, Scene, Web, All), sort
  (trending, newest, top rated), search and paging. Items show Download (steamcmd),
  Subscribe/Unsubscribe (Steam Web API), and Apply once the video is downloaded.

Keyboard: `Esc` closes, arrows move in the library, `Enter` applies, `P` pauses/resumes,
`N` skips to the next wallpaper, `R` refreshes or rescans.

## Settings

| Setting | Type | Default | Description |
| --- | --- | --- | --- |
| `poll_interval` | `int` | `2` | Seconds between `liuguangctl status` polls (1–60). |
| `glyph` | `glyph` | `movie` | Capsule icon used when no status is available. |
| `steamcmd_path` | `string` | `~/.local/share/steamcmd/steamcmd.sh` | steamcmd executable; `~` is expanded. |
| `steam_user` | `string` | empty | Steam account for steamcmd downloads; empty uses `anonymous`, which cannot download Wallpaper Engine items. |
| `steam_password` | `string` | empty | Optional steamcmd password; stored in plain text. Usually unnecessary once steamcmd has cached a login token. |
| `steam_guard` | `string` | empty | Optional one-time Steam Guard code for the first login. |
| `steam_api_key` | `string` | empty | Web API key used to subscribe/unsubscribe workshop items; stored in plain text and revocable. |
| `show_media` | `bool` (widget) | `true` | Show the current media file name on the capsule. |
| `show_fps` | `bool` (widget) | `true` | Show the current frame rate on the capsule. |

## IPC

```sh
# refresh status immediately
noctalia msg plugin lovesion/liuguang:service all refresh

# playback shortcuts
noctalia msg plugin lovesion/liuguang:service all pause
noctalia msg plugin lovesion/liuguang:service all resume
noctalia msg plugin lovesion/liuguang:service all next

# workshop: fetch a page / download / open the Steam page
noctalia msg plugin lovesion/liuguang:service all ws_fetch Video
noctalia msg plugin lovesion/liuguang:service all ws_download <workshop-id>
noctalia msg plugin lovesion/liuguang:service all ws_open <workshop-id>
noctalia msg plugin lovesion/liuguang:service all ws_subscribe <workshop-id>
noctalia msg plugin lovesion/liuguang:service all ws_unsubscribe <workshop-id>
```

## Notes

**Network.** The workshop page is fetched from `steamcommunity.com`; subscribe,
unsubscribe and preview images use `api.steampowered.com` and
`images.steamusercontent.com`. No other hosts are contacted.

**Processes.** The service spawns `liuguangctl` (status and playback commands),
`ffmpeg` (library thumbnails, at most once per missing tile), `python3` (workshop page
fetch/parse), `curl` (Steam Web API), `steamcmd` (downloads) and `steam` (opening an item
page). No remote code is downloaded or executed; the python helper is written from a
string embedded in the plugin.

**Files.** Thumbnails and workshop previews are cached under the plugin data directory
(`thumbs/`, `ws/`). Unsubscribing deletes `steamapps/workshop/content/431960/<id>` from
the Steam and steamcmd libraries. steamcmd writes its own downloads and login token.

**Limitations.** Liuguang only plays video and image media; workshop Scene and Web items
can be downloaded but not applied. The workshop is fixed at 30 items per page and its
page structure may change upstream.
