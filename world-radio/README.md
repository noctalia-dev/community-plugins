# World Radio

Browse thousands of internet radio stations from around the world and play
them straight from a Noctalia panel - each country shows its flag, and while a
station plays, its name and logo appear in Noctalia's media widget through
mpv-mpris.

## Plugin

| Field   | Value                                                  |
| ------- | ------------------------------------------------------ |
| ID      | `nilsonlinux/world-radio`                              |
| Entries | Bar widget: `radio`; Panel: `Panel`; Service: `sync`   |

## Features

- **Dashboard** - two stat cards (total stations and total countries) fetched
  from the radio-browser.info stats API, animated with a count-up effect every
  time the panel opens. Below them, genre and decade chips, then a searchable
  list of every country sorted by station count with each country's flag.
- **Tappable stat cards** - tap **Total stations** to open every station in
  the directory ordered by votes (`Load more` fetches the next 100), or tap
  **Total countries** to open the full country list (paginated 50 at a time).
- **Paged country list** - the dashboard's "All countries" drawer and the
  **All countries** view render 50 countries at a time with a `Load more`
  button, so the full ~240-country list never locks the panel while opening.
- **Per-country stations** - tap a country to list its stations ordered by
  votes. A search box above the list filters them by name, and rows show the
  station's favicon (downloaded on demand), codec, bitrate and vote count,
  with a `Load more` button for the next page (100 stations per page).
- **Favorites** - star any station to save it; all favorites live in one
  place and are persisted to disk.
- **Local radios** - add your own stations by URL (name is optional and
  guessed from the host), with an optional cover image URL that shows as the
  station's thumbnail in the list and as its logo in the media widget. Each
  one can be edited later (name, URL or cover), played, favorited, or
  removed; they persist across restarts in a separate file.
- **Playback via mpv** - stations are played through `mpv` (85% volume by
  default; falls back to `ffplay` when mpv is missing; station switching needs mpv).
  Starting a station gives mpv the whole source list as a playlist, so the
  panel's mini player and Noctalia's native media controls can move between
  stations with Next/Previous. The mini player shows a pulsing green live icon
  while a station is playing.
- **Station switching** - scroll **up** on the bar widget for the next station
  and **down** for the previous one (one move per gesture), or use the Next /
  Previous buttons in Noctalia's media widget. A headless service keeps the
  current station in sync with mpv even while the panel is closed.
- **Station name and logo in the media widget** - mpv labels every playlist
  entry with the station name. When an entry starts, the bundled helper sets
  `force-media-title` and `cover-art-files` for that entry, and mpv-mpris
  publishes them as `xesam:title` and `mpris:artUrl`, so Noctalia's media
  panel shows the station name and its own logo. The station you start is
  downloaded first; other stations use their cached logo (or none). For local
  radios the plugin looks the artwork up automatically (see below); the
  optional cover URL is only an override. Editing the cover of the station
  that is currently playing restarts mpv at the same queue position, because
  mpv-mpris caches `mpris:artUrl` per stream.
- **Now playing on the bar** - while a station plays, the bar widget shows its
  name next to the icon (configurable, see `show_now_playing`) and a tooltip
 with "Now playing: `<station>`".
- **Current song in the mini player** - the bundled mpv helper mirrors the
  stream's ICY metadata (`icy-title`) to `song.txt`, so the panel's mini player
  shows the current song under the station name and scrolls long titles. The
  native media widget keeps showing the station name.
- **Two languages** - English and `pt-BR` translations.

## Requirements

Install `mpv` and make sure it is on `PATH`. If `mpv` is missing, playback
automatically falls back to `ffplay` (provided by `ffmpeg`), also expected on
`PATH`.

- `mpv` - the primary player used by the plugin (declared dependency).
- `ffmpeg` - only used as the `ffplay` fallback when `mpv` is not installed
  (declared dependency).
- `mpv-mpris` - **required** for Noctalia's media panel integration. It
  publishes mpv as an MPRIS player, including the station title (`xesam:title`)
  and the artwork (`mpris:artUrl`), and exposes the Next/Previous actions used
  by the media widget and by wheel switching. Install the distro package (for
  example `sudo pacman -S mpv-mpris` on Arch/Artix) or drop `mpris.so` into
  `~/.config/mpv/scripts/`. Without it Noctalia sees no MPRIS player, so the
  media panel keeps saying nothing is playing.
