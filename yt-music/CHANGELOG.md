# Changelog

## [0.4.7] - 2026-12-12

### Fixed
- **Fresh stream URLs no longer stop playback**: a googlevideo URL answers 403 for its first ~2 s after `yt-dlp` returns it, so a track that was not prefetched and fell back from the `visionos` fast path to the default clients usually failed with "Playlist failed to start". mpv now loads `scripts/stream-retry.lua`, which holds the failed open and retries the same URL once it is ~3 s old; a URL that still fails ends the track exactly as before.
- **No second `yt-dlp` run inside mpv**: mpv is started with `--ytdl=no`. The plugin already passes resolved URLs, and mpv's ytdl hook re-ran `yt-dlp` on the googlevideo URL whenever an open failed.

## [0.4.6] - 2026-11-24

### Fixed
- **Audio-only Opus streams**: the resolver and the offline downloader no longer force `yt-dlp`'s `mweb,web` clients. Those clients now return no audio-only formats, so `bestaudio/best` fell back to format 18, a 360p video with AAC-LC 128 kbps audio (offline downloads saved that MP4 video under an `.opus` name). With `yt-dlp`'s default clients the same request returns Opus format 251 (~120-160 kbps, 48 kHz, audio only).
- **Faster stream start, no preroll-ad 403s**: streams and downloads first ask `yt-dlp`'s `visionos` client without cookies. It returns the same Opus 251 in one request (~1.4 s instead of ~4.5 s), needs no JS runtime, and gets no preroll ad. With cookies most tracks carry a 6 s ad, and the fresh URL answers 403 until ~4 s after it is issued. Results that are not audio-only fall back to the default clients with cookies at once; the fast path then rests for 10 minutes. Downloads no longer sleep through the ad (~2 s instead of ~8.6 s per track).

## [0.4.4] - 2026-11-04

### Added
- **Helium sign-in**: Helium Browser (`helium`) is listed on the sign-in page and authenticated through the same DevTools route as the other Chromium browsers. AppImage installs need `helium` on `PATH`. When the debug window is closed before extraction, the fallback reads Helium's own profile from `~/.config/net.imput.helium` (or the `.dev` variant).

## [0.4.3] - 2026-11-03

### Fixed
- **Browser detection**: browsers packaged under their own binary name (Brave Origin's `brave-origin`, Zen's `zen-browser`) and Flatpak installs that only expose an app id on `PATH` are now listed on the sign-in page instead of showing up greyed out.
- **Zen sign-in**: the Zen profile is looked up in `~/.config/zen`, `~/.zen` and the Flatpak profile directory, and the profile `[Install*] Default=` points at is preferred over a leftover `Default=1` profile that holds no cookies.
- **Cookie file safety**: picking Zen when no Zen profile is found reports the missing profile instead of running `yt-dlp` with an invalid browser spec and truncating a `cookies.txt` that still works.

## [0.4.0] - 2026-10-08

### Added
- **Playlist filter**: filter the open playlist by title or artist. Matches paginate, and "Play all" queues exactly what is on screen.
- **Playlist prefetch**: the whole playlist loads on open, so paging and filtering are instant caching for 30 mins
- **Fuzzy filters**: the Queue, Offline and Library pages now have fuzzy filtering
- **Offline Cached tab**: Cached tracks now listed in 'Offline' page
- **Settings tabs**: the Settings page has same tabbed-view as other pages
- **Track row menu**: hover a row for quick actions, or right-click the actions button for the full context menu.

### Changed
- **Native I/O and argv refactor**: filesystem work, JSON filtering and network calls now go through Noctalia's native APIs and `argv` invocations instead of spawning shell helpers.
- **Requires Noctalia API 28** (was 26).
- Track rows carry one combined download/cache indicator, and the old play-next button is gone.

### Fixed
- Minor UI fixes

## [0.3.3] - 2026-09-28

### Added
- **Queue reordering**: drag a track by its grip to move it; the playing track keeps playing and follows its own place. A manual order also supersedes the pre-shuffle snapshot.

## [0.3.2] - 2026-10-02

### Added
 - **Media widget transport**: Next/Previous now work in Noctalia's core media widget (and `playerctl`) while a track plays, advancing the same queue as the miniplayer and full panel.
 
## [0.3.1] - 2026-09-28

### Fixed
- **Player bar artist fallback**: the subtitle line now shows `Unknown artist` when a track is loaded without artist metadata instead of `Pick something to play`.

## [0.3.0] - 2026-09-25

### Added
- **Shell corner radius scale**: every panel and mini-player surface now follows the shell's `shell.corner_radius_scale` setting via `theme.radius` (default 12 * scale), re-read each time a panel opens.

## [0.2.8] - 2026-09-24

### Fixed
- **Tracks starting paused**: mpv is now launched with `--pause=no` so songs starts playing immediately instead of being stuck in a paused state.

## [0.2.7] - 2026-09-21

### Added
- Music artwork in the Noctalia media widget via MPRIS (`mpv-mpris` `cover-art-files`).

## [0.2.6] - 2026-09-12

