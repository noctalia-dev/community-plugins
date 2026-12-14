# Media Lyrics

A full-featured media player panel with **time-synced lyrics** for the Noctalia desktop shell. Karaoke-style lyric carousel (9/12/16 visible lines per size preset), album cover, transport controls, and a progress bar — all in one floating panel — or as a **desktop widget** pinned to the desktop and shown on the lockscreen. **Pure Luau implementation**: no playerctl, no python daemons, no GTK overlays — runtime needs `busctl` (MPRIS) and `curl` (lrcmux / LRCLIB / NetEase HTTPS).

| Light theme | Dark theme |
| --- | --- |
| ![Media Lyrics panel (light)](screenshots/panel-light.png) | ![Media Lyrics panel (dark)](screenshots/panel-dark.png) |

| Centred karaoke with the 3-2-1 countdown | Desktop widget |
| --- | --- |
| ![Media Lyrics panel with the countdown](screenshots/panel-countdown.png) | ![Media Lyrics desktop widget](screenshots/desktop-widget.png) |

| Adding the desktop widget |
| --- |
| ![Adding the desktop widget in the editor](screenshots/desktop-widget-editor.png) |

The audio-reactive chip, its spectrum driven by the host:

![Audio spectrum in the bar chip](screenshots/audio-spectrum.png)

## Plugin

| Field | Value |
| --- | --- |
| ID | `tranzem/media-lyrics` |
| Entries | Bar widget: `now-playing`; desktop widget: `desktop`; panels: `panel` (medium 520×520), `panel-compact` (440×440), `panel-large` (640×640), `panel-mini` (360×120); service: `service`; shortcut: `toggle`; layer: `overlay` |

## Requirements

- plugin API 51
- `busctl` (systemd, present on every Arch install)
- `curl` — used for the HTTPS lyric fetches: lrcmux (word-timed) first, then
  LRCLIB, then NetEase Cloud Music (spawned as `curl -sSf -m 4 --connect-timeout 2 -4 <url>`,
  argv-only, no shell; the CLIs resolve IPv4 faster than the built-in HTTP
  client on some setups)
- Outbound HTTPS access to `https://api.lrcmux.dev`, `https://lrclib.net` and
  `https://music.163.com` (the order is configurable via `source_order`)

No player-specific software. Any MPRIS-capable player works: Spotify, MPD, Cider, web players, VLC, and anything else that exposes MPRIS over D-Bus. `sleep` (coreutils) is used for a short refresh delay after transport commands.

## Usage

Enable the plugin, then open the panel:

```sh
noctalia msg plugins enable tranzem/media-lyrics
noctalia msg panel-toggle tranzem/media-lyrics:panel
```

The panel opens at the size preset selected by the `panel_size` setting
(compact 440 / medium 520 / large 640). The `now-playing` bar widget and the
`toggle` control-center tile both open the selected preset; you can also open
a specific preset directly:

```sh
noctalia msg panel-toggle tranzem/media-lyrics:panel-compact
noctalia msg panel-toggle tranzem/media-lyrics:panel-large
noctalia msg panel-toggle tranzem/media-lyrics:panel-mini
```

`panel-mini` is a compact always-on surface (cover + the current lyric line)
intended for pinning to the desktop; it does not close on outside clicks.

A **desktop widget** shows the same view directly on the wallpaper and on the
lockscreen. Add it from the desktop-widget editor (right click on the desktop →
*Add widget* → **Media Lyrics**), then drag it wherever you like. A desktop
widget is not tied to a panel surface, so unlike `panel-mini` it stays put while
you open other panels. Its own settings:

| Setting | Default | Effect |
| --- | --- | --- |
| `lines` | `3` | Minimum lyric lines to show. The band is a fixed number of display lines, so a **short** track shows more than this rather than leaving the space empty — raise it to fill a taller widget. |
| `width` | `320` | Wrap budget in px. Set it to roughly `box_width` minus the tile padding, or long lines will be broken earlier than they need to be. |
| `height` | `270` | Height the content aims for (px). |
| `padding` | `16` | Inner padding when `background` is on. |
| `background` | off | Draw a card behind the content. Off by default, matching the built-in desktop widgets. |
| `show_artist` | on | Show the artist under the title. |
| `show_cover` | on | Show the album cover. |

