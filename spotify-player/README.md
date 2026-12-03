# Spotify Player

Native Noctalia Shell player for Spotify with wallpaper-driven dynamic colors, playlists, Liked Songs, rich artist and album search, queue management, Track Radio, Smart Shuffle, synced karaoke lyrics, a bar widget, and a `/sp` launcher provider.

## Plugin

| Field | Value |
| --- | --- |
| ID | `jeffubitsa/spotify-player` |
| Entries | Bar widget: `bar`; panel: `player`; service: `service`; launcher provider: `search` |
| Launcher Prefix | `/sp` |

## Screenshots

![Spotify Player search view and bar widget](screenshots/search.webp)

![Spotify Player synced lyrics view](screenshots/lyrics.webp)

## Requirements

- Install `python3` on `PATH` (standard library only; no third-party Python packages are required).
- A Spotify Premium account is required for playback control via Spotify Web API or Spotify Soloist.
- **Audio playback backend (choose one):**
  - **Spotify Soloist (recommended, headless PipeWire audio):** install the official `soloist` binary manually on `PATH` or at `~/.local/bin/soloist` following the [Spotify Soloist documentation](https://developer.spotify.com/documentation/soloist), and obtain your personal Soloist API key from the [Soloist authentication guide](https://developer.spotify.com/documentation/soloist/howtos/authentication).
  - **Official Spotify desktop client:** install `spotify` and `busctl` (from `systemd`) for local MPRIS control.
  - **Spicetify local bridge (optional, no Web API required):** install `spicetify-cli` and run `bash spicetify/install-bridge.sh` from the plugin directory.
- Optional: `xdg-open` (used to open the browser during OAuth sign-in and documentation links).

## Usage

### Bar Widget

Add the `bar` widget to a Noctalia bar in Settings. Left-click opens the player panel; optional inline controls let you toggle play/pause and skip tracks directly from the bar.

### Player Panel

Open or toggle the floating player panel from a compositor keybinding or terminal:

```sh
noctalia msg panel-toggle jeffubitsa/spotify-player:player
```

Inside the panel:

- **Connection (`setup`):** sign in with Spotify Web API (OAuth 2.0 PKCE) after adding your Client ID and Redirect URI (`http://127.0.0.1:<daemon_port>/auth/callback`), or connect the optional Spicetify local bridge. When `soloist` is installed and configured, the plugin automatically starts and activates your Soloist Connect device on startup.
- **Liked Songs & Playlists:** browse your saved tracks and playlists, play tracks in playlist/collection context, toggle favorites with the heart button, start **Track Radio** (`radio` button or right-click menu), or queue tracks.
- **Search:** search for tracks, top matching artists (with artist discography pages), and albums/singles.
- **Queue:** inspect Now Playing and Up Next, add tracks, or remove upcoming tracks from the queue.
- **Lyrics:** view synced lyrics with word-progress highlight and click any line to seek.
- **Transport & Shuffle:** click Shuffle to cycle **Off** -> **Shuffle** -> **Smart Shuffle (AI)**; click Repeat to cycle **Off** -> **Playlist** -> **One Track**.
- **Keyboard shortcuts:** while the panel is open (and the search box is not focused), press `Space` to play/pause, `q` for previous track, and `e` for next track (all configurable in Settings).

### Launcher Provider

Type `/sp` in the Noctalia launcher to search and control Spotify:

- `/sp daft punk` — search Spotify and play the selected track immediately.
- `/sp + daft punk` — search Spotify and add the selected track to the queue.

## Settings

| Setting | Type | Default | Description |
| --- | --- | --- | --- |
| `backend_mode` | `select` | `auto` | Library backend: `auto` (prefers Spicetify bridge when connected, otherwise Spotify Web API), `spicetify`, or `webapi`. |
| `client_id` | `string` | `""` | Spotify Developer Dashboard Client ID for OAuth 2.0 PKCE (`webapi` / `auto` modes). |
| `daemon_port` | `int` | `19731` | Loopback port (`127.0.0.1`) for the local Python helper HTTP/WebSocket bridge and OAuth callback (`1024`–`65535`). Soloist uses `daemon_port + 1`. |
| `search_limit` | `int` | `10` | Maximum tracks returned per search (`5`–`25`; Spotify Web API Dev Mode caps at `10`). |
| `playback_engine` | `select` | `soloist` | Audio playback engine: `soloist` (headless PipeWire), `spotify_desktop` (official client), or `auto`. |
| `soloist_api_key` | `string` | `""` | Personal Spotify Soloist API key (passed to `soloist setup-api-key` when configured). |
| `soloist_name` | `string` | `Noctalia` | Spotify Connect device name advertised by the managed `soloist` process. |
| `auto_launch_spotify` | `bool` | `true` | Automatically launch the desktop `spotify` client when needed and wait up to 15 seconds for device registration. |
| `key_play_pause` | `string` | `space` | Panel hotkey for play/pause (ignored while typing in the search field). |
| `key_prev_track` | `string` | `q` | Panel hotkey for previous track (supports Latin and Cyrillic QWERTY layouts). |
| `key_next_track` | `string` | `e` | Panel hotkey for next track (supports Latin and Cyrillic QWERTY layouts). |
| `show_controls` | `bool` (widget) | `true` | Show inline play/pause and next buttons in the `bar` widget. |
| `max_title_length` | `int` (widget) | `32` | Maximum characters shown for the track title in the `bar` widget (`12`–`64`). |

## IPC

Send playback or toggle commands directly to the background `service` entry:

```sh
noctalia msg plugin jeffubitsa/spotify-player:service all toggle
noctalia msg plugin jeffubitsa/spotify-player:service all play-pause
noctalia msg plugin jeffubitsa/spotify-player:service all next
noctalia msg plugin jeffubitsa/spotify-player:service all previous
```

## Notes

- **Network access:**
  - `accounts.spotify.com` and `api.spotify.com` for OAuth 2.0 PKCE sign-in, library reads, search, playback control, and device transfer.
  - `i.scdn.co` (and Spotify artwork CDN URLs returned by the API) to cache album art locally.
  - `lrclib.net` for synced and plain lyrics when native Spicetify lyrics are unavailable.
  - Local loopback only (`127.0.0.1:<daemon_port>` and `127.0.0.1:<daemon_port + 1>`) for communication between the Luau entries, `spotify_daemon.py`, `soloist`, and the optional Spicetify bridge.
- **Filesystem writes:**
  - Plugin data directory (`noctalia.pluginDataDir()`): OAuth tokens (`webapi_tokens.json`, mode `0600`), Web API config (`webapi_config.json`), and Soloist state/metadata (`soloist/`, `soloist_meta.json`).
  - User cache directory (`$XDG_CACHE_HOME/noctalia-spotify-player` or `~/.cache/noctalia-spotify-player`): cached cover images (`covers/`, capped at 80 MiB), cached lyrics (`lyrics/`), and Soloist audio cache (`soloist/`).
- **Spawned processes:**
  - `python3 backend/spotify_daemon.py` started by `service.luau` and stopped on service teardown.
  - Optional user-installed `soloist` process when `playback_engine` is `soloist` or `auto` and a binary is present on `PATH` or at `~/.local/bin/soloist`. The plugin never downloads or installs binaries automatically.
  - Optional `busctl`, `xdg-open`, `gtk-launch` / `spotify`, and `pkill -x spotify` (only when closing a desktop Spotify instance that the plugin itself launched as a fallback).
