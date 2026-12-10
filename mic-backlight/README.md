# Mic Backlight

A hardware "mic in use" light. While any app records from a microphone, your keyboard backlight
lights up and pulses with your voice like a level meter. When the app stops, the backlight goes back
to the level it had before. It was written for MacBooks on Asahi Linux, whose green camera LED is
wired to the camera and can't signal the mic, but it works with any LED under `/sys/class/leds`.

## Plugin

| Field | Value |
| --- | --- |
| ID | `voltcrash/mic-backlight` |
| Entries | service: `service`; shortcut: `toggle` |

## Requirements

- `python3` with PyGObject (`python3-gobject` on Fedora, `python-gobject` on Arch), used to set the
  LED through systemd-logind.
- `pactl` and `parec` from PipeWire's PulseAudio compatibility layer (`pipewire-pulseaudio` /
  `pipewire-pulse`, or `pulseaudio-utils`).
- An LED under `/sys/class/leds`, by default `kbd_backlight`. No root is needed: the LED is set
  through systemd-logind, the same way desktop backlight keys work, or written directly when the
  brightness file is writable by your user.

## Usage

Enable the plugin. The service starts on its own and runs in the background.

- **Voice mode** (default): while an app records, the LED sits at a dim "listening" level and gets
  brighter the louder you speak. It rises fast and falls slowly, so it doesn't flicker.
- **Steady mode**: the LED stays at the peak level for as long as an app records.

Add the **Mic Backlight** tile to the control center in Settings to pause and resume the light,
or add it in `~/.config/noctalia/config.toml`:

```toml
[[control_center.shortcuts]]
type = "voltcrash/mic-backlight:toggle"
```

![The Mic Backlight tile in the control center](screenshots/control-center-tile.webp)

Clicking the tile toggles it, and right-clicking opens the plugin settings. While the mic is live,
the tile's label changes to "Mic live". Pausing lasts across restarts until you resume it.

If you change the backlight yourself (for example with the backlight keys) while the mic is live,
the plugin stops driving it and keeps your level when the mic goes idle.

## Settings

| Setting | Type | Default | Description |
| --- | --- | --- | --- |
| `mode` | `select` | `voice` | `voice` follows your voice level; `steady` holds the peak level while the mic is live. |
| `led` | `string` | `kbd_backlight` | LED to drive, by its name under `/sys/class/leds`. Lock-key LEDs such as `input1::capslock` work too, as on/off only, though pressing the key still changes them. |
| `floor_percent` | `int` | `3` | Voice mode: brightness while the mic is open but silent, in percent of the LED's maximum. `0` turns it off between words. |
| `peak_percent` | `int` | `100` | Brightness at loud speech (voice mode) or while live (steady mode), in percent of the LED's maximum. |
| `adaptive` | `bool` | `true` | Voice mode: fit the LED's range to the mic and voice. It starts lighting 8 dB above the room's background noise and reaches full brightness at your recent loud speech, so soft speech shows, normal speech sits in the middle, and the light rises and falls with each word. |
| `quiet_db` | `int` | `-41` | Only with `adaptive` off: input level in dBFS treated as silence. Raise it toward 0 if room noise keeps the LED moving. |
| `loud_db` | `int` | `-30` | Only with `adaptive` off: input level in dBFS that reaches peak brightness. Lower it if normal speech never gets bright. |
| `ignored_apps` | `string_list` | `[]` | Application or binary names whose recording doesn't light the LED, for example `pavucontrol`, whose level meters keep the mic open. |
| `attack` | `double` | `0.25` | Advanced, voice mode: how fast the LED rises, 0.05 (slow) to 1 (instant). |
| `release` | `double` | `0.08` | Advanced, voice mode: how fast the LED falls, 0.01 (slow) to 1 (instant). |

Changing a setting restarts the helper with the new values.

## IPC

```sh
noctalia msg plugin voltcrash/mic-backlight:service all toggle
noctalia msg plugin voltcrash/mic-backlight:service all pause
noctalia msg plugin voltcrash/mic-backlight:service all resume
```

`toggle`, `pause` and `resume` do the same as the control-center tile, so you can bind them to a
key in your compositor.

## Notes

- **How mic use is detected:** the helper runs `pactl subscribe` and, on each audio event, lists
  recording streams with `pactl`. A microphone counts as in use when some app other than this plugin
  records from a real (non-monitor) source. Passive and filter-chain streams, such as the Asahi mic
  DSP chain, are audio plumbing and are skipped.
- **Microphone audio:** in voice mode the helper opens its own `parec` stream on the same mic, only
  while another app is already recording, and measures loudness every 20 ms. Audio is never stored
  or sent anywhere. Steady mode doesn't open the mic at all. The stream appears in volume mixers as
  `noctalia-mic-backlight`.
- **Processes:** `service.luau` starts `mic_backlight.py` with `python3`. The helper runs
  `pactl subscribe`, `pactl -f json list ...`, and in voice mode `parec`. It also forks a small
  keeper process. Noctalia can kill the helper abruptly when the plugin is disabled or reloaded, so
  the keeper waits for the helper to exit and puts the LED back if the helper couldn't.
- **Files:** the helper writes only in the plugin data directory
  (`~/.local/state/noctalia/plugins/data/voltcrash/mic-backlight/`): `helper.lock` (its pid, so only
  one helper runs), `restore` (the LED level to put back while the mic is live), and `paused` (exists
  while paused).
- **No network access.**
- Apps that show a live input meter (some mixers, sound settings pages) hold the mic open, so they
  count as recording. Add them to `ignored_apps` if that's unwanted.
- Logs: `journalctl --user -g mic-backlight`.