### Fixed
- **CPU budget watchdog**: Decoupled state watch callback handling in `service.luau` using asynchronous dispatch, preventing Noctalia's watchdog from killing the service with `state watch callback exceeded its CPU budget`.
- **UTF-8 string corruption**: Replaced byte-class patterns (`[^•]`) with byte-safe plain string search in delimiter parsing (`helpers.luau`), resolving invalid UTF-8 byte crashes (`0x96`) on Asian characters, Japanese typography, and unicode delimiters.
- **Playlist track count fallback**: Added fallback calculation for albums and playlists lacking explicit total track count to prevent the UI from remaining stuck on `Loading tracks... 0 total`.
- **Atomic offline library audit**: Prevented playlists from temporarily vanishing or showing 0 tracks during startup/rescan by making downloaded playlist state transitions atomic.
- **Login state detection race**: Added fallback disk verification for `cookies.txt` in UI state initialization, preventing temporary unauthenticated banner flashes during startup.
- **Download metadata disk writes**: Batched offline metadata saves during bulk playlist queueing instead of writing disk state per item.
- **Scratch file collisions**: Increased scratch file rotation pool from 8 to 128 slots to prevent concurrent request data overwrites.
- **Offline library protection**: Prevented library refresh from executing when offline or wiping cached playlists on failed fetches.

### Added
- **Manual library refresh**: Added refresh buttons with animated loading spinner states to both the sidebar header and the Library view to trigger instantaneous resync of user playlists and library state.
- **Stream resolution resilience**: Updated yt-dlp resolver to request `bestaudio/best` with `mweb,web` client fallbacks, bypassing YouTube throttling without unnecessary audio re-encoding.
- **In-memory thumbnail caching**: Avoids redundant disk stat calls for already resolved thumbnail paths.

## [0.2.5] - 2026-09-04

### Fixed
- **Rapid skipping**: songs skipped over are no longer fetched or played
- **Playback after skipping**: fixed a race where the new player instance could lose its control socket, leaving duration at 0:00 and transport controls dead.
- **Netcat flavors**: mpv control now works with both OpenBSD netcat and ncat (Fedora/RHEL default).

### Added
- **Dependency healthcheck**: the login page shows a card checking yt-dlp, mpv, jq, netcat and curl : versions, staleness, and unix-socket support, with a refresh button.
- **Boot diagnostics**: debug.log now records platform, plugin/host versions, auth state, and detected browsers on every start.

## [0.2.4] - 2026-09-03

### Added
- **Albums & Artists search**: search tabs now include dedicated filters for Albums and Artists.
- **Player bar download button**: save the currently playing track for offline listening with one click next to the stats button.

### Fixed
- **Chromium browser login**: seamless sign-in support for Chrome, Brave, Edge, and Vivaldi — automatically extracts cookies even when the browser is running.
- Fixed row alignment and button flicker when track thumbnails load in.
- Fixed crashes caused by special characters in YouTube song titles.
- Filtered Recommended Mixes on the home feed to show official YouTube Music radios.
- Clearing thumbnail cache now properly re-downloads missing covers across all pages.

## [0.2.3] - 2026-09-02
- Sync with community release

## [0.2.2] - 2026-08-22

### Added
- **Offline mode**: a new Offline view in the sidebar gathers your downloaded playlists and saved songs in one place. When your connection drops, the app keeps working with what's on disk — playback automatically skips tracks that aren't downloaded, and rows show you what's available offline. Your downloads stay listed even after restarting or clearing caches.
- **Artist pages**: search results can now include artists — open one to browse their songs and albums in a dedicated view.
- **More playlist results**: searching playlists now fills all 25 result slots instead of stopping at 5.

### Fixed
- The Songs tab shows real song matches again instead of an unrelated mix of content.
- The Playlists tab shows featured playlists from Youtube Music
- Per-song play stats now reset when the track changes instead of sticking to the previous song.

## [0.2.1] - 2026-08-21

### Added
- **Playlist suggestions**: YT Music's suggestion shelf now renders below a playlist's pagination controls; clicking one plays it immediately while the rest of the queue continues.
- **Playing-context highlight**: "Play all" and recently-played playlists now light up in the sidebar while their queue is playing, matching single-track row behavior.
- **Offline hygiene**: Removing cookies.txt clears Recently Played and the saved session from both memory and disk; sidebar hides Recently Played while not logged in.

### Fixed
- Playlists no longer paginate past their declared track count — YouTube's suggestion rows no longer count as playlist members or added to the disk cache
- Rapidly opening two playlists no longer lets a slow response for A render under B's title (stale-response guards + per-request scratch files end cross-request corruption).
- Stream URLs cached on disk expire after 4h instead of being served forever.
- Like/unlike reports real success/failure (curl exit status) instead of always claiming OK.
- Shuffle: toggling it physically shuffles the upcoming queue in place (visible in Queue view) and un-shuffling restores the original order; rapid next presses can no longer repeat tracks.
- Mini/full panel opened together can no longer silently swallow each other's commands (request nonce collisions eliminated via millisecond-clock seeds).
- Cached thumbnail fetches are shell-safe against hostile URLs; cache-clear targets are allowlisted.
- Debug log is capped (~512KB, trims to newest 128KB) instead of growing unbounded.

### Changed
- Removed dead code paths (orphaned `daemon.sh`, uncalled API helpers, inert widget state watch).
- Home page defers building the Your Library grid until needed and shows 15 Quick Picks / 6 mixes, noticeably reducing full-panel open lag.

## [0.2.0]

Initial public release: YouTube Music browsing (home feed, search with Top/Songs/Playlists tabs), playlists and queue management, miniplayer + full shell view, offline downloads with per-cache management, session restore, cookie-based sign-in across nine browsers.