Leave **no fixed size** in the widget's own box settings (`box_width` /
`box_height` = 0, the default): the host then sizes the tile to the content plus
its own `background_padding`, which gives equal insets on all four sides at any
size. Pinning a larger box simply centres the same content with wider margins.

Add the `now-playing` widget to your bar: a compact chip with the album
cover and **Title - Artist** of the active MPRIS player. Its gestures mirror
the shell's built-in media widget:

- **Left click** — open the lyrics panel.
- **Right click** — play/pause.
- **Middle click** — this widget's display settings.
- **Wheel / mouse back / forward** — previous / next track.
- On a **vertical bar** the chip collapses to the artwork only.

Display options are edited in the widget's own settings popup (middle click):

| Setting | Default | Effect |
| --- | --- | --- |
| `album_art_only` | off | Show only the artwork, no text |
| `hide_album_art` | off | Hide the artwork and its fallback icon |
| `hide_artist` | off | Show only the track title |
| `artist_first` | off | Show `Artist - Title` instead of `Title - Artist` |
| `min_length` | 80 | Minimum widget length (px) — accepted for parity; plugin chips are sized by the host to their content |
| `max_length` | 220 | Text area width (px); long titles truncate or scroll to fit |
| `art_size` | 16 | Artwork size (px) |
| `title_scroll` | none | Scroll long titles: `none`, `always`, or `on hover` |
| `hide_when_no_media` | off | Hide the chip when no MPRIS player is active |
| `show_lyric_line` | off | Show `Title · current line` in the chip instead of `Title - Artist` while synced lyrics are ready (long lines scroll with the marquee; falls back to the artist line otherwise) |
| `audio_spectrum` | off | Draw a live audio spectrum next to the chip, fed by the host from the PipeWire monitor |
| `audio_spectrum_bands` | 8 | Number of spectrum bands, 1–64 (1 px bars above 16) |

A `toggle` shortcut (control-center tile) is also available. Bind it to a hotkey in Noctalia's shortcut settings, or from your compositor:

```toml
"Ctrl+Alt+M" = "spawn:noctalia msg panel-toggle tranzem/media-lyrics:panel"
```

The panel shows the active MPRIS player automatically; when nothing is playing it renders an empty state.

## Features

- **Word-by-word karaoke** — the highlight sweeps the current line one word at a time
  when the lyrics carry word timestamps (enhanced LRC: `<00:12.00>word` markers inside
  the line, stripped from the displayed text). Without those markers the sweep is even
  across the line, which is all the line timestamps can honestly support. Long lines
  wrap and the sweep follows each wrapped row. Needs a shell with `ui.fillLabel`
  (plugin_api 51); on older shells the current line is simply shown in the accent colour.
  The `word_sweep` desktop-widget setting (on by default) switches the progression off:
  the whole line then lights up at once and the highlight steps line by line.

  ![Word-by-word karaoke: the highlight sweeps the current line word by word](screenshots/word-by-word.png)

