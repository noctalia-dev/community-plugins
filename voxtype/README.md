# Voxtype

Voxtype adds recording controls, an optional Voice Ribbon in the bar, and an
optional floating dictation overlay. It uses configurable Noctalia glyphs and
colors while preserving Voxtype's status tooltip.

## Plugin

| Field | Value |
| --- | --- |
| ID | `gabedunn/voxtype` |
| Entries | Bar widget: `status`; panel: `osd`; service: `osd-monitor` |

## Requirements

Install [`voxtype`](https://github.com/peteonrails/voxtype) and make sure the
`voxtype` command is available on `PATH`. Configure Voxtype and its recording
hotkey before using this widget, and set `state_file = "auto"`. The plugin
requires Noctalia plugin API 30.

Live microphone levels require `voxtype-audio-bridge` on PATH. The floating
overlay also requires `noctalia` on PATH; set `[osd] enabled = false` in
Voxtype to avoid showing both overlays.

## Usage

Enable the plugin in Settings → Plugins, then add the `status` widget to your
bar in Settings → Bar.

Enable **Voice Ribbon** in plugin settings and choose **Studio**,
**Studio Compact**, or a **Custom EQ** layout under **Classic** to show recent
microphone levels while recording or streaming. The strokes show amplitude
over time, not frequency bands. The ribbon works on horizontal and vertical
bars without the overlay. A static dot indicates active capture when live
levels are unavailable. Lower **Ribbon sensitivity (dB)** if the display
looks too loud in normal use. The setting does not change the microphone
gain or the recording.

Enable **Live dictation overlay** separately for a floating level display
while recording and an animation while transcribing. It closes when finished
or cancelled and works without the bar widget.

Use the panel IPC command below to hide the overlay until the next capture
or run it again to bring the overlay back. Without active dictation, the
overlay closes immediately.

```sh
noctalia msg panel-toggle gabedunn/voxtype:osd
```

The widget follows Voxtype's live status and updates as soon as it changes:

| State | Default glyph | Default color | Tooltip |
| --- | --- | --- | --- |
| `idle` | `microphone-2-off` | `on_surface` | Voxtype ready - hold hotkey to record |
| `streaming` | `microphone-2` | `error` | Streaming live... |
| `recording` | `microphone-2` | `error` | Recording... |
| `transcribing` | `loader` | `primary` | Transcribing... |
| `stopped` | `microphone-2-off` | `error` | Voxtype not running |

In the bar widget settings, use **Icon style** to choose **Classic**,
**Studio**, **Studio Compact**, or **Minimal**. **Classic** keeps the
original icons and lets you pick a different glyph for each state. All
styles use Noctalia's built-in Tabler glyphs by default, and each state's
color remains configurable.

With Voice Ribbon enabled, **Studio** puts the live meter next to the icon,
while **Studio Compact** fits it into the icon's fixed-size slot. In
**Classic**, **Custom EQ** defaults to **Off**. Select **Full** for the
adjacent meter or **Compact** for the fixed-size layout. Both compact
layouts keep status text in the tooltip.

With Voice Ribbon enabled, **Classic** with **Custom EQ** set to **Compact**
replaces your transcribing glyph (`transcribing_glyph`) with the same
four-bar wave as **Studio** and **Studio Compact**. **Full** keeps your
transcribing glyph.

**Minimal** does not show a meter. Its recording dot and streaming triangle
pulse to indicate activity, independent of the microphone level. The pulse
and the transcription wave stay static when shell animations are
disabled.

Enable **Hide idle glyph** to remove the icon when Voxtype is idle. The
compact ribbon reserves the empty slot to avoid shifting its neighbors.
In the regular layout, the widget is hidden entirely if there is no status
text. Use your Voxtype hotkey to start recording or Settings → Bar to
change the setting.

Hover over the widget to see the tooltip supplied by Voxtype. By default the
bar shows only the glyph; enable **Show status text** to display Voxtype's
`alt` field beside it. Enable **Extended status** to request the model, device,
and backend. Voxtype always adds all three to the expanded tooltip; nested
settings let you choose which fields also appear on the bar.

Default pointer actions:

- **Left-click** runs `voxtype record toggle` to start or stop recording.
- **Right-click** runs `voxtype record stop` to stop recording.
- **Middle-click** opens the widget settings using Noctalia's standard action.

You can override these gesture bindings for each widget instance in the bar
settings.

## Settings

| Setting | Type | Default | Description |
| --- | --- | --- | --- |
| `bar_visualizer` | `bool` | `false` | Enable the Voice Ribbon for Studio, Studio Compact, or Classic with an EQ layout selected. |
| `ribbon_gain_db` | `int` | `0` | Adjust the ribbon display from −12 to +12 dB; negative values shorten the bars. |
| `osd_enabled` | `bool` | `false` | Enable the floating overlay. |
| `osd_position` | native panel setting | `bottom_center` | Screen position. |
| `osd_layer` | native panel setting | `overlay` | `overlay` above fullscreen windows, or `top`. |
| `icon_style` | `select` | `custom` | Use Classic, Studio, Studio Compact, or Minimal icons for this widget instance. |
| `custom_ribbon` | `select` | `off` | Classic EQ layout: Off, Full, or Compact. Full and Compact require Voice Ribbon. |
| `hide_idle_glyph` | `bool` | `false` | Hide the idle icon, keeping the slot only if compact mode is active or text remains. |
| `show_alt` | `bool` | `false` | Show the current state (`idle`, `streaming`, `recording`, `transcribing`, or `stopped`) beside the glyph. |
| `show_extended` | `bool` | `false` | Enable extended output. The tooltip includes model, device, and backend. |
| `show_model` | `bool` | `true` | Show the model on the bar when extended status is enabled. |
| `show_device` | `bool` | `true` | Show the audio device on the bar when extended status is enabled. |
| `show_backend` | `bool` | `true` | Show the backend on the bar when extended status is enabled. |
| `idle_glyph` | `glyph` | `microphone-2-off` | Glyph shown in the idle state. |
| `idle_color` | `color` | `on_surface` | Glyph color in the idle state. |
| `streaming_glyph` | `glyph` | `microphone-2` | Glyph shown in the streaming state. |
| `streaming_color` | `color` | `error` | Glyph color in the streaming state. |
| `recording_glyph` | `glyph` | `microphone-2` | Glyph shown in the recording state. |
| `recording_color` | `color` | `error` | Glyph color in the recording state. |
| `transcribing_glyph` | `glyph` | `loader` | Glyph shown while Voxtype is transcribing recorded audio. |
| `transcribing_color` | `color` | `primary` | Glyph color in the transcribing state. |
| `stopped_glyph` | `glyph` | `microphone-2-off` | Glyph shown while Voxtype is not running. |
| `stopped_color` | `color` | `error` | Glyph color in the stopped state. |

## Notes

For each bar instance, the widget starts a managed shell loop that runs one
`voxtype status --follow --format json` process at a time, adding `--extended`
when extended status is enabled. If the status process exits, the loop waits two
seconds before restarting it. Noctalia stops the process group when the widget
unloads. Each JSON line replaces the current glyph, color, optional status text,
and tooltip; the emoji in Voxtype's `text` field is not rendered.

The plugin makes no network requests and does not directly read or write files.
Its click actions invoke Voxtype, which records and processes audio according to
your Voxtype configuration.

When either visualizer is enabled, the `osd-monitor` service follows status and
runs one managed audio bridge shared by all bars and the overlay. The bridge
reads level data from Voxtype's local socket. Neither visualizer opens the
microphone, saves audio or transcripts, or uses the network.
