# Minimalistic Media Bar

A minimal now-playing bar widget: shows `Artist - Song` from the active MPRIS
player, with a custom color for the playing and idle states.

## Plugin

| Field | Value |
| --- | --- |
| ID | `billy-lack/minimalistic-media-bar` |
| Entries | Bar widget: `bar` |

## Requirements

No external commands needed — player data comes from the shell itself via
`noctalia.mediaPlayer()`, and the pixel-scrolled marquee uses the declarative
`translateX`/`clip` props, so the plugin requires `plugin_api = 52` (declared
in `plugin.toml`). A media application exposing an MPRIS player is also required.

## Usage

Enable **Minimalistic Media Bar** in `Settings → Plugins`, then add the
`billy-lack/minimalistic-media-bar:bar` widget to a bar. It shows a
play/pause icon plus `Artist - Song`, switching icon and color with the
playback state. Left-click toggles play/pause (`media toggle`); right-click
opens the media control panel of the control center, anchored at the pointer
— i.e. over this widget, at its position in the bar (start/center/end
section) (`panel-toggle control-center media`). These two gestures are the
widget's default **Actions**, listed under Actions in the widget's settings
editor where you can rebind them. Scrolling down or right skips to the next
track, scrolling up or left goes to the previous one (`media next` /
`media previous`, one track per scroll gesture — disable with `scroll_skip`);
scrolling is handled by the `onScroll` callback in `bar.luau` and fires unless
you bind the gesture to an action in the bar or widget settings. Hovering
shows a tooltip with the player, track, and album.

## Settings

| Setting | Type | Default | Description |
| --- | --- | --- | --- |
| `playing_color` | `color` | `on_surface` | Text/icon color while playing. |
| `idle_color` | `color` | `on_surface_variant` | Text/icon color while idle. |
| `hide_when_idle` | `bool` | `false` | Hide the widget while a player is open but paused/stopped. |
| `hide_when_no_media` | `bool` | `true` | Hide the widget when no player is running or no track is loaded. |
| `color_animation` | `select` | `glow` | `glow` fades the playing color into `glow_color` and back; `rainbow` cycles the hue spectrum; `none` means no animation. |
| `glow_color` | `color` | `hover` | Target color of the glow animation (only shown when animation is `glow`). |
| `min_width` | `int` | `0` | Minimum widget width in px, from 0 to 600; 0 shrinks to fit. |
| `max_width` | `int` | `300` | Maximum text width in px, from 60 to 600; longer titles truncate or scroll. |
| `scroll_text` | `bool` | `true` | Scroll the track text horizontally as a marquee when it is wider than `max_width`, instead of truncating it. Affects the displayed text only, not mouse scrolling. |
| `scroll_skip` | `bool` | `true` | Mouse wheel / touchpad scrolling over the widget skips tracks (down/right = next, up/left = previous, one per gesture). Off leaves scrolling to the bar. |

## Notes

The icon is a `player-play` / `player-pause` glyph that follows the current
text color. Animations only run while playing and override `playing_color`.
Glow blends in RGB between `playing_color` and `glow_color`; theme roles are
resolved to hex via `noctalia.getColor()`, so the blend is smooth with the
default role colors too (if a color cannot be resolved, the text pulses its
opacity on the glow color instead). Rainbow is generated in HSV and is always
hex. Playback state and track metadata come from `noctalia.mediaPlayer()`.
When `scroll_text` is on and the track text is wider than `max_width`, the
full text is rendered inside a clipped `ui.row` viewport and shifted with the
paint-only `translateX` prop, so the marquee scrolls smoothly in logical
pixels (30 px/s). The text is drawn twice with a 24 px gap and the offset
wraps within one copy, so it loops continuously without jumping; it restarts
on each track change. The tooltip always shows the full text.
