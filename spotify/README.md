# Spotify Search

Search Spotify tracks, albums, and playlists from the Noctalia launcher and start playback on an available Spotify Connect device.

## Plugin

| Field | Value |
| --- | --- |
| ID | `notfinaldev/spotify` |
| Entries | Launcher provider: `tracks` |
| Launcher Prefix | `/sp` |

## Requirements

Install these commands on `PATH`:

- `python3` (3.11 or newer) — runs the bundled Spotify Web API helper and reads TOML configuration.
- `spotify_player` — authenticates Spotify before the plugin can use its token cache. Run `spotify_player authenticate` once.
- `notify-send` — desktop notification utility listed by the plugin; the launcher reports failures through Noctalia notifications.
- `pgrep` — detects whether the Spotify desktop client is running.
- `gtk-launch` — starts `com.spotify.Client` when no playback device is available.

Search requires a Spotify account authorized for the configured application. Playback requires Spotify Premium and a Spotify Connect device. The existing authorization from `spotify_player` is used for device discovery (`user-read-playback-state`) and starting playback (`user-modify-playback-state`).

## Usage

1. Run `spotify_player authenticate` once to authenticate Spotify.
2. Open the Noctalia launcher and enter one of these queries:

   | Query | Results and playback |
   | --- | --- |
   | `/sp daft punk` | Tracks, at most one per album. Select a track to play it. |
   | `/sp album: discovery` | Albums with their artists when available. Select an album to play it. |
   | `/sp playlist: synthwave` | Catalog playlists with their owner's display name when available. Select a playlist to play it. |

3. The plugin uses the active device first, then a computer device, then another available device. If no device exists, it tries to start the Spotify desktop client. Device discovery shares a 30-second deadline across authentication, polling, and network waits.

Only `album:` and `playlist:` at the beginning of the query switch modes. Other filters, such as `artist:` or `track:`, are passed to Spotify unchanged. An empty query, including a mode prefix without a search term, shows a hint without contacting Spotify. Playlist search does not read your personal library; availability depends on the results Spotify returns to your account and application.

The provider searches immediately when the query changes, without an added typing delay. It displays a loading row while searching and reports authorization, search, and playback failures in the launcher or a desktop notification. Spotify can still rate-limit a personal application; the helper respects its cooldown rather than automatically retrying.

Search helpers have a 100-second process timeout to accommodate token refresh and uncached artwork downloads; playback helpers have a 75-second process timeout covering device discovery and the final playback request. A timeout is reported explicitly rather than as an empty search or a generic playback failure.

## Notes

### Authentication and privacy

- The plugin reads `client_id` from `~/.config/spotify-player/app.toml` and the token from `~/.cache/spotify-player/user_client_token.json` (the cache used by `spotify_player` 0.24.1). Set `client_id` directly; `client_id_command` is not executed by the helper. Neither file is stored in this repository.
- When the access token is near expiry, the helper posts the refresh token to Spotify's token endpoint and atomically updates that local token file with mode `0600`. No token is printed, included in launcher results, or sent anywhere except Spotify's HTTPS endpoints.
- Search terms, playback-device queries, and playback requests are sent to Spotify's Web API over HTTPS. Artwork URLs returned by Spotify are fetched over HTTPS. The helper does not fetch or process audio.

#### Personal application setup

1. Create an application in the [Spotify Developer Dashboard](https://developer.spotify.com/dashboard), enable Web API, and register `http://127.0.0.1:8989/login` as a redirect URI.
2. Set `client_id` to that application's Client ID in `~/.config/spotify-player/app.toml`. Set `login_redirect_uri` to the same redirect URI. No client secret is required.
3. Run `spotify_player authenticate` and approve the browser authorization. Changing the Client ID without reauthenticating does not change the application associated with an existing token.
4. Search from `/sp` after authorization completes.

Spotify's [Personal access tier](https://developer.spotify.com/personal/documentation/web-api/concepts/access-tiers) requires a Premium application owner and limits eligible users. Each query makes one [catalog search](https://developer.spotify.com/documentation/web-api/reference/search) for the selected type, requesting at most 10 results without pagination or detail requests.

### Rate limits

- A Spotify HTTP 429 response records the `Retry-After` delay in seconds. Later helpers report the remaining cooldown without refreshing authentication or calling Spotify again. There is no automatic retry; search or select a result again after the cooldown.
- The cooldown is stored in `${XDG_CACHE_HOME:-~/.cache}/noctalia-spotify/rate-limit.json`, with a `rate-limit.lock` file coordinating simultaneous helper processes. Atomic updates preserve the longest outstanding cooldown, including across shell restarts.
- Missing, malformed, or negative `Retry-After` values use a 30-second cooldown; zero values wait at least one second to avoid an immediate request loop. The plugin cannot lift Spotify's application-wide rate limit or control requests made by other clients.

### Cache and processes

- Uncached artwork is stored in `${XDG_CACHE_HOME:-~/.cache}/noctalia-spotify/covers/` using the artwork type, item ID, and a URL hash. Track and album results reuse the same album artwork. Missing artwork does not hide a result.
- Individual downloads are limited to 2 MiB, and the cache is pruned to 100 MiB after searches. Album artwork expires after 30 days of inactivity. Playlist artwork URLs are temporary, so those files are refreshed or pruned after one hour and cache hits do not extend that lifetime.
- The launcher asynchronously runs `python3 spotify_backend.py search <type> <query>` and `python3 spotify_backend.py play <type> <id>`. Playback may run `pgrep -x spotify` and `gtk-launch com.spotify.Client` if there is no available device.
- The configured Spotify Client ID identifies the application; it is not an account credential. The helper has no built-in shared application ID. Access and refresh tokens remain only in the local token cache.

## Release notes

### 1.1.0

- Add catalog album and playlist search and playback without changing the default track search mode.
- Ignore delayed responses from earlier queries and handle missing artwork and owner metadata.

### 1.0.4

- Remove the two-second typing debounce; search immediately when the query changes.
- Retain Spotify rate-limit cooldown handling for personal applications.

### 1.0.3

- Use the application configured in `spotify_player` for token refresh instead of a hard-coded shared ncspot Client ID.
- Use Spotify's development-mode search limit of 10 results and document personal-application authorization.

### 1.0.2

- Wait for two seconds without a query change before searching Spotify.

### 1.0.1

- Respect shared Spotify rate-limit cooldowns for search, playback, and token refresh.
- Keep search results when concurrent cache cleanup removes an artwork entry.
- Bound device discovery with one deadline and give search/playback helpers explicit process timeouts.

From the repository root, run `python3 -W error::ResourceWarning -m unittest discover -s spotify/tests -v`. The backend suite uses local HTTP fixtures and temporary cache/token files, not real Spotify credentials or playback. If you have Lua installed, `lua spotify/tests/test_launcher.lua` checks the launcher with stubbed Noctalia APIs.