- `glib2` - provides `gdbus` (declared dependency). The background service uses
  it to call MPRIS Next/Previous on mpv.
- `perl` - only used by the optional Discord Rich Presence (declared
  dependency). The bundled `discord-ipc.pl` needs core modules only.
- **Network** - reaching `radio-browser.info` is required for the country
  list, the stats cards, all station lists and searches. No API key or
  account is needed; the service is a public, free API.
- The panel only works while a network connection is available to reach
  `radio-browser.info`.

## Usage

Open the panel directly with:

```sh
noctalia msg panel-toggle nilsonlinux/world-radio:Panel
```

or click the radio widget (`radio`) placed in the bar. The panel opens as a
floating window centered on the screen by default.

1. **Dashboard** - search or scroll the country list; the stat cards show the
   total of stations and countries with a count-up animation on open. Tap a
   country to open it.
2. **All stations** - tap the **Total stations** card to browse the whole
   directory ordered by votes (100 per page). Tap **Total countries** to open
   the full country list (50 per page). Use `Load more` to fetch the next
   page.
3. **Country view** - type in the search box to filter stations by name, tap
   the play button on a station to start it (it becomes a stop button while
   playing), the star to favorite it, or `Load more` for the next page.
4. **Favorites** - the star button in the header lists every station you
   starred.
5. **Local radios** - the broadcast button in the header opens your saved
   stations; `+` lets you add one with a stream URL (an optional name and an
   optional cover image URL). Artwork is fetched automatically when possible:
   the plugin asks `radio-browser.info` for the stream, reads the station page
   for Zeno streams, and falls back to the stream host's `og:image`. The cover
   URL field is only an override for stations whose artwork cannot be found.
   Use the pencil button to edit a station and the trash button to remove it.
6. While a station plays, check the media widget for the station's name and
   logo, and the bar for the now-playing name. Scroll up/down over the bar
   widget to move to the next/previous station, or press Next/Previous in the
   media widget; both work with the panel closed. The panel's mini player has
   its own previous/next buttons as well, plus a volume slider and a mute
   button that change the playing stream instantly (the level is remembered
   for the next station and across restarts).

## Settings

### Bar Widget

| Setting            | Type    | Default  | Description                                             |
| ------------------ | ------- | -------- | ------------------------------------------------------- |
| `glyph`            | `glyph` | `radio`  | Icon shown in the bar for the widget.                   |
| `show_now_playing` | `bool`  | `false`  | Show the currently playing station name next to the icon (the tooltip always keeps it). |

### Plugin

| Setting             | Type     | Default | Description |
| ------------------- | -------- | ------- | ----------- |
| `discord_rpc`       | `bool`   | `false` | Show the station and current song as a "Listening to ..." Discord Rich Presence. |
| `discord_client_id` | `string` | `""`    | Application ID from <https://discord.com/developers/applications>. Its name is shown in the activity header. |

Discord Rich Presence is opt-in. When enabled, the `sync` service builds the
activity: the current song (from the stream metadata) or the station name, the
country flag, an album cover looked up on the iTunes Search API with a Deezer
fallback, the station logo (checked first, since many radio-browser logos are
dead links) and an "Open station" button. Luau has no socket API, so the bundled
`discord-ipc.pl` (core Perl modules only) just holds the connection to the
local Discord client. It runs only while something is playing, and exits when
the option is turned off, playback stops, or Noctalia quits.

## IPC

Panel toggle and station transport:

```sh
noctalia msg panel-toggle nilsonlinux/world-radio:Panel
noctalia msg plugin nilsonlinux/world-radio:sync all next
noctalia msg plugin nilsonlinux/world-radio:sync all previous
```

While a station plays, the plugin publishes
`{ name, uuid, url, flag, session, pos }` on the `playing` state channel
(`noctalia.state`); `widget.luau` watches it to update the bar text, tooltip
and icon, and the panel watches it to adopt stations changed from outside the
panel. The bar widget publishes `{ id, dir }` on `skip_request`; the service
turns each new id into an MPRIS Next (`dir = 1`) or Previous (`dir = -1`).

## Notes

- A headless `sync` service runs for the whole session. It follows mpv's
  playlist position (`now.json`), keeps `playing.json` pointing at the station
  that is actually playing, publishes the widget state, and performs
  Next/Previous through MPRIS for wheel gestures. Fetching and browsing still
  happen only in the panel.
