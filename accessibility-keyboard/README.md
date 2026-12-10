# Accessibility Keyboard

An on-screen keyboard that looks and works like the macOS Accessibility Keyboard. It floats over your windows
without taking focus from the app you are typing into, so it works with a touchscreen, a tablet, or a
pointer alone. It has sticky modifiers, typing suggestions, dwell clicking for hands-free typing, and fades when
you are not using it. Like macOS Spoken Content, it can also read selected text aloud with Speak Selection.

![The keyboard: a dark panel with typing suggestions above a full Mac-style keyboard, and the speech controller below it](screenshots/keyboard.webp)

## Plugin

| Field | Value |
| --- | --- |
| ID | `voltcrash/accessibility-keyboard` |
| Entries | Bar widget: `widget`; control center shortcut: `toggle`; service: `service`; layers: `keyboard` (the keyboard), `controller` (the speech controller) and `corner` (the hot corner) |

## Requirements

- `wtype`, which types the keys into the focused app. Install it from your distribution's packages, for example
  `sudo pacman -S wtype`, `sudo dnf install wtype` or `sudo apt install wtype`.
- `noctalia`, the shell's own command line, which the function row and the power menu use.

`wtype` needs a compositor with the Wayland virtual keyboard protocol. Niri, Hyprland, Sway, river, labwc and most
other wlroots-based compositors support it.

Speak Selection also needs:

- `wl-paste` from wl-clipboard, which reads the selected text.
- A speech engine. The plugin uses the first one it finds:
  - **Piper**, when the `speech_voice` setting is the path to a Piper `.onnx` voice model. It needs `piper` and
    `aplay` (alsa-utils), which plays its audio. If Piper can't be used, the next engine reads with its default voice.
  - **speech-dispatcher** (`spd-say`), which uses your system's voice setup.
  - **espeak-ng** (`espeak-ng`).
- `kill` and `timeout` from coreutils, which stop a sentence early.

If no engine is installed, Speak Selection reads nothing and says so in a notification (and in the controller when
`speech_controller` is `always`). If the engine fails while speaking, or a sentence can't be stopped, a notification
says so and it stops.

## Usage

Show or hide the keyboard in any of these ways:

- **Bar widget (`widget`):** add **Accessibility Keyboard** to your bar in Settings and click it. It is highlighted
  while the keyboard is showing.
- **Control center shortcut (`toggle`):** add the **Keyboard** tile to the control center in Settings.
- **Hot corner (`corner`):** push the pointer into the top-right corner of the screen. This works right after you
  install the plugin. Move the pointer out and back in to toggle again. You can pick another corner, or turn it off,
  with the `hot_corner` setting.