- **Karaoke lyric carousel** — 9/12/16 lines visible at once (compact/medium/large presets); the active line is bright, neighbours fade by distance (Clavis-style). Works with synced (LRC) and plain lyrics.
- **Centred karaoke** — the active line is pinned to the vertical centre of the lyrics area (symmetric window around the cursor or the playing line): the first line starts centred on load, the anchor holds the centre line through the track, and the last line returns to the centre at the end. A **3-2-1 countdown** fills the space this frees above the first line, shown only in the last three seconds before it starts. Compact/medium/large only — `panel-mini` is untouched.
- **Clickable lyric lines** — click a synced line to seek the player to that timestamp.
- **Per-track timing offset** — `+`/`-` buttons (100 ms) and `reset` in the footer (bottom-right); footer shows the current offset in ms (e.g. `Offset +300 ms`), hover over the block shows a tooltip. `reset` (or `Tab`) returns to the global `offset_ms`, `Right`/`Left` keys do the same. Overrides persist in `offsets.json`.
- **Manual lyric scroll** — Up/Down step a line (the host's chord validator accepts only basic key names; PageUp/PageDown/Home/End are rejected).
- **Word-timed source (lrcmux)** — asked first by default: it answers with
  per-word timestamps, which the karaoke sweep rides on; a wrong recording is
  refused and the chain moves on.
- **LRCLIB integration** — exact `/api/get` lookup first, `/api/search` fallback, LRC parsed in pure Luau.
- **Lyrics variants picker** — the header "list" button (always visible while a track plays) fetches the full LRCLIB search result on demand and lists alternative lyric versions, each with a preview of its first lines so two versions of the same song are not identical rows: pick one to switch instantly (the playing lyrics are never interrupted while the list loads), pick **Default** to restore the automatic chain, or switch again at any time — the candidate list stays in memory per track. Only candidates that match this recording (title, artist, duration within 5 s) are offered.
- **NetEase Cloud Music fallback** — no-auth second source for LRCLIB misses (public endpoints, browser headers only): synced LRC wins, candidates ranked by title/artist + duration, metadata lines stripped; instrumental placeholders are filtered.
- **Retry without reloading the track** — when a lookup fails, the panel offers **Retry**, and lyrics are fetched again after the machine resumes from suspend.
- **Local `.lrc` files** — a `.lrc` next to the audio file is picked up first; `Artist - Title.lrc` in the local lyrics folder takes priority over the network.
- **Marquee titles** — long track/artist names hold for 2 s, then scroll slowly instead of wrapping or clipping. Overlap-free (per-slice node recreation).
- **Album cover + seekable progress bar** — click to jump, drag to scrub (a real `ui.slider`), interpolated between polls; transport controls (prev / play-pause / next), shuffle and repeat state.
- **Live lyric line in the chip** — optional `show_lyric_line` widget setting: while synced lyrics are ready the chip shows `Title · current line` instead of the artist (steps with playback, marquee for long lines).
- **Desktop widget** — the same now-playing / lyrics view as a background layer-shell tile, pinned to the desktop and visible on the lockscreen, with no panel open. Long lyric lines wrap (measured in em and broken at the word nearest the middle), the band keeps a constant height so the widget never jumps as the lyrics arrive, and the tile uses the host's widget surface (background, opacity, radius, padding — edited in the desktop-widget editor).
- **Audio-reactive chip** — optional `audio_spectrum` setting: the bar chip draws a live band meter driven by the host's PipeWire monitor.
- **Tooltips** — transport buttons and the offset block explain themselves on hover. Lyric rows show no tooltip; clicking a row still seeks to that line.
- **Settings** — lyric timing offset in ms, on-disk cache, local lyrics folder. Translatable UI: strings go through Noctalia's i18n (`noctalia.tr`, English ships in the plugin; other locales via Noctalia Translate).
- **Save `.lrc` export** — "Save .lrc" in the panel footer writes the loaded lyrics to a `.lrc` file: next to the audio file for local tracks, into the local lyrics folder (or the plugin data directory) for streams. An existing file is never overwritten; the notification offers **Show in folder** (older shells get a plain notification).

  ![Lyrics saved notification with Show in folder](screenshots/export-saved.png)

- **Desktop overlay** — opt-in (`overlay_enabled`) full-screen, click-through layer with the current line and its karaoke word fill plus up to two following lines (`overlay_lines`), parked at the bottom, centre or top of the screen (`overlay_anchor`). It shows only while a track with lyrics plays, hides on pause and stop, and never takes the keyboard.

  ![Desktop overlay: karaoke word fill with following lines](screenshots/overlay-karaoke.png)

  ![Desktop overlay: pause marker between the lines](screenshots/overlay-pause.png)

- **Cover background** — opt-in (`cover_background`): the album art fills the panel behind the interface, dimmed, while the lyrics and controls stay fully readable on top. The desktop widget gets the same background when its box has a fixed size. Cover images everywhere render uncropped, so non-square art is shown whole inside its frame.

## Advantages over alternative lyric plugins

- **Lean runtime.** No playerctl, python daemons, pip packages, or GTK overlays to install and maintain — just `busctl` and `curl`, present on virtually every Linux system. Enable → works.
- **Player-agnostic.** Reads MPRIS directly via Noctalia's D-Bus aggregator — works with any player, not tied to a specific app.
- **A real panel, not a 1–3 line bar widget.** Full-screen-height carousel with 9–16 visible lines (per size preset) keeps whole verses in view.
- **Overflow handled properly.** Long titles get a marquee, single-line sanitizer strips embedded newlines, integer button heights prevent glyph overlap.
- **Offline-friendly.** LRCLIB responses are cached; local `.lrc` files work without network at all. The shell's `offline_mode` is respected: with it on, no online lookup is even attempted.
- **Pause marker.** During long instrumental gaps the lyric line is replaced by `♪♪♪` (configurable text and gap threshold) instead of hanging stale.
- **Also a desktop widget.** The same view can live on the wallpaper and the lockscreen, where a panel cannot.

## Settings

### Desktop widget

Per-instance settings, in the widget's own settings popup:

| Setting | Type | Default | Description |
| --- | --- | --- | --- |
| `width` | `int` | `320` | Content width in logical px (160–4000). Auto-size mode only: with a fixed box in the widget editor the box width wins and this value is ignored. |
| `font_size` | `int` | `12` | Lyrics font size (8–96); the row height follows it. |
| `lines` | `int` | `3` | Lyric lines in the window (1–15); a wrapped line takes two rows. |
| `color` | `color` | `on_surface` | Colour of the regular lyric rows. |
| `active_color` | `color` | `primary` | Colour of the current line and the karaoke sweep. |
| `shadow` | `bool` | off | Drop shadow behind the lyric text. |
| `word_sweep` | `bool` | on | Word-by-word sweep of the current line; off = the whole line lights at once. |
| `show_artist` | `bool` | on | Artist line under the title. |
| `show_cover` | `bool` | on | Album art in the header. |
| `cover_bleed` | `bool` | on | Cover background shape: on — the art reaches the widget edges (corners follow the widget rounding); off — a rounded cover block inside the padding with exactly the radius set in the editor. |
| `hide_when_no_media` | `bool` | off | Hide the widget when no MPRIS player is active. |
| `hide_when_idle` | `bool` | off | Hide the widget while playback is paused. |

The widget surface itself — background, colour, opacity, radius, padding — is the
host's and is edited in Noctalia's desktop-widget editor.

### Plugin

| Setting | Type | Default | Description |
| --- | --- | --- | --- |
| `panel_size` | `select` | `medium` | Panel size preset: `mini` (360×120 chip panel), `compact` (440×440, 9 lyric lines), `medium` (520×520, 12 lines), `large` (640×640, 16 lines). The row budget is derived from the measured lyrics area and the real row pitch, so it can never overshoot the panel. The bar widget and the control-center tile open this preset. |
| `offset_ms` | `int` | `0` | Shift lyric timing in milliseconds, range **−2000…2000**: positive shows lines earlier, negative later. |
| `use_cache` | `bool` | `true` | Cache fetched lyrics in the plugin data directory for offline reuse. |
| `local_lyrics_dir` | `folder` | `~/.local/share/media-lyrics` | Folder with local `.lrc` files named `Artist - Title.lrc`; searched before LRCLIB. |
| `source_order` | `string` | `lrcmux, lrclib, netease` | Which online provider is asked first — write `netease, lrclib` to prefer NetEase. Known ids: `lrcmux`, `lrclib`, `netease`. An id left out keeps its default place at the end, so a partial list never drops a provider. |
| `player_allowlist` | `string` | *(empty)* | Comma-separated identity/bus-name substrings; when set, only matching players are shown (e.g. `spotify, mpd`). |
| `player_blocklist` | `string` | *(empty)* | Comma-separated substrings of players to exclude (e.g. `firefox` to ignore a browser's MPRIS). |
| `pause_marker` | `bool` | `true` | Replace the lyric line with a marker during long instrumental pauses (synced lyrics only). |
| `pause_marker_text` | `string` | `♪♪♪` | Marker text shown during instrumental pauses. |
| `pause_gap_ms` | `int` | `5000` | Gap between the line's sung end and the next line (ms, 500–60000) that counts as an instrumental pause. |
| `overlay_enabled` | `bool` | `off` | Draw the desktop overlay (full-screen, click-through) while a track with lyrics plays. |
| `overlay_lines` | `int` | `1` | Lines in the overlay: the current line plus following lines (1–3). |
| `overlay_anchor` | `select` | `bottom` | Where the overlay sits on screen: `bottom`, `center` or `top`. |
| `cover_background` | `bool` | `off` | Draw the album art dimmed behind the panel content and the desktop widget (fixed-size box). |

## IPC

```sh
noctalia msg panel-toggle tranzem/media-lyrics:panel
```

## Local development

Add the parent directory as a local Noctalia source:

```sh
noctalia msg plugins source add media-lyrics-dev path /path/to/media-lyrics-parent
noctalia msg plugins enable tranzem/media-lyrics
noctalia msg config-reload
```

## To Do

The authoritative, detailed list lives in
[docs/ROADMAP.md](../docs/ROADMAP.md). Open items right now:

- [ ] **Musixmatch / Spotify lyric sources** — the remaining network sources;
      both need API keys or OAuth tokens, so they can only ship as an opt-in
      "bring your own key" setting. Every no-auth source is already covered
      (NetEase 0.9.1, embedded MPRIS 0.9.2).
- [x] **Seek on progress-bar click** — **DONE in 0.9.7**: the bar is a real
      `ui.slider`, so click-to-jump and drag-to-scrub both work.
- [ ] **Album cover in a capsule shape** — **DROPPED** pending a rectangular
      cover: the cover is square, so `radius = COVER/2` yields a circle, not
      a capsule.

- [x] **The desktop widget follows its box** — **SOLVED in 1.3.0**: the Luau
      surface still has no size getter, but the widget editor stores
      `box_width` / `box_height` per instance in the host's `desktop_widgets`
      config and the widget reads it there. The layout pins to the box;
      auto-size boxes (0) keep the content-sized layout.
- [x] **A narrow box wraps the track title onto two lines** — **MITIGATED in
      1.3.0**: with a fixed box the height is pinned, so the wrap no longer
      resizes the widget. Auto-size mode still grows with the wrapped header
      (a label cannot be measured before layout).

Shipped work is recorded in [CHANGELOG.md](CHANGELOG.md) — variants picker
(0.9.4), clickable lines (0.8.5), panel size presets (0.8.7), widget gestures
and display settings (0.8.1 / 0.9.0), karaoke centering (0.9.6), desktop widget
and audio chip (0.9.8), `.lrc` export / desktop overlay / pause marker (1.2.0),
cover background / uncropped art / box-pinned widget (1.3.0).

## Notes

- **Where the cache lives.** With `use_cache` on, fetched lyrics are written to a
  `lyrics/` subfolder of the plugin data directory (`noctalia.pluginDataDir()`), one
  `.lrc` per artist and title. The folder is created on the first successful save.
  `local_lyrics_dir` is separate: that is the folder you fill yourself.

- The service polls MPRIS via `busctl` (150 ms cadence) and publishes a snapshot to `noctalia.state`; the panel animates from those publishes.
- Lyrics are fetched from public services with `curl` — lrcmux (word-timed)
  first, then LRCLIB, then NetEase Cloud Music; nothing is uploaded. Cache and
  local lyrics live under the plugin data directory and `local_lyrics_dir`.
- Spawned processes (all argv-form, no shell): `busctl` (MPRIS poll), `curl` (lrcmux + LRCLIB + NetEase lyric fetches, IPv4, 4 s timeout with a 2 s connect timeout), `sleep` (coreutils: a 0.35 s refresh delay after transport commands, and a 40 s watchdog that settles a hung lyric load with an error).
- Adapted from the Clavis shell media player text layer (karaoke render + LRCLIB provider), ported to pure Luau for Noctalia v5.