- **Network calls** - the plugin talks to `radio-browser.info`
  (`de1.api.radio-browser.info`) using `/json/countries`, `/json/stats`,
  `/json/stations/search` (`hidebroken=true`, ordered by votes) and
  `/json/stations/byurl` for automatic local-radio artwork, with a
  `User-Agent` of `nilsonlinux/world-radio/1.2.0`. When that lookup misses,
  it may fetch `https://zeno.fm/radio/<name>/` for Zeno streams or the stream
  host's home page to read its `og:image`. Cover images are downloaded only
  from `http(s)://` URLs. No credentials are sent.
- **Processes** - playback spawns `mpv` (or `ffplay`) per station; the PID is
  stored in `player.pid` so the next play/Stop kills it cleanly. mpv is given
  the whole queue as `--playlist` with `--loop-playlist=force`, so its MPRIS
  Next/Previous wrap around the queue. Before any `kill`, the PID is
  cross-checked against `/proc/<pid>/comm` and `/proc/<pid>/cmdline` to confirm
  the process is actually `mpv`/`ffplay`, so a stale pid file that was recycled
  by an unrelated process is never signalled. The debounce and animation timers
  shell out to `sleep`.
- **Files** - runtime data lives in the plugin's data directory and survives
  reloads: `countries.json` and `stats.json` (4h cache), `favorites.json`,
  `custom-stations.json`, `playing.json` (mini player state + session),
  `queue.m3u` / `covers.txt` (mpv playlist and per-entry logos), `now.json`
  (current playlist position written by the mpv helper), `volume.txt`
  (mini player volume and mute, picked up live by the mpv helper), `thumbs/` (downloaded
  favicons) and `player.pid`. All of them can be safely deleted to force a
  refresh. Favicon file names derive from a sanitised station id (non
  `[A-Za-z0-9_-]` characters are stripped) and downloads only accept
  `http(s)://` artwork URLs, so a remote station id or favicon cannot write
  outside `thumbs/`.
- While a station plays, the mini player state and the mpv session token are
  persisted to `playing.json`. If the plugin reloads (for example after
  toggling another plugin in Settings), the panel restores the mini player on
  next open as long as the player process is still alive, and the service
  ignores a `now.json` left behind by an older session. Deleting
  `playing.json` clears it.
- Station logos sometimes fail to download (some favicons return 403/404) -
  playback is never blocked by that; the station just plays without artwork.
  Covers are resolved from the favicon cache when each playlist entry starts;
  only the station you start is downloaded before playback.
- The media panel title is forced to the station name for each playlist entry,
  so it stays readable even for streams that would otherwise report a generic
  `stream` title. The mini player reads the current song from the stream's own
  ICY metadata instead, so it does not depend on MPRIS titles.
- **Discord Rich Presence** (only when `discord_rpc` is on; nothing below
  happens otherwise):
  - *Network* - for each new song, `https://itunes.apple.com/search` and, if
    that misses, `https://api.deezer.com/search` are queried with the artist
    and title to find an album cover. A cover is only used when both the
    artist and the title match. The station logo URL is fetched once to check
    that it is a real image, and when it is missing or dead,
    `https://www.google.com/s2/favicons` is asked for the station site's
    favicon. Results are cached in memory. Only image URLs are sent to
    Discord, which loads them itself.
  - *Process* - `perl discord-ipc.pl` is started while a station is playing
    and holds the connection to Discord's local IPC socket
    (`$XDG_RUNTIME_DIR/discord-ipc-*`, including the Flatpak/Snap/Vesktop
    locations). It exits when the option is turned off, ~30 s after playback
    stops, or when Noctalia exits. Process checks use `processMatches`, so no
    extra commands are spawned.
  - *Files* - the service writes the activity to
    `$XDG_RUNTIME_DIR/noctalia-world-radio-discord.txt` (tmpfs) only when it
    changes, and removes it when the option is turned off. Helper errors go to
    `$XDG_RUNTIME_DIR/noctalia-world-radio-discord.log`.
  - Pausing through MPRIS clears the presence (uses `noctalia.mediaPlayer()`,
    plugin API 51; on older shells the presence just stays until Stop).

## License

MIT
