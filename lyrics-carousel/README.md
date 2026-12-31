# Lyrics Carousel

Synced lyrics in a floating kitty window, or as a desktop widget on the
wallpaper, in the spirit of `cava`, `lavat` or `unimatrix`.

## Install

Install **Lyrics Carousel** from Noctalia's plugin catalog: open
**Settings → Plugins**, find *Lyrics Carousel* and enable it.

To try the development snapshot before a release reaches the catalog, add the
author's source instead:

```sh
noctalia msg plugins source add dev git https://github.com/F4M1N3C/noctalia-plugins
noctalia msg plugins enable faminec/lyrics-carousel
```

Then add the **Lyrics Carousel** bar widget from Noctalia's widget picker. Left
clicking it opens the panel (attached to the widget), which holds every setting of
the plugin; right clicking opens the lyrics window directly.

## Plugin

| Field | Value |
| --- | --- |
| ID | `faminec/lyrics-carousel` |
| Entries | Bar widget: `widget`; panel: `panel`; desktop widget: `desktop`; service: `service` |

## Requirements

Requirements for the floating window are **Hyprland 0.57 or newer**: the lyrics window is
opened with the Hyprland Lua API (`hl.dsp.exec_cmd`) and its geometry is applied
with `hl.dsp.window.*`. On niri, Sway, MangoWC and labwc the window still opens
and draws, but the compositor places it, the pin setting has no effect and manual
resizes are not remembered (see [Compositor support](#compositor-support)).

The **desktop widget** needs none of that: only `python3` with Pillow and
`playerctl` (the lyrics come from the same renderer, streamed into Noctalia's
pixel stream protocol). The desktop widget uses `ui.pixelStream`, so the plugin
needs a Noctalia with plugin API level 40 or newer.

The following executables must be installed and available on `PATH`:

| Executable | Package | What it is used for |
| --- | --- | --- |
| `kitty` | `kitty` | The terminal the lyrics window runs in, and the graphics protocol the image renderer draws with. |
| `hyprland` | `hyprland` | The compositor, for window placement. Optional: elsewhere the window opens unmanaged. |
| `hyprctl` | `hyprland` | Lists, moves, resizes, focuses and pins the lyrics window on Hyprland only. Never called on another compositor. |
| `playerctl` | `playerctl` | Reads the active MPRIS player so the plugin knows what is playing. |
| `python3` | `python` | Runs the carousel script (`bin/lyrics-carousel`, also as the desktop widget companion), the settings helper (`bin/set-setting.py`), the PID signal helper (`bin/window-control.py`) and the desktop background helper (`bin/desktop-background.py`). |
| `fc-match` | `fontconfig` | Resolves the configured font family to a file for Pillow (image mode accepts any installed font). |
| `sleep` | `coreutils` | Short delay between stopping the old window and creating the new one. |

`python3` needs Pillow (`python-pillow`) for the image renderer. The plugin never
installs anything: every dependency has to be there before the plugin is enabled.

Pressing and holding a size stepper repeats the step. The panel learns the press and
release from `/dev/input` with `bin/hold-repeat.py` (read-only, no root: the user has
to be in the `input` group). Where that is not possible, the helper exits and the
steppers keep their normal click-by-click behavior.

The lyrics themselves come from the Noctalia Lyrics plugin's source adapter
(`lyric_sources.py`), so the same providers and the same configuration are reused:
LRCLIB, NetEase, SPlayer, QQ Music, Kugou and, with credentials, Spotify, Apple Music
or Musixmatch.

## Compositor support

| Compositor | Status | What works |
| --- | --- | --- |
| Hyprland 0.57+ | supported | floating window, anchor/custom position, size, pin, manual-resize memory |
| niri, Sway, MangoWC, labwc | degraded | kitty is launched directly (no `hyprctl`); the compositor places the window, and pin/manual-resize memory are off. Not exercised on a real non-Hyprland session. |

Detection uses `noctalia.compositor.name()` when the host exposes it and falls back
to `HYPRLAND_INSTANCE_SIGNATURE`. On a non-Hyprland session the plugin never runs
`hyprctl`: it launches kitty directly instead of dispatching a rule that would fail.
That path is exercised at the command level (direct kitty, no `hyprctl`); the Hyprland
path is verified on a live session.

## Usage

Add the `widget` bar icon: left click opens the settings panel attached to it, right
click opens the lyrics window directly. The panel holds every setting of the plugin.

The panel can also be opened directly:

```sh
noctalia msg panel-toggle faminec/lyrics-carousel:panel
```

### Desktop widget

Add the **Lyrics Carousel** desktop widget from Noctalia's desktop widget
editor (`noctalia msg desktop-widgets-edit`). The host owns its position and
size; the widget draws the same Pillow carousel as the floating window,
streamed frame by frame into a `ui.pixelStream` node with a transparent
background, so the wallpaper stays visible through it. The plugin also seeds
`background = false` on each new placement (once, so a card re-enabled in the
widget editor stays on), keeping the host's card off and showing only the
lyrics over the wallpaper. The card can be toggled later from the panel
(**Desktop widget background**) or with `b` in the lyrics window: both set
`background` on every Lyrics Carousel desktop placement (all together) through
`noctalia msg config-set`. Every display setting (font, colours, karaoke,
visible lines…) is the plugin's and is changed from the panel; the frame size
belongs to the widget itself (`width` and `height` in its desktop widget
settings, 900×520 by default). The widget uses the default arrow cursor and
does not react to clicks. It does not need kitty, Hyprland or `hyprctl`.

The widget entry starts a headless companion (`bin/lyrics-carousel --stream
<socket> --stream-width <w> --stream-height <h>`) and keeps it alive while the
widget exists; the companion exits on its own a few seconds after the widget
disconnects. Several sizes can be served at once (one companion per socket,
`desktop-<w>x<h>.sock` in the plugin data directory).

### Image rendering mode

The window is drawn as a transparent PNG the size of the window
(1200×880 px by default) using Pillow and the kitty graphics protocol,
so the desktop wallpaper stays visible through it. The active line is drawn
larger, the scroll is pixel-accurate and any font works. The trade-off
is that the text cannot be selected.

The text-only mode was removed in 2.4.0: it relied on Kitty's OSC 66 text
sizing protocol which cannot color individual characters within a scaled
block, so true per-character karaoke was impossible.

Since 2.7.0 the window is drawn at its native resolution (no upscaling) and
the whole plugin runs at 60 real frames per second: the frame deadline is
measured from the start of the frame, so a frame that takes 8 ms sleeps the
remaining 8.7 ms instead of a full interval on top of it.

The providers are queried in parallel and the first one to answer wins. The search
waits up to 15 seconds, so a slow provider is not thrown away; if nobody has answered
by then, the lookup is retried a minute later. The result is cached in
`~/.cache/lyrics-carousel`.

### Keyboard shortcuts

| Key | Action |
| --- | --- |
| `q` | Quit |
| `space` | Pause / resume |
| `d` | Reverse the scroll direction |
| `k` | Toggle the karaoke effect |
| `h` | Show / hide the header |
| `m` | Show / hide the active-line marker |
| `g` | Soft transition between lines on / off |
| `f` | Show / hide the footer (time and progress bar) |
| `t` | Keyboard hints on / off |
| `b` | Show / hide the desktop widget background card (all placements) |
| `c` | Cycle the accent colour |
| `=` | Increase the font size |
| `-` | Decrease the font size |
| `Shift` + `+` | Show more context lines above and below |
| `Shift` + `-` | Show fewer context lines above and below |
| `r` | Look the lyrics up again |

The hints row at the bottom wraps the full shortcut list so every key stays
visible, however narrow the window is. `d`, `k`, `h`, `m`, `g`, `f`, `t`, `c`
and the font size write their value to `settings.toml`, so the change survives a
restart and shows up in the settings page. Writing that file makes Noctalia reload
the configuration, so a panel that happened to be open at that moment is closed.
`b` writes the host `desktop_widgets.widget` setting instead, through
`noctalia msg config-set`, so the desktop widget card changes immediately.

## Settings

Everything is configured from the **panel** (the button on the bar widget), which is
where the user has it at hand. It keeps its own changes in a small overrides file and
pours them into `settings.toml` when it is closed, so the settings page and the panel
always end up showing the same values without the panel closing under the user's
fingers. The script re-reads the settings every 0.5 s, so changes apply live to a
window that is already open.

The plugin manifest (`plugin.toml`) only declares `glyph` at plugin level, the
bar icon: everything else is panel-only, except the desktop widget's own `width`
and `height` (scoped to that widget). Noctalia keeps the saved keys in
`settings.toml` even when the manifest does not declare them, and the panel reads
them back with `set-setting.py read` (so it shows the real values, not the
defaults), but `noctalia.getConfig` only answers the keys it knows. That is why
the ranges are declared in `lib/settings.luau` and applied both by the panel
(before writing) and by the script (when reading).

`glyph` is also the only setting left in **Settings → Plugins → Lyrics Carousel**:
it belongs to the bar widget, not to the lyrics window. The desktop widget entry
adds its own `width` and `height` under the widget's settings (where it is placed),
because each placement can want a different frame size; every other setting is
the one in the panel.

| Setting | Type | Default | Description |
| --- | --- | --- | --- |
| `font_family` | `string` | `Departure Mono` | Font used for the lyrics. |
| `font_size` | `int` | `22` | Size of the lyrics, in pixels. |
| `direction` | `select` | `down` | `down`: the lyrics come in from the top. `up`: from the bottom. |
| `marker` | `bool` | `false` | Shows a vector marker next to the active line. |
| `marker_style` | `int` | `0` | Marker shape: `0` chevron, `1` bullet, `2` bar, `3` note, `4` block, `5` arrow. The tiny button next to the marker switch rotates it and remembers the choice. |
| `karaoke` | `bool` | `true` | Lights the active line as it is sung, letter by letter. |
| `karaoke_brain` | `bool` | `true` | Intelligent karaoke control (global, persistent). When `karaoke` is on, the panel shows a brain button next to the Karaoke glow toggle: with it on (intelligent, like the `lyrics` plugin), karaoke uses per-word/per-character glow only for lines with precise word timing and highlights lines without usable word timing at once with no progressive glow. Turn it off to use the classic ("boring") progressive karaoke for all lines. |
| `footer` | `bool` | `false` | Elapsed time and a progress bar. |
| `hints` | `bool` | `false` | Keyboard hints at the bottom. |
| `header` | `bool` | `false` | Title, artist and status tags. |
| `header_pos` | `int` | `0` | Header alignment: `0` left, `1` centered, `2` right. The separator always spans the full width. |
| `spacing` | `int` | `2` | Space between the lines. |
| `ghost` | `bool` | `true` | Smooth ~0.9 s slide between lines. Off: the change is instant. |
| `offset_ms` | `int` | `0` | Offset to fine-tune the synchronisation. |
| `width` | `int` | `1200` | Window width. |
| `height` | `int` | `880` | Window height. |
| `anchor` | `select` | `center` | Window anchor: `center`, `top-left`, `bottom-right`… or `custom` (uses custom_x/custom_y). |
| `custom_x` | `int` | `100` | Custom horizontal position (only with anchor = custom). |
| `custom_y` | `int` | `100` | Custom vertical position (only with anchor = custom). |
| `accent` | `select` | `primary` | Colour of the active line: `primary` (follows the wallpaper), an ANSI colour or `custom`. |
| `custom_color` | `string` | `#e46767` | Hex colour used when `accent = custom`. |
| `active_scale` | `double` | `1.35` | Size multiplier of the line being sung. |
| `visible_above` | `int` | `6` | Lines visible above the active one. |
| `visible_below` | `int` | `6` | Lines visible below the active one. |
| `instrumental_marks` | `bool` | `true` | Show a row of notes during instrumental gaps, explicit empty LRC lines and tracks without lyrics. |
| `instrumental_icon` | `int` | `0` | Notes variant (`0`–`3`). The tiny button next to the instrumental switch rotates it. |
| `instrumental_text` | `string` | `""` | Custom row text (up to 24 characters, no line breaks) that replaces the notes when `instrumental_custom` is on. |
| `instrumental_custom` | `bool` | `false` | Use the saved custom text instead of the notes glyphs. |
| `silence_threshold` | `int` | `4` | A gap between timed lines longer than this (in seconds, `1`–`15`) counts as instrumental. |
| `pin` | `bool` | `false` | Keep the lyrics window always on top. It is the desired state: the window applies it (and re-applies it after a manual unpin). |
| `glyph` | `glyph` | `music` | Bar icon (only in the settings page). |
| `width` (desktop widget) | `int` | `900` | Frame width of the desktop widget, in its own desktop widget settings (separate from the window `width` above). |
| `height` (desktop widget) | `int` | `520` | Frame height of the desktop widget, in its own desktop widget settings. |

The position and the size are applied live to the running window, without recreating
it. The font family and the font size also apply live: the font cache is
invalidated on change, so there is no need to reopen the window.

## IPC

The panel is opened with:

```sh
noctalia msg panel-toggle faminec/lyrics-carousel:panel
```

All entries also accept messages, which is handy for keyboard shortcuts:

```sh
noctalia msg plugin faminec/lyrics-carousel:panel all launch
noctalia msg plugin faminec/lyrics-carousel:panel all toggle karaoke
noctalia msg plugin faminec/lyrics-carousel:panel all toggle karaoke_brain
noctalia msg plugin faminec/lyrics-carousel:panel all set font_size 26 int
noctalia msg plugin faminec/lyrics-carousel:panel all refresh

noctalia msg plugin faminec/lyrics-carousel:widget all launch
noctalia msg plugin faminec/lyrics-carousel:widget all toggle karaoke
noctalia msg plugin faminec/lyrics-carousel:widget all toggle karaoke_brain
noctalia msg plugin faminec/lyrics-carousel:widget all set font_size 26 int
noctalia msg plugin faminec/lyrics-carousel:widget all refresh

noctalia msg plugin faminec/lyrics-carousel:desktop all refresh
```

| Event | `panel` | `widget` | `desktop` |
| --- | --- | --- | --- |
| `launch` | Opens the lyrics window (starts the script). | Opens the lyrics window (starts the script). | — |
| `toggle <key>` | Flips a switch. | Flips a switch. | — |
| `set <key> <value> [type]` | Sets a setting. | Sets a setting. | — |
| `refresh` | Re-reads the settings and the track, and redraws the panel. | Redraws the bar icon. | Redraws the desktop widget and starts its companion again if it is missing. |

`toggle` only works with the switches — `marker`, `karaoke`, `karaoke_brain`, `footer`, `hints`,
`header`, `ghost`, `instrumental_marks`, `instrumental_custom` and `pin` — because flipping a
number makes no sense. The old alias `instrumental` still reaches `instrumental_marks`.

The value of `set` can also be written as `key=value`. Its type (`bool`, `int`,
`float` or `string`) is optional: without it, the type is deduced from the setting,
so `set karaoke true` stores a boolean and not the string `"true"`.

```sh
noctalia msg plugin faminec/lyrics-carousel:widget all set font_size 26 int
noctalia msg plugin faminec/lyrics-carousel:widget all set font_family="Departure Mono"
```

`set` and `toggle` write to the same overrides file the panel uses, so the window
picks the change up at once and the panel flushes it into `settings.toml` when it
closes. Open and close the panel once (or change the same value there) if the
settings page has to show it immediately.

The `service` entry is not meant to be driven by hand: it listens for the
`colors-changed` and `theme-applied` events and sends `SIGUSR2` to the running
window and desktop widget companions. See [Live colors](#live-colors).

## Live colors

The window and the desktop widget read their palette from the Kitty theme that
Noctalia generates, so a wallpaper or theme change recolors them in place: no
polling and no need to reopen anything.

Noctalia fires its global `colors_changed` hook only after the terminal templates
have been written, which is exactly when the new colors are on disk. Wire the hook
once by dropping a file in the user config directory (any `*.toml` under
`~/.config/noctalia/` joins the config stack):

```toml
# ~/.config/noctalia/lyrics-carousel-hooks.toml
[hooks]
colors_changed = "noctalia msg plugin faminec/lyrics-carousel:service all colors-changed"
```

The service forwards the event to every running surface, which reloads the
generated colors and invalidates its cached frame. If nothing is open the signal
helper is a no-op (the PID files are checked against `/proc` first), so leaving
the hook enabled costs nothing.

## Changelog

### 2.10.0

- **Desktop widget**: the carousel can be placed on the wallpaper like any other
  desktop widget (`desktop` entry). Its frames are the same Pillow renderer,
  streamed into a `ui.pixelStream` node over a companion (`bin/lyrics-carousel
  --stream`), with the wallpaper visible through the transparent background.
  The host's widget card is disabled by default for new placements, so only the
  lyrics are shown; a **Desktop widget background** toggle in the panel and the
  `b` shortcut change it for every placement. The desktop widget keeps the
  default arrow cursor instead of turning into a hand. The widget owns its
  position and its own `width`/`height`; the rest of the settings stay in the
  panel. It needs neither kitty nor Hyprland.
- `window-control.py` reaches the window and every desktop companion (`theme`,
  `reload`), stops the window with `stop` and the companions with
  `stop-desktop`.
- **The previous window is stopped by PID**: `lib/launch.luau` calls
  `window-control.py stop` instead of `pkill -f` on its class and title, so
  `pkill` is no longer a dependency.

### 2.9.0

- The lyrics window still opens outside Hyprland instead of failing: kitty is
  launched directly, without a `hyprctl dispatch` that cannot work. Pin and
  manual-resize memory stay Hyprland-only, and the README says so.

### 2.8.1

- **Uniform panel spacing**: optional rows no longer leave an empty
  placeholder, so the space before the keyboard hints matches every other row.
- **Instrumental text editor toggles**: a second right click on the custom text
  button closes the inline editor again.
- **Footer and hints no longer overlap**: the time bar moves above the keyboard
  hints block and the lyrics area is reduced so both can be shown together.
- **Visible context lines shortcut**: `Shift` + `+` and `Shift` + `-` change how
  many lines are shown above and below the active line. Font size now uses
  `=` and `-`.

### 2.8.0

- **Right click opens the window**: the bar widget opens the lyrics window with a
  right click and the panel with a left click. The launcher moved to
  `lib/launch.luau`, so the widget and the panel create the same window.
- **Live colours without polling**: a Noctalia `colors_changed` hook calls the
  `service` entry, which sends `SIGUSR2` to the running window; it reloads the
  generated Kitty theme and repaints at once. The blind 15 s reload is gone. See
  [Live colors](#live-colors).
- **Every shortcut is in the hints**: the hints row wraps the 13 implemented keys
  so all of them stay visible even in a narrow window, and the README table
  matches the real key map.
- **Marker styles and header position**: `marker_style` (six vector shapes, so the
  marker does not depend on the font) and `header_pos` (left, centered, right,
  with a full-width separator), with two tiny rotating buttons in the panel that
  remember the chosen value.
- **Always on top**: `pin` keeps the window pinned. It is a desired state, not an
  action: the window applies it with an explicit `hl.dsp.window.pin` action and
  retries for a few seconds if the window is still appearing.
- **Instrumental row**: a vector row of notes (no font glyphs, so it cannot
  turn into empty boxes) replaces the last lyric during instrumental gaps,
  explicit empty LRC lines and tracks without lyrics; the variant rotates and a
  custom text can replace the notes. `silence_threshold`
  sets what counts as a gap.
- **Press and hold the size steppers**: `bin/hold-repeat.py` reads the mouse
  buttons from `/dev/input` and repeats the step while the button is held.
  Without permission to read evdev the steppers keep their normal click.
- **Panel honours saved values**: the panel reads the stored `settings.toml`
  through `set-setting.py read`, so sliders and switches show what the window is
  using instead of the defaults.

### 2.7.1

- **The right lyrics, not the first with timing**: a NetEase lyrics that comes
  without any accented vowel nor `ñ` (e.g. `algn`, `petrleo`, `pases`, `Quin`)
  no longer wins over a correctly written one (LRCLIB) just because it carries
  per-character timing. Spanish/Portuguese/French lyrics are detected by
  vocabulary (at least 25 words and 8 distinct stop-words) and zero accented
  letters; a no-accent version neither replaces a correct one nor is cut
  early, and a correct one can still replace it even without per-word timing.
  English, which is also accent-free, is never marked.

### 2.7.0

- **The karaoke is the glow of the letter, not a shadow**: the blurred halo
  around the sung text is gone. What is left is the crisp fill of the sung
  part, with its edge fading into the unsung part instead of a hard cut. It
  also saves 3.2 ms per frame (two Gaussian blurs), which is what kept the
  carousel below 60 fps.
- **60 real fps**: the frame deadline is measured from the start of the frame
  (before: the whole interval was slept *after* the work, so the real cycle
  was `work + interval` → 36 fps). The log now reports real fps instead of
  the theoretical ones derived from the draw time alone.
- **Continuous letter size**: the font size is cached in quarter-pixels, so
  the line that grows no longer steps one whole pixel at a time.
- **Smoother scroll**: the slide uses a smootherstep curve (no acceleration
  at the ends), so the start and the brake of the transition are not felt.
- **No darkening jump**: with the karaoke on, the line that is about to
  become the active one arrives at the dim tone of the not-yet-sung letters
  instead of the bright accent, so the hand-off no longer darkens the line
  all at once.
- **The fill edge fades instead of cutting**: the sung part dissolves into
  the unsung part over the last column of the letter being sung, instead of
  ending in a straight wall of light. The outgoing line also keeps the
  opacity of its distance to the centre, so it does not lose it in one
  frame at the hand-off.
- **Native resolution**: the lyrics are drawn at the window's own size
  (1200×880 by default) with no upscaling.

### 2.6.0

- **Visualizer removed**: The audio visualizer (`cava` behind lyrics) has been removed. It never looked as smooth as standalone `cava` and added complexity without benefit. The plugin is now **image-only, 60 fps**.
- **60 fps native render**: The whole plugin runs at 60 fps (MOTION_FPS). Render happens at 1/3 resolution (400×273) with BILINEAR upscale → ~19 ms/draw (≈50 fps) with stable frame pacing. Superseded in 2.7.0: the lyrics are now drawn at the native resolution with a fixed-step frame deadline.
- **Persistent window size**: Manual resize is saved to `settings.toml` and restored on reopen. Moving the window (anchor buttons) preserves the configured size.
- **No lyrics translation**: `translate_lyrics` removed (was always `false` by default).
- **Cleaner panel**: Visualizer toggle, position/coverage controls, and translate option removed. Only relevant settings remain.
- **Dead code removed**: `visualizer.py`, `_draw_visualizer`, `visualizer_module`, `check_visualizer_*`, `_draw_visualizer` all gone. ~700 lines deleted.

### 2.5.0

- **Image only, for real**: the text rendering mode, the render-mode buttons and
  every text-mode helper are gone. The panel no longer offers a choice that the
  window cannot honour.
- **`cava` behind the lyrics**: the visualiser is no longer an option. `cava` runs
  with its own configuration and its bars fill the whole window as a background,
  at 30 fps in the steady state. If it fails, simulated bars keep the window alive.
- **Soft transition, simplified**: `ghost` now means a fixed ~0.9 s eased slide
  (60 fps while moving, capped at 80 % of the gap to the next line). With `ghost`
  off the change is instant. `animation_ms` is gone: `offset_ms` already covers
  timing corrections and the millisecond slider only made the scroll feel laggy.
- **Cleaner panel**: window language (automatic again), the cache button and
  `animation_ms` were removed. Keyboard hints are centred in the window.
- **Less dead weight**: removed the character equalizer, the text layout helpers
  and the unused terminal-width utilities.

### 2.4.0

- **Image-only mode**: text rendering mode removed. It relied on Kitty's OSC 66
  protocol which cannot color individual characters within a scaled block,
  making true per-character karaoke glow impossible. Image mode now provides
  the complete experience: pixel-perfect karaoke fill, true Gaussian blur glow,
  and any font at any scale.
- **Simpler codebase**: removed all OSC 66/kitty text scaling logic,
  `karaoke_cut`, `karaoke_amount` (text variant), `build_frame`,
  `_draw_text_frame`, `use_image`, and fallback logic.

### 2.3.0

- **Karaoke character-by-character fires at exact timestamp again**: the 1.0.0
  behavior is restored — with `active_scale = 1.0` (or no scale) each character
  lights up exactly when its timestamp arrives, no interpolation or rounding.
  With scaling the fill still advances on block boundaries so no gaps open.
- **Glow in image mode is true blur** (2.3.0): the sung text is blurred into a
  halo reaching several pixels beyond the letters, fading at the fill edge
  instead of a hard wall. The boundary between sung and unsung text is a
  gradient.
- **Word-level timing preference**: the first lyrics result appears immediately
  (usually LRCLIB, line-level). If another provider (NetEase, QQ Music) returns
  per-character timings, it upgrades live and the cache stores the word-level
  version. LRC enhanced tags `<mm:ss.xx>` are now parsed into per-character
  times. NetEase duration is omitted from the request to avoid strict filtering.
- **Background upgrade without disrupting playback**: when a cached line-level
  lyrics is shown, a background search for word-level timing runs once per
  song per week (`.noword` marker). The upgrade applies only if it truly
  improves quality; equal or worse results don't reposition the carousel.
- **Cache only stores the best quality**: `save_cache` now only writes when
  the new result has word-level timing or when it's the initial fetch
  (`upgrade=False`). This prevents a line-level result from overwriting
  a cached word-level one.

### 2.2.0

- The karaoke fill is pixel-smooth in both modes and follows the real timings: with
  per-character times (the ones the source adapters provide) a long syllable takes
  longer to light up, and within the character in progress the fill advances
  continuously instead of jumping from word to word. In image mode it no longer
  spreads the whole line duration across the characters, so the line keeps the
  rhythm of the song.
- The sung part really glows: the lit text is blurred into a halo that reaches
  several pixels beyond the letters (it used to be a one-pixel outline, which
  looked like glue), and the halo fades out at the edge of the fill instead of
  ending in a straight wall of light. The boundary between the lit and the unlit
  text is a gradient, so the light seems to travel along the line.
- The active line in text mode is split into blocks whose length is a multiple of
  the exact period of the scale (`s × n/d`): with 1.2 the blocks are 5 characters,
  which occupy whole cells, so the visible gaps every few characters are gone.
  The fill advances on those block boundaries, so no piece of text is ever split
  and no gap opens inside a word. When the active line is not scaled
  (`active_scale = 1.0`) there are no blocks: the fill changes character exactly
  at its timestamp, as in 1.0.0, so it stays glued to the voice.
- The scroll uses `animation_ms` as its real duration (it was half of it), never
  invades the following line (it fits in 80% of the gap), and both modes now ease
  with the same curve: the block dims while it moves and the movement feels the
  same in image and text mode.
- The equaliser is seven bars with a central envelope and a slow wave, and it stays
  symmetric when paused.
- The time bar is centred in the window: the row used to start two columns in and
  the remainder piled up on the right.
- `visible_above` / `visible_below` count screen lines, not list lines: with
  `direction = down` the future used to enter on the wrong side and the neighbours
  overlapped the active block.
- Emptying the lyrics cache from the panel now tells the open window to look the
  song up again (`SIGUSR1` sent to the PID the window leaves in
  `window.pid`, never by process name: SIGUSR1 kills by default), confirms
  with a notification and explains when it is actually needed. For a single song,
  `r` in the window is enough.
- The bar icon is no longer in the panel: it belongs to the bar widget and is
  changed in Settings → Plugins → Lyrics Carousel, the only setting left in the
  manifest. Everything else is panel-only, and the panel reads the saved values
  with `set-setting.py read` so it shows the real ones instead of the defaults.
- The panel and the script clamp with the same ranges (declared in
  `lib/settings.luau`, since the manifest no longer carries them).

### 2.1.0

- The panel is rebuilt around the settings that change the look of the window: one
  font dropdown (with the fonts kitty accepts and an option to type any other),
  the nine anchor positions of the window as a 3×3 grid with their names, the
  accent colours as a palette of chips, and the colour, the bar icon and the
  visualiser in their own sections. The custom colour only shows up when the
  accent is `custom`, and the visualiser is replaced by a note when the header
  is on.
- The active line is drawn at the right size in text mode: it uses kitty's text
  sizing protocol with the metadata that kitty understands (`s × n/d`), so the
  factor is applied instead of being drawn at 20% of its size, and the text is
  split into the blocks that kitty needs to keep the characters together.
- The window uses the real size of the terminal. It used to assume a minimum of
  30×12 cells, which made every row overflow and the lyrics break apart in
  windows with a large font.
- The panel now exposes every setting of the manifest: `spacing`, `animation_ms`,
  `offset_ms`, `custom_color` and `glyph` are no longer settings-page only.
- Numeric controls use sliders with the manifest ranges (`font_size`, `active_scale`,
  `visible_above`, `visible_below`) and clamp every value, including the ones received
  over IPC: a window can no longer be wider or taller than the screen.
- The panel opens `attached` to the widget, next to the click, instead of floating in
  the centre of the screen.
- The panel no longer redraws itself after it has been closed, reports a failed merge
  instead of losing the changes silently, and applies size changes received over IPC
  to the window that is already open.
- A track with an artist but no title no longer restarts the lyric search on every
  poll.
- Slow source adapters get 22 seconds instead of 3, so NetEase and QQ Music are not
  killed in the middle of an answer.
- Estimated times never overwrite real LRC times, and lines without a time no longer
  break the highlight order: they keep their place in the song instead of starting
  to sing six seconds in, and they never end up outside the song (including the
  lines before the first real timestamp or after the last one).
- Image mode is not re-armed by an unrelated settings reload after the script
  disables it for repeated failures: only an explicit change back to `image`
  turns it on again.
- The settings helper validates formats as well as ranges, so a malformed
  `glyph`, `custom_color` or an empty `font_family` cannot be written through
  any entry point, not just the panel and the widget IPC.
- The karaoke fill ends at the next real timestamp, not at the next line of the list
  (lines without a time are not timestamps and used to cut the fill short).
- A failed image renderer stays disabled instead of re-arming on every settings
  reload, and it can be switched on again on request.
- `[hh:mm:ss]`, three-digit minutes and up to six decimals are accepted in LRC files,
  text between angle brackets (`I <3 you`) is preserved, only the winning provider
  writes the cache, and the lyrics settings and adapter are found under
  `NOCTALIA_STATE_HOME` / `XDG_STATE_HOME`.
- The window is always clipped to the monitor, also when it is resized over IPC.
- The font family can be typed by hand (the manifest declares it as free text), and
  the bar icon and the custom colour are validated before they are saved — on every
  write path, including the IPC of the widget.
- The value ranges are read from the manifest even on Python versions without
  `tomllib`, so the clamping never disappears silently.

### 2.0.0

- The panel's switches really turn on and off: Noctalia hands the value over as the
  string `"true"`, which was never equal to `true`.
- The window position dropdown was one position off and saved the previous anchor;
  it now offers the ten anchors of the manifest.
- The width and height steppers no longer change the value when the mouse merely
  passes over them.
- `offset_ms` is applied to the scroll as well as to the highlight, so the line in
  the middle is the one that is being sung.
- The lyric lookup waits 15 seconds instead of 4 and no longer marks a song as
  "no lyrics" while a provider is still answering; an empty result is retried every
  minute.
- The sound visualiser keeps its own row instead of drawing over the lyrics.
- The texts of the window are in English and Spanish (`--lang`; `auto`, the default,
  follows the system language).
- `d` and `k` are saved in `settings.toml`, so they survive a restart.
- The settings, the overrides and the data directory follow `NOCTALIA_STATE_HOME`
  and `XDG_STATE_HOME`, like Noctalia itself.
- The window position is a dropdown in the settings page as well, and the panel can
  empty the cache of lyrics.

## Tests

```sh
python3 ~/.local/share/noctalia/plugins/lyrics-carousel/bin/selftest.py --verbose
lyrics-carousel --diagnostics
```

The self-test checks the installation assumptions: the helper is next to the
script, the data directory can be created, the overrides round-trip, the
external tools are available and — importantly — that the script finds its
sibling modules and the helper when it is launched through the symbolic link
in `~/.local/bin` (which is how the panel starts it). It also checks that
every `.luau` of the plugin compiles as it is (so a syntax error is never
mistaken for Luau-only syntax) and that the `d` and `k` shortcuts really
toggle the direction and the karaoke and save them in the `settings.toml`. It
also checks that the demo mode does not ask any lyrics provider for anything —
and that the script's debug log is actually being written, so that check is not
vacuous.

The self-test never touches the real state: it runs the script with a temporary
`HOME`, `XDG_STATE_HOME` and `XDG_CACHE_HOME`, so the settings file, the
overrides and the cache of lyrics are all written in a throwaway directory. The
overrides file can also be redirected on its own with the
`LYRICS_CAROUSEL_OVERRIDES` environment variable (the script and the helper both
honour it). That also avoids a race: the script writes asynchronously, so a write
could land after the test had finished and end up applied to the real
settings the next time the panel is closed.

`--diagnostics` prints the same information for the running script as JSON.

## Notes

### What it touches

- **Network:** LRCLIB (`https://lrclib.net/api/search`), NetEase
  (`https://music.163.com/api/search/get` and `https://music.163.com/api/song/lyric`)
  and the local SPlayer API (`http://127.0.0.1:25884` by default) are queried
  directly. Every other provider (SPlayer, QQ Music, Kugou, Spotify, Apple Music
  and Musixmatch) is reached through the source adapter of the Noctalia Lyrics
  plugin, `lyric_sources.py`, so the same providers and the same configuration are
  reused. The credentials of the optional providers are read from that plugin's
  configuration and are sent to those providers only. Nothing else leaves the
  machine.
- **Files written:** the lyrics cache and the debug log under
  `~/.cache/lyrics-carousel`, and the plugin data directory (`overrides.json`,
  `window.pid`, and for each desktop widget size its `desktop-<w>x<h>.sock`
  socket and `.sock.pid`). The settings are written to Noctalia's `settings.toml`.
- **Commands spawned:** `kitty` (the lyrics window, which runs
  `sh -lc python3 …`; launched through the Hyprland Lua API on Hyprland, directly
  on another compositor), `python3` (the carousel script — also as the headless
  desktop companion with `--stream` —, the settings helper, the source adapter,
  `window-control.py` for the theme and stop signals and `hold-repeat.py` for the
  press-and-hold steppers), `playerctl` (player metadata and play/pause),
  `hyprctl` (only on Hyprland: `clients -j` and `dispatch` for the geometry and
  the pin), `fc-match` (font resolution for Pillow) and `sleep` (the short delay
  before creating the new window).

### Limitations

- **Hyprland 0.57 or newer for full support.** The window is opened and placed
  with the Hyprland Lua API (`hl.dsp.exec_cmd`, `hl.dsp.window.*`), which does not
  exist in earlier versions. On another compositor the window opens without
  placement, pin or manual-resize memory; see [Compositor support](#compositor-support).
- The image mode has no text fallback: the lyrics cannot be selected with the
  mouse. Outside kitty (or without Pillow) the window reports the reason in
  `~/.cache/lyrics-carousel/debug.log` and exits instead of drawing something the
  user did not ask for.
- The window is opened with `hl.dsp.exec_cmd(...)` and the class
  `noctalia-lyrics-carousel`; the script can also be run by hand as
  `lyrics-carousel`.
- The panel starts the script by its absolute path (`python3 <plugin>/bin/lyrics-carousel`),
  so it does not depend on the `PATH` nor on the executable bit.
- The accent colour is read from the theme Noctalia generates for kitty, so it
  follows the wallpaper.
- Image mode accepts any installed font: the panel lists a few favourites and
  also allows typing a font name.

### Debugging

- The debug log of the running script is `~/.cache/lyrics-carousel/debug.log`.
- `lyrics-carousel --diagnostics` prints the state of the running script as JSON.
- `bin/selftest.py` checks the installation assumptions without touching the real
  state. See `## Tests`.

## Instrumental marks

When enabled, the carousel shows musical notes during instrumental gaps: an
empty timed LRC line, a track without lyrics, or a gap between timed lines longer
than `silence_threshold` seconds. The notes are drawn with Pillow primitives, so
they look the same with every font (`♪` is not in every typeface). The variant
rotates from the panel and a saved custom text can replace the notes.

## Bar widget quick actions

- Left click: open/toggle the panel
- Right click: open the lyrics window
