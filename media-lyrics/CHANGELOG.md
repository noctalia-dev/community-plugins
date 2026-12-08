# Changelog

All notable changes to **Media Lyrics** are documented here.
The format follows [Keep a Changelog](https://keepachangelog.com/en/1.1.0/)
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

## [1.4.1] — 2026-12-08

### Fixed

- **No more spaces between CJK characters (#1755).** Word-timed sources split
  Chinese lyrics into single characters and the line was assembled with an
  unconditional `" "` between segments, so `我带着比` rendered as `我 带 着 比`
  in the panel, the desktop widget, the `show_lyric_line` chip and the saved
  `.lrc`. Adjacent segments are now joined without a space when either side of
  the boundary is CJK / full-width (the `charAdv >= 3 bytes` heuristic), and an
  explicit space from the source is never doubled. Latin lyrics are unchanged:
  `I wanna feel` keeps its inter-word spacing.

## [1.4.0] — 2026-12-03

### Fixed

- **Word-timed NetEase lyrics no longer fail on dense tracks (issue #1692).**
  Converting and parsing a word-timed `yrc` used to run inside the HTTP
  callback: `yrcToLrc`, the credit-line strip and `parseLrc` together measured
  24.7 ms against the host's 25 ms per-callback CPU budget, so a dense lyric
  killed the callback and the chain reported a bogus "Lyrics services
  unreachable (network error)". The text work now runs in its own callback
  (clean budget) and the three hot paths are 2-3x faster: byte-scan `trim`,
  one table lookup instead of 20 credit patterns per line, one `gmatch` pass
  per word row, a byte-level timestamp reader, and manual zero padding instead
  of two `string.format` calls per word. Measured on the reporter's track:
  24.7 ms -> 8.4 ms.
- **Fallback timeouts fit a slow link.** `curl -m 4 --connect-timeout 2`
  failed every fallback on a 240-340 ms RTT link, turning a recovered primary
  provider into "network error". Now `-m 8 --connect-timeout 5`, and the load
  watchdog follows (65 s).
- **Honest error text.** When a provider DID return lyric text that no
  candidate could use, the panel says so instead of blaming the network.
- **Wrong-recording matches are rejected.** LRCLIB search results must match
  the title, the artist and the duration (within 5 s); a same-name
  live/remix version used to win a score-0 tie and desync the track.
- **A sidecar `.lrc` is checked before it is read** (regular file, at most
  512 KiB), so a FIFO or a huge file at that path cannot hang the service.
- **`plugin_api` now declares 56, the level the code actually uses.** The
  "Save .lrc" toast passes `actions`/`onAction`, which arrived in Noctalia
  5.6.0; the manifest claimed 52, so on a 5.5.x host the button silently
  disappeared.
- **No more "read undeclared setting" log spam** from the desktop widget: the
  per-instance probe now only asks about keys this plugin declares.

### Added

- **Lyric previews in the variant picker.** Each candidate shows its first
  lines, so two versions of the same song are no longer identical rows.
- **Retry button** in the error state - one provider may be down while the
  next is fine, and the panel no longer leaves the user with nothing to do.
- **Lyrics are re-fetched after resume** when the previous lookup died with
  the network or was still loading.

## [1.3.0] — 2026-11-29

### Added

- **Cover background (opt-in).** With `cover_background` on, the album art fills
  the panel behind the interface, dimmed, with the lyrics and controls on top.
- **Uncropped album art.** Cover images render without cropping: non-square art
  is shown whole inside its frame (panel, mini panel, desktop widget, bar chip).
- **Desktop widget follows its box.** The widget reads its own box from the host
  config — there is no size API — and pins the layout to it: with a fixed size
  in the widget editor the height no longer jumps when the title wraps, the lyric
  row budget follows the box, and the cover background works there too.
  Auto-size mode keeps the content-sized layout.

### Changed

- **Plugin API level 52.** The cover background paints with the declarative
  compositing transforms of plugin API 52 (Noctalia 5.5.0 — the same release as
  the previous floor of 51, so no supported host drops out).

## [1.2.0] — 2026-11-28

### Added

- **Save the lyrics as a `.lrc` file.** "Save .lrc" in the panel footer writes the
  loaded lyrics to a `.lrc` file: `Track.lrc` next to the audio file for local
  tracks, `Artist - Title.lrc` in the local lyrics folder for streams. An existing
  file is never overwritten — the notification says so and offers **Show in folder**.
- **Desktop overlay (opt-in).** With `overlay_enabled` on, a full-screen
  click-through layer draws the current line with the karaoke word fill and up to
  two following lines (`overlay_lines`) at the bottom, centre or top of the screen
  (`overlay_anchor`) while a track plays. It hides on pause and stop and never
  takes the keyboard.
- **The shell's offline mode is respected.** With `offline_mode` on, the plugin stops
  asking the online providers (lrcmux / LRCLIB / NetEase) and works from the cache,
  the sidecar `.lrc`, the local folder and the embedded text only. The surfaces show
  "Offline" instead of "No lyrics found".
- **Pause marker (instrumental gaps).** After a line's sung end, a long gap to the
  next line shows a marker (`♪♪♪` by default) instead of a stale lyric. Settings:
  `pause_marker`, `pause_marker_text`, `pause_gap_ms`. Applies to the panel, the mini
  panel and the desktop widget.
- **Track-position ring in the mini panel** (`ui.ring`, plugin API 55). Shells
  without `ui.ring` keep the text-only layout.
- **Held keys repeat.** Holding `Left`/`Right` (offset) or `Up`/`Down` (cursor) steps
  continuously (400 ms delay, then 80 ms). The repeat clock runs off the media
  publish ticks AND frame ticks (verified live on niri and Umbriel).
  Forward-compatible with the native key
  repeat of plugin API 57 (`onKey`'s third `repeated` argument).

### Fixed

- **"No lyrics found" is no longer reported as "services unreachable".** One slow
  provider among honest misses (lrcmux times out at 4 s) used to flip the whole
  result to a scary network error. "Unreachable" now appears only when every
  provider fails at the transport level.
- **yt-music metadata.** When MPRIS folds "Artist - Title" into the title with an
  empty artist, the pair is split again (community-plugins#1510).
- **The bar chip's spectrum meter holds its peak.** Bars rise instantly and decay
  slowly, so a beat stays visible instead of vanishing on the next frame.


## [1.1.0] — 2026-11-23

### Added

- **The active line fills word by word (karaoke) in the panel.** The fill follows the
  real word onsets on word-timed lyrics and sweeps evenly on plain lines. Shells
  without `ui.fillLabel` keep the current line highlight.
- **A `.lrc` next to the audio file is picked up automatically.** For local files the
  sidecar is asked first — before the configured folder and the cache — so the folder
  layout everyone already uses just works.
- **The position moves smoothly.** The progress bar and the karaoke fill glide instead
  of stepping on the 150 ms polling grid.
- **The lyrics list follows the song** — it scrolls to the active line on its own.
- **Per-track timing offset.** `-`/`+` (100 ms) and `reset` live in the footer
  (bottom-right). The footer shows the current effective offset in ms (for example
  `Offset +300 ms`) and a hover tooltip explains the block. The override is stored
  in `offsets.json` and survives a plugin restart. `reset` restores the global
  `offset_ms`. Keyboard: `Right` = +100 ms, `Left` = -100 ms, `Tab` = reset.
  A `+` value shows lines earlier, a `-` value later.

### Changed

- **The active player comes from the shell itself** (`noctalia.mediaPlayer()`) instead
  of polling `busctl` twice a second: less CPU, less D-Bus traffic, easier on the
  battery. Shells without the API keep the poll.
- Background polling pauses while the system is suspended.
- The bar widget no longer lights up entirely on hover.
- **One playback position for every surface.** The panel, mini panel, bar chip and
  desktop widget all project from the service snapshot's `posAtMs`.
- **Lyric rows no longer show a "Seek to" tooltip.** Click-to-seek and hover
  highlight are unchanged. The offset block keeps its own hover tooltip.
- **Manifest targets plugin API 51** with `layer = "follow"` and
  `Left`/`Right`/`Tab` key capture declared.

### Fixed

- **Cyrillic weighs about half an em per glyph instead of a full em.** `charAdv` now
  returns 1.0 only for CJK/emoji (3+ byte sequences) and ~0.58 for other non-ASCII,
  so Russian lyrics stop being truncated roughly twice too early.
- **«Loading lyrics...» no longer sticks.** The 40 s watchdog now arms at every
  point `lyricsStatus` becomes `loading`, and MPRIS metadata drift (title suffix /
  length fill-in) is treated as the same track via `lyrics_lib.sameClaim`.
  - **The bar widget no longer splits the title mid-word.** Width is measured with the
  real per-glyph advance table (shared via lyrics_lib) instead of a flat 0.62 em
  estimate, and the title label carries a maxWidth with a small slop. Single line,
  smart truncation with ellipsis, never a wrap.
- **The panel no longer freezes on one track.** A lost async poll — a burst of track
  flips could exhaust the host's spawn slots — used to freeze the metadata, lyrics and
  cover on the walked-past track while the clock kept running past its end. The poll
  now re-arms itself after 5 s, and a late lyrics callback from an older track can no
  longer glue the panel to that track.
- **Cover fallback no longer renders as an empty square.** The fallback box used to
  carry a `disc` glyph as a child and an `align` prop, which the host does not
  support on `ui.box` (it dropped the child every tick and spam-logged `box`
  warnings). The fallback is now a centered `ui.column` container, so the disc glyph
  shows again and the log stays clean. Applied to panel, panel-mini and desktop entries.

- **Album names with line breaks no longer split the header into stray rows.**
  The album text is collapsed to one line when the header is drawn, so an album
  like `A\nlive` cannot push the artist onto a second row.
- **A player that leaves `xesam:artist` empty no longer loses its lyrics.** Some players
  `xesam:title` as `Title - Artist`; the title is now split on the last ` - ` when the
  artist is empty, so the track identifies correctly. Fixes the case reported against
  yt-music in community-plugins#1510.
- **The render path no longer burns the host's CPU budget on long lyrics.** Wrapping a
  lyric line is memoised by text + font size + panel size (and width, for the desktop
  widget), so the position tick only recomputes fill progress; it no longer re-wraps
  every line each tick. Fixes the frozen widget / dropped frames seen with 200+ line
  tracks (regression inherited from 1.0.x).
- **Large cached lyrics no longer kill the service callback.**
  `isPlaceholderLyrics` returns early on payloads over 4 KB instead of running
  expensive full-string sanitise passes inside the host's 25 ms CPU budget; a killed
  callback used to leave "Loading lyrics..." stuck until the watchdog.
- **Faster, shorter network failures.** `curl` uses `-m 4 --connect-timeout 2`;
  two transport failures settle the load with an error instead of walking the
  whole provider chain. The error text is provider-neutral: "Lyrics services
  unreachable (network error)".

## [1.0.2] — 2026-11-17

### Fixed

- **The panel no longer hangs on "Loading lyrics...".** An `.lrc` with hundreds of
  lines sharing one timestamp could exhaust the host's script-callback CPU budget
  mid-parse: the loader died and the loading state never settled. The parse is
  linearithmic now, and a load that still fails to finish settles with an error
  after 45 s instead of hanging until the track changes.
- **An unusable local `.lrc` no longer blocks the lookup chain.** A broken file in
  the local lyrics folder is skipped and the other sources are asked.
- **`plugin_api` is declared as 43** — the colour roles need Noctalia 5.4.0.

## [1.0.1] — 2026-11-10

### Added

- **Word timings for the word-by-word highlight.** `lrcmux` joins the source list
  and NetEase answers with its word-timed variant — the highlight follows the
  real word onsets. `source_order` accepts `lrcmux`, `lrclib`, `netease`.
- Lyrics cached without word timings gain them on their next play: the text
  stays as it is, only the timings are added.

### Fixed

- **The word-by-word highlight no longer lags behind the singing.**

## [1.0.0] — 2026-11-10

The highlight now sweeps the current line **word by word**, the desktop widget is
configurable, and a run of display bugs is fixed.

### Added

- **Word-by-word karaoke.** When the lyrics carry word timestamps (enhanced LRC), the
  highlight moves one word at a time in time with the recording. Without them the sweep
  is even across the line. Long lines wrap and the sweep follows each wrapped row. The
  `<mm:ss.xx>` markers used to show up as literal text — they are stripped now.
- **`word_sweep`** (desktop widget, on by default) — turn the word-by-word progression
  off: the whole current line is highlighted at once and the highlight steps line by
  line.
- **Desktop widget settings** aligned with the official lyrics widget: `font_size`,
  `color`, `active_color`, `shadow`, `hide_when_no_media`, `hide_when_idle`; `width`
  now spans 160–4000 px and `lines` goes up to 15.
- **`source_order`** — which online provider is asked first. Default `lrclib, netease`;
  write `netease, lrclib` to prefer NetEase. An id left out of the list keeps its
  default place at the end, so a partial list never drops a provider. A plain (untimed)
  hit is still kept as a fallback and used only when nothing synced turns up.

### Fixed

- **The lyrics cache never wrote anything.** Cached lyrics are saved again and work
  offline.
- **Two Background toggles for one card.** One toggle now controls the widget
  background — the one in the desktop-widget editor, with its colour, opacity, radius
  and padding controls.
- **Empty side fields when settings changed.** The widget now hugs its content at any
  `width` and `lines` value — no empty margins around the text.

### Changed

- **`plugin_api` is declared as 32.** Tooltips need this level; on older shells they are
  simply not shown.
- **Colour roles follow Noctalia 5.4.0**, which retired `surface_variant` and `outline`:
  they are now `surface_container` and `outline_variant`. The colours are the same.

## [0.9.8] — 2026-10-13

A **desktop widget** — the now-playing view as a tile pinned to the desktop and shown on
the lockscreen, independent of any panel — an **audio-reactive bar chip**, and tooltips.

### Added

- **Desktop widget** (`[[desktop_widget]] id = "desktop"`) — the same now-playing /
  lyrics view as a background layer-shell tile: album cover, title, artist, the lyric
  window and the transport controls, pinned to the desktop and visible on the lockscreen.
  A *persistent* panel still disappears once no panel surface is up; a desktop widget
  does not, which is what "pin it to the desktop" actually needed. Long lyric lines wrap
  inside the tile, the lyric band keeps a constant height whatever the track does, and
  the tile is borderless by default, like the built-in desktop widgets. Settings:
  `lines`, `width`, `height`, `padding`, `background`, `show_artist`, `show_cover`.
  Available at `plugin_api 20`, so no API bump was needed.
- **Audio-reactive chip** — the bar-widget settings `audio_spectrum` and
  `audio_spectrum_bands` make the chip draw a live band meter fed by the host from the
  PipeWire monitor. Off by default; 1–64 bands, the bars thinning to 1 px above 16 so a
  high count still fits in the chip.
- **Tooltips** on the transport controls and on the lyric rows, where a row shows the
  timestamp it seeks to.
- **A written report** of the Noctalia 5.2 capability work — `docs/reports/noctalia-52-report.html` —
  with the measurements, diagrams and screenshots behind the desktop widget, the chip and
  the tooltips, and what the host does and does not allow.

### Changed

- **`lines` on the desktop widget is a minimum, not a cap.** The band reserves the worst
  case for that many rows and fills whatever is left with more lyrics, so a track whose
  lines do not wrap shows more of them instead of leaving a gap above the transport.

## [0.9.7] — 2026-10-02

A seekable progress bar, a pinned mini panel, and two display fixes: the seek
no longer freezes after a rewind, and the lyric block no longer runs onto the
bottom edge of the panel.

### Added

- **Seekable progress bar** — the progress line under the artwork is now a real
  `ui.slider` (the same control the shell's own control-center media tab uses),
  so you can click anywhere on it to jump and drag to scrub. It spans the full
  inner width and reuses the existing `seekTo` transport, so lyric-line clicks
  and the keyboard cursor keep working through the same path. Replaces the
  display-only `ui.progress`: the host hands a plugin no click coordinates, and
  `ui.progress` takes no input, so a slider is the only canonical way to make
  the bar seekable. Thanks to @klntsky, whose seek-bar contribution pointed at
  the same missing capability.
- **Mini panel is now pinned** — `panel-mini` declares `persistent = true`, so
  the always-on karaoke chip survives opening another panel (the control centre,
  the launcher, …). Previously a normal panel was dismissed the moment any other
  panel opened, which made the "pin to desktop" placement unusable.

### Changed

- **Visible lyric lines: 9 / 12 / 16** (compact / medium / large) — down from
  10 / 14 / 16. The row budget is no longer a hardcoded count but is derived from
  the measured lyrics area and the real row pitch (29 px), so it can never
  overshoot the panel. Medium drops from 14 to 12 rows; the area simply does not
  fit 14.

### Fixed

- **The progress bar froze after a rewind** — after seeking (by dragging the bar
  or by clicking a lyric line) the bar could stay pinned to the target for the
  rest of the track. The pending-target hold tested "the player has NOT arrived
  yet?" first, so once playback ran *past* the target that condition became true
  again and the bar kept drawing the target; the branch that was supposed to
  release it also required the age timeout at the same instant, so it never ran.
  The hold now clears as soon as the player reaches the target (and still times
  out after 15 s if the seek is refused), and all three seek routes go through
  one entry point.

- **The last lyric line climbed onto the panel's bottom edge** — both the row
  budget and the empty slot heights were computed from a stale `fs × 1.25`
  estimate (27 px) while a rendered row measures 29 px, so a full block overshot
  the lyrics area by ~50 px and clipped. Every row height now comes from one
  measured pitch constant, and the countdown slot box uses it too.

## [0.9.6] — 2026-10-02

A layout pass over the header, lyric wrapping and the mini panel, plus the
karaoke centering feature and the lyrics-offset repair.

### Added

- **Karaoke centering + 3-2-1 countdown** - the active lyric line is pinned to
  the vertical centre of the lyrics area and the window is symmetric around it
  (the cursor while the user scrolls, otherwise the playing line): the first
  line starts centred on load, the anchor stays on the centre line through the
  track, and the last line returns to the centre at the end instead of sticking
  to the bottom edge. A 3-2-1 countdown is drawn in the free space above the
  centred first line, shown only in the last three seconds before it starts
  (never from the top of the track); a track whose first line begins within
  three seconds just starts at its real digit. Nothing is highlighted before
  the first line starts. Compact / medium / large only - panel-mini untouched.

### Fixed

- **Lyrics offset setting was inert and sign-inverted** - declared without
  min/max the host fell back to a 0..100 slider (a tenth of a second, no
  negative values), and `parseLrc` ADDED the offset while the description
  promises "positive shows lines earlier". Now `min = -2000` / `max = 2000`
  and the offset is SUBTRACTED, so positive shows lines earlier and negative
  later, matching the label.

- **Header: title now fills the whole slot width** - the marquee window was
  measured with a flat 0.72 em/char estimate, which over-runs mixed-case titles
  by ~30%, and the capacity also subtracted 26 px of button inner padding that
  `ui.label` does not have. A title therefore stopped ~90 px short of the
  transport block (only 132 px of a 224 px slot used). The window now uses the
  same measured per-glyph advance table as the lyric wrapper.
- **Header: uniform gaps and one cover size** - the info column was a fixed
  slot with a `flexGrow` spring beside it, so a truncated title sat next to
  ~127 px of dead space; gaps differed per preset (8/12/14) and compact ran a
  36 px cover while medium/large ran 50/56. The gaps are now a uniform 12 px and
  the cover is 50 px in every preset. The title/artist lines render as
  `ui.label` with `textAlign = "start"` (a stretched button centred its caption;
  `contentAlign` had no effect in a panel).
- **Lyric wrapping uses the real preset width and font metrics** - the compact
  panel wrapped long lines early: `LYR_WIDTH` was ~36 px under the measured
  surface width and the glyph table came from the fallback font, not Noto Sans
  (the actual UI font), overestimating mixed text by 5-6%. Widths are now
  440 / 520 / 640 and the advances are read from the font file, with the
  measured bold/medium bumps (1.062 / 1.023).
- **Wrap safety gutter** - a line whose advance width landed exactly on the
  content width rendered its last glyph flush against the panel border. The wrap
  budget now keeps a 24 px gutter (`WRAP_GUTTER`), so a flush-fitting line
  breaks where it should.
- **Mini panel** - a long lyric line ran past the panel edge (the label had no
  width bound); it now carries an explicit `maxWidth` so the host soft-wraps
  into the reserved second row, plus a 12 px gutter so the last glyph is not
  flush, and uniform margins (the root row added 8 px on top of the ~13 px host
  inset, so the text column now adds no padding of its own).
- **Hover highlight no longer lingers** - the background tint stayed behind
  after the pointer left a row. The hover cue is now a text colour/opacity
  shift only, which clears reliably and matches the active-line treatment.

## [0.9.5] — 2026-10-01

### Fixed

- **Album art from online players (Spotify, web players) now renders** — the
  MPRIS `art_url` may be an HTTP(S) URL rather than a local file, and
  `ui.image` renders local files only, so the panel drew an empty cover box.
  Remote artwork is now fetched into the plugin data directory (alternating
  `cover-0` / `cover-1` slots to dodge a stale read, memoised per URL, with an
  in-flight guard so a track change cancels a pending download). Local
  `file://` artwork is unaffected. Fixes #705.

## [0.9.4] — 2026-09-09

### Fixed

- **panel-mini: the cover no longer shifts down when the lyric line wraps** —
  the mini panel reserved no vertical space for the second lyric sub-line, so
  a wrapping line grew the info column and the root row's vertical centering
  moved the cover between renders. The lyric row now holds a fixed
  two-sub-line height, keeping the whole band layout constant.

### Added

- **Lyrics variants picker (switch on the fly)** — the header "list" button is
  now always visible while a track is loaded (previously it only appeared when
  the automatic chain ended with several tied LRCLIB search candidates, i.e.
  never for tracks whose lyrics loaded normally). Clicking it asks the service
  to fetch the full LRCLIB search result list on demand (`openLyricChoices`);
  the currently playing lyrics are never interrupted while the list loads.
  The selector shows a "Default (provider)" row — restoring the automatic
  chain result — plus deduplicated candidates (title — artist (album)), with
  the active variant marked. The list is kept in the snapshot after a pick,
  so variants can be switched again at any time without re-fetching. Picking
  a variant applies it through the same accept/cache path as the chain and
  survives the 150 ms poll (same track-key claim).
- Also accepts the fixed status contract: a `choose` snapshot with lyrics
  loaded (picker closed or a picked variant live) renders the karaoke/plain
  lyrics and the footer provider label instead of a false "No lyrics found".

### Fixed

- **`chooseLyrics` request crashed in the host** — the handler called
  `acceptAndCache`, a closure private to `loadLyricsForTrack` (nil at module
  scope), so applying a picked candidate would error. Variant application now
  uses the file-level `acceptLyrics` + `cacheLyrics` with the current track key.
- The bar-widget "current lyric line" chip now keeps working while the variant
  picker is open (`lyricsStatus == "choose"` with live lyrics is accepted).

## [0.9.3] — 2026-09-06

### Changed

- **plugin_api 24 → 30** — the plugin now declares the full Noctalia 5.0.1
  plugin API (context menus, graph pointer tracking, panel layer). Requires
  Noctalia 5.0.1+.
- **Lyrics panel floats above fullscreen content** — all three panel presets
  (`panel`, `panel-compact`, `panel-large`) declare `layer = "overlay"`, so
  the lyrics window stays visible over fullscreen video (karaoke over a
  film/YouTube). A per-entry **Layer** dropdown in Settings → Plugins can
  switch any preset back to `top` without editing the manifest.

## [0.9.2] — 2026-09-06

### Added

- **Current lyric line in the bar chip** — new widget setting
  `show_lyric_line` (off by default; widget settings popup, visible when the
  chip shows text). When on and synced lyrics are ready, the chip shows
  `Title · <current line>` instead of `Title - Artist`; the line steps with
  the playback position (snapshot polls every 150 ms) and long lines scroll
  with the existing marquee. Falls back to the artist line while lyrics are
  not ready or unsynced.
- **Embedded MPRIS lyrics (`xesam:asText`)** — a zero-network source: players
  that embed lyrics in their own `Metadata` (the Noctalia aggregator does not
  forward the field, so the service asks the player bus directly, once per
  track change) feed the chain at position 2:
  local `.lrc` → **embedded** → cache → LRCLIB exact → LRCLIB search →
  NetEase. Footer provider label: "Embedded". Placeholders are filtered like
  any other source. (Few players ship `xesam:asText` today; LRCLIB remains
  the workhorse.)

## [0.9.1] — 2026-09-05

### Added

- **NetEase Cloud Music fallback source** — when LRCLIB finds nothing (or a
  transport error occurs), the service queries NetEase's public
  cloudsearch/lyric endpoints (no API key; browser User-Agent + Referer only)
  and accepts the best-ranked candidate. Synced LRC wins over plain text;
  candidates are ranked by title/artist match plus a duration bonus against
  the playing track; NetEase LRC metadata lines (作词/作曲/Artist: …) are
  stripped before parsing. The chain is: local `.lrc` → cache → LRCLIB exact
  → LRCLIB search → NetEase fallback.
- **Instrumental / placeholder guard** — NetEase's placeholder "lyrics" for
  instrumentals and missing words (纯音乐/暂无歌词) are filtered both at fetch
  time and at cache-read time, so a cached placeholder cannot short-circuit
  the chain into a fake "no lyrics".

### Changed

- `service.lyrics-unreachable` copy: "LRCLIB unreachable" → "Lyrics services
  unreachable" (LRCLIB is no longer the only network source).

## [0.9.0] — 2026-09-03

### Added

- **Bar widget album cover** — the `now-playing` chip shows the artwork
  (squircle, ~0.62 em glyph budget for text, `noctalia.fileExists` guard with
  a state-glyph fallback when the art is missing; render deduped by a content
  key so the 150 ms service publishes never flicker the chip). Paused
  playback dims the chip like the built-in media widget.
- **Widget display settings** — the same knobs as the shell's built-in media
  widget, edited in the widget's own settings popup (middle click):
  `album_art_only`, `hide_album_art`, `hide_artist`, `artist_first`,
  `min_length`, `max_length`, `art_size`, `title_scroll` (none/always/on
  hover), `hide_when_no_media` (chip hides via `barWidget.setVisible`).
- **Gesture parity with the built-in media widget** — right click toggles
  play/pause, mouse back/forward and the wheel skip tracks (declared in
  `[widget.actions]` so they show up in the settings editor); middle click is
  left to the host default `settings-open-widget`. Vertical bars show the
  artwork only (like `media_widget.cpp`: `artOnly = isVertical`).

### Fixed

- **Chip stayed dimmed after resume** — the paused-dim `opacity` was sent as
  `nil` on resume, and the host reads a nil prop as "unchanged", leaving the
  0.65 dim applied forever. Opacity is now always an explicit number
  (`m.playing and 1 or 0.65`); verified live (play → pause → resume pixel
  luminance returns to baseline).
- Bar widget now shows the artist too (default `Title - Artist`), matching
  the built-in widget, instead of the title alone.

## [0.8.13] — 2026-09-02

### Fixed

- **Review-hardening round 2** (community review prep):
  - i18n coverage extended: widget title fallback, panel "Unknown artist",
    and the footer provider labels ("Local"/"Cache") now route through
    `noctalia.tr()` (keys: `common.*`, `provider.*`).
  - Network failures are no longer reported as "no lyrics found": a
    transport error (curl exit ≠ 0 and ≠ 22) surfaces
    `service.lyrics-unreachable` through the lyrics-error state, which the
    panel now reaches for the first time.
  - No nil children in the UI tree: the unsynced-list chevron was emitted
    as `cond and node or nil` inside a children array (the host logs
    "ui tree node is not a table"); children are now appended conditionally.
  - UTF-8-safe cuts: `wrapLyric` hard-slices and the bar-widget title
    truncation never split a multi-byte sequence (Cyrillic titles/lines).
  - Karaoke class (font size/weight) is precomputed once into arrays shared
    by the window budget and the render loop — they cannot drift apart.
  - README/docs: "14 visible lines" corrected to 10/14/16 per preset; the
    "Bilingual UI (en/ru)" claim softened to "translatable via Noctalia
    i18n" (no ru file ships by community rule); stale comments in
    plugin.toml/service.luau/panel.luau updated (150 ms poll, no "ring",
    no "zero external tools").

## [0.8.12] — 2026-09-02

### Fixed

- **README Plugin section documents every panel entry** — the Plugin table
  now lists `panel`, `panel-compact` and `panel-large` (the size presets
  added in 0.8.7); the community `validate` CI requires each panel entry id
  to appear in the README.

## [0.8.11] — 2026-09-02

### Fixed

- **Long lyric lines no longer spill past the panel edge** (reported live on
  the compact preset): a `ui.label` wider than the panel is clipped at the
  surface edge, cutting 47+ char lines mid-word. The host does not auto-wrap,
  so long lines are now soft-wrapped into balanced sub-lines via `\n`
  (verified that `ui.label` renders `\n`). The wrap budget uses a glyph
  advance factor of ~0.62 em measured live at scale 1.5 (bold 0.66) and
  per-preset content widths (compact 404 / medium 484 / large 604).
- **Karaoke window now fits a vertical sub-line budget** — the visible
  window shrinks when wrapped lines would push the active line below the
  panel edge (previously the fixed 10/14/16-row window could clip the
  bottom rows once lines wrapped).

## [0.8.10] — 2026-09-02

### Fixed

- **Community review compliance** (noctalia-dev/community-plugins #592):
  - `curl` now declared in `dependencies` and the README Requirements —
    the service spawns it for LRCLIB fetches (`-sSf -m 8 -4`, argv-only, no
    shell). `sleep` (coreutils) documented in the README Notes.
  - Plugin description no longer claims "no external dependencies" — it
    states the real runtime needs (`busctl` + `curl`).
  - Panel chrome is fully routed through `noctalia.tr()` with keys in
    `translations/en.json` ("Loading lyrics…", "Lyrics error: ", "No lyrics
    found", "No media player", "(no title)", "NOW PLAYING", "Reload lyrics",
    "synced"/"unsynced") — other locales can now be provided via Noctalia
    Translate instead of rendering hardcoded English.
  - Thumbnail regenerated with the official thumbnail generator
    (assets.noctalia.dev, 960×540 WebP).

## [0.8.9] — 2026-09-01

### Fixed

- **Compact panel: layout fix actually wired up** — `panelLayout()` was
  defined but never used in `buildInfoRow`; the header still rendered with
  the fixed 520px metrics and the transport block stayed clipped at 440px.
  `buildInfoRow` now applies the preset layout (cover size, gap, text width,
  transport button sizes, no-player row height).

## [0.8.8] — 2026-09-01

### Fixed

- **Compact panel: transport block clipped** — the header (cover + title +
  transport + time) overflowed 440px. `panelLayout()` now scales cover size,
  text column width and transport button sizes per preset (compact 36/168/14,
  medium 50/286/18, large 56/370/20); the disc placeholder glyph scales too.
- **Per-preset placement/position settings removed** — only the medium
  `panel` declares `placement`/`position`; compact and large inherit the
  default so the settings UI shows one placement/position block, not three.

## [0.8.7] — 2026-09-01

### Added

- **Panel size presets** — `panel_size` setting (compact 440 / medium 520 /
  large 640) selects which panel preset the bar widget and control-center
  tile open. Three `[[panel]]` entries share one `panel.luau`; the visible
  lyric lines scale with the preset (10 / 14 / 16). Medium keeps the
  historical `panel` id for IPC compatibility.

## [0.8.5] — 2026-09-01

### Added

- **Clickable lyric lines** — click a synced line to seek the player to that
  timestamp. Lines without a timestamp (plain lyrics) are not clickable.
  Implemented as a `ui.row` click target wrapping the label — `ui.label`
  takes no `onClick` and `ui.button` ignores `color`/`fontWeight` (would
  break the karaoke gradient).
- **Manual lyric scroll + line selection** — Up/Down step the lyric cursor
  (highlighted with a chevron marker), Return/Space seek to the cursor line.
  Works for synced AND plain lyrics (plain: highlight only, no seek).
  Before the first timestamp the window starts at line 1 (was frozen).
  `keyboard_focus = "exclusive"` so the panel receives keys; the host's chord
  validator accepts only basic names (PageUp/PageDown/Home/End are rejected
  and would drop the plugin from the store).
- `onScroll` declared on the panel (the host documents it as bar-widget-only;
  if a future build delivers wheel events, scrolling steps the cursor).

### Fixed

- **Seek used the wrong D-Bus method** — `SeekActive` is RELATIVE (MPRIS
  Seek): seeking to a line jumped by the timestamp instead of to it. Now uses
  `SetPositionActive` (ABSOLUTE, verified live: 2:00 lands at 2:00).
- **`busctlCall` dropped the D-Bus signature** — typed arguments were passed
  without their type (`SetPositionActive 90000000` instead of
  `SetPositionActive x 90000000`), so busctl failed with «Too few parameters
  for signature» and seek/shuffle/loop silently did nothing. Now the type is
  passed for every argument (`b`, `s`, `x`).
- **Bar widget mixed render() and setGlyph/setText** — the host warns that
  setGlyph/setText have no visible effect once a render() tree is active;
  the empty state now renders a disc glyph tree too.

## [0.8.3] — 2026-09-01

### Changed

- `dependencies = ["busctl"]` declared in the manifest (community-plugins
  review rule: every shelled-out command must be declared).
- `description` fixed — «ring progress» was removed in v0.8.0 (replaced by
  the header progress bar); catalog copy now reads «progress bar» (111/120).

### Removed

- `translations/ru.json` — community rule is en.json only; other locales are
  handled via Noctalia Translate.
- ROADMAP link from the plugin README (roadmap lives outside the plugin
  directory in the community-plugins layout).

## [0.8.1] — 2026-09-01

### Changed

- Bar widget honors the instance's `Color` / `Icon Color` settings: explicit
  color roles removed from the `barWidget.render()` tree (they silently
  ignored the user's per-widget color configuration; the host colors the
  built-in glyph/text row, which the empty state already used).
- `[widget.actions] middle = "none"` declared in the manifest — the host
  default (`settings-open-widget`) swallowed `onMiddleClick`, so middle-click
  play/pause never fired out of the box.

### Removed

- Custom URL from the planned additional lyric sources (contradicts the
  install-and-use philosophy).

## [0.8.0] — 2026-09-01

### Added

- Marquee (scrolling) titles for long track/artist names: 2 s static hold,
  then slow scroll; per-slice button keys prevent glyph overlap.
- Per-font-size marquee capacity and speed (`vwUnits(fs)`, `MARQUEE_SPEED/fs`).
- `singleLine` sanitizer for MPRIS metadata containing embedded newlines.
- Progress bar between header and lyrics (replaces the old separator).
- Localization: English + Russian UI strings.
- Screenshots, thumbnail, docs (`ROADMAP.md`), MIT license — publication-ready.

### Changed

- Visible lyric lines: 11 → 14 (carousel window).
- Lyric timing: marquee clock driven by `watch("media")` publishes
  (the host never calls panel `update()`); service publish cadence 500 → 150 ms
  for smooth animation.
- Title/artist pinned flush-left via ghost buttons with `contentAlign="start"`
  (host ignores `textAlign` on labels).
- Lyric source fallback: LRCLIB `/api/get` → `/api/search` → local `.lrc` → cache.

### Fixed

- Lyric lines wrapping and letter overlap (newline sanitizer, integer
  button heights, per-slice keys).
- Marquee not starting (host tick probe: `update()` never called on panels).
- Titles/artists drifting to center or clipping on long names.
- Progress ring under the cover removed; progress bar layout stable.

### Removed

- Shuffle/repeat randomness, progress seek buckets, cover progress ring
  (replaced by the header progress bar).