- **Keybinding:** bind the toggle command from [IPC](#ipc) in your compositor.
- The **×** in the keyboard's title bar hides it.

### Typing

Click a key to type it into the app that has focus. Modifier keys (`shift`, `control`, `option`, `command` and
`fn`) are sticky, so you can press shortcuts one click at a time:

| Action | Behavior |
| --- | --- |
| Click a modifier once | **Latched:** applies to the next key, then turns off. |
| Click it a second time | **Locked:** stays on (blue) until you click it a third time. |
| `fn` + function row | Sends **F1-F12** instead of the brightness, media and volume controls. |
| `fn` + arrow keys | Sends **Home**, **End**, **Page Up** and **Page Down**. |
| `fn` + delete | Deletes forward. |

`control` is Ctrl, `option` is Alt and `command` is Super. Caps lock has a green light while it is on.

Without `fn`, the function row controls the system through Noctalia: screen brightness, the window switcher, the
launcher, keyboard backlight, media playback and volume.

### Typing suggestions

While you type a word, up to six completions appear above the keys. Click one to finish the word and add a space.
Words you finish on the keyboard are suggested first for the rest of the session. The keyboard only sees what you
type on it, so it starts a new word when you use the arrow keys, a shortcut, or hide the keyboard.

### Dwell clicking

Click the clock in the title bar to turn dwell clicking on. Then rest the pointer on any key or button, and after
the dwell time it is clicked for you; the key brightens as the time runs out. Move away and back to click the same
key again. Click the clock again (or rest on it) to turn dwell clicking off.

### Moving the keyboard

The keyboard opens in the top-right corner of the screen. To put it somewhere else, pick one of nine spots in the
`position` setting: a corner, the middle of an edge, or the center of the screen. The **⋯** button in the keyboard's
title bar opens the settings. The keyboard moves as soon as you pick a spot.

Noctalia's plugin API does not report a press and drag, so the keyboard cannot be dragged by its title bar.

### Speak Selection

Select text in any app, then press your Speak Selection shortcut (see [IPC](#ipc)) or the speaker button in the
keyboard's title bar. The text is read aloud, one sentence at a time. Press the shortcut or the button again to
stop. It reads the primary selection (the text you selected last), or the clipboard if nothing is selected. With
nothing to read, a notification says so.

While it speaks, a small controller appears next to the keyboard, or on its own when the keyboard is hidden:

| Button | What it does |
| --- | --- |
| ⏮ | Goes back one sentence. |
| ⏯ | Pauses, or resumes from the start of the paused sentence. With nothing playing, speaks the selection. |
| ⏭ | Skips to the next sentence. |
| `1×` | Steps the speaking rate through 1×, 1.25×, 1.5×, 2×, 0.5× and 0.75× for this session. |
| × | Stops. |

The `speech_controller` setting shows the controller automatically while speaking, always, or never.

Wayland does not let one app highlight words inside another, so unlike macOS the spoken words are not highlighted
in the app you selected them in.

### Fading and the power menu

After a while without use the keyboard fades so you can see the windows behind it, and comes back as soon as you
point at it. The power key in the top-right corner opens **Lock**, **Sleep**, **Restart** and **Shut Down**;
Restart and Shut Down ask for confirmation first. The **⋯** button opens this plugin's settings.

## Settings

| Setting | Type | Default | Description |
| --- | --- | --- | --- |
| `position` | `select` | `top_right` | Where the keyboard sits: top left, top center, top right, middle left, center, middle right, bottom left, bottom center or bottom right. |
| `suggestions` | `bool` | `true` | Show typing suggestions above the keys. |
| `key_size` | `int` | `46` | Width of one letter key in pixels (32-80). The whole keyboard scales with it. |
| `dwell_delay_ms` | `int` | `1000` | Milliseconds the pointer must rest on a control before dwell clicking presses it (200-5000). |
| `fade_after_seconds` | `int` | `10` | Seconds without use before the keyboard fades. `0` never fades. |
| `faded_opacity` | `int` | `35` | Opacity of the faded keyboard, in percent. |
| `hot_corner` | `select` | `top_right` | The screen corner that shows or hides the keyboard: off, top left, top right, bottom left or bottom right. |
| `speech_voice` | `string` | empty | Empty for the system voice. Otherwise a voice name from `spd-say -L` or `espeak-ng --voices`, or the full path to a Piper `.onnx` voice model. |
| `speech_rate` | `int` | `0` | Speaking rate, from `-100` (half speed) through `0` (normal) to `100` (double speed). |
| `speech_controller` | `select` | `automatic` | When the speech controller shows: automatically while speaking, always, or never. |

When the plugin starts, and whenever you pick another corner, it checks whether something else already uses that
corner and warns you, listing the corners that are free. It knows about Noctalia's own hot corners, umbriel's
`[hot_corners]` and niri's hot corners (read from their config files), and the losk and waycorner programs if they
are running.

## IPC

Control the keyboard and Speak Selection from a terminal or a compositor keybinding:

```sh
noctalia msg plugin voltcrash/accessibility-keyboard:service all toggle   # show or hide the keyboard
noctalia msg plugin voltcrash/accessibility-keyboard:service all show
noctalia msg plugin voltcrash/accessibility-keyboard:service all hide
noctalia msg plugin voltcrash/accessibility-keyboard:service all speak    # speak the selection, or stop
noctalia msg plugin voltcrash/accessibility-keyboard:service all speak-pause
noctalia msg plugin voltcrash/accessibility-keyboard:service all speak-back
noctalia msg plugin voltcrash/accessibility-keyboard:service all speak-forward
noctalia msg plugin voltcrash/accessibility-keyboard:service all speak-speed
noctalia msg plugin voltcrash/accessibility-keyboard:service all speak-stop
```

macOS speaks the selection with Option+Esc. To use Alt+Escape for Speak Selection and Super+K for the keyboard:

Hyprland (`hyprland.conf`):

```ini
bind = ALT, Escape, exec, noctalia msg plugin voltcrash/accessibility-keyboard:service all speak
bind = SUPER, K, exec, noctalia msg plugin voltcrash/accessibility-keyboard:service all toggle
```

niri (`config.kdl`, inside `binds`):

```kdl
Alt+Escape { spawn "noctalia" "msg" "plugin" "voltcrash/accessibility-keyboard:service" "all" "speak"; }
Mod+K { spawn "noctalia" "msg" "plugin" "voltcrash/accessibility-keyboard:service" "all" "toggle"; }
```

Sway (`config`):

```
bindsym Mod1+Escape exec noctalia msg plugin voltcrash/accessibility-keyboard:service all speak
bindsym Mod4+k exec noctalia msg plugin voltcrash/accessibility-keyboard:service all toggle
```

## Notes

- **Processes:** every key press runs `wtype` once. The function row and the power menu run `noctalia msg` (for
  example `noctalia msg volume-up` or `noctalia msg session lock`). Speak Selection runs `wl-paste` to read the
  selection, then one speech engine process per sentence through `/bin/sh` (`timeout 1800 spd-say -w`,
  `espeak-ng`, or `piper` piped into `aplay`). Pausing, skipping or stopping runs `spd-say -S` for
  speech-dispatcher, or `kill` on the sentence's process for the others. Nothing else is started; the hot corner
  check only looks at the running process list.
- **speech-dispatcher:** `spd-say -S` stops whatever speech-dispatcher is speaking at that moment. That is almost
  always this plugin's sentence, but if another app (a screen reader, say) is speaking when you pause, skip or stop,
  its message is stopped too. Pausing resumes from the start of the sentence, not mid-word.
- **Network and files:** the plugin makes no network calls and writes no files. To check hot corners it reads
  `~/.config/umbriel/config.toml` or niri's `config.kdl` when you run those compositors. Learned words are kept in
  memory only and are gone when Noctalia restarts.
- **Layout:** the keys follow the US Mac layout. `wtype` types the characters themselves, so they come out right
  whatever keyboard layout your system uses.
- **Hot corner:** the corner is a 2-pixel transparent surface above everything else in the chosen corner of every
  screen, including over a bar.
- **Focus:** the keyboard never takes keyboard focus, so clicking it does not take focus from your app.
