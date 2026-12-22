# Jarvis

The on-screen side of [linux-jarvis](https://github.com/abhinavverma0907/linux-jarvis), an open source voice assistant for
Hyprland. It shows an animated orb while the assistant listens, thinks and speaks, live captions of what you both say, and
a ring around the thing on the screen that the assistant is talking about.

## Plugin

| Field | Value |
| --- | --- |
| ID | `abhinavv/jarvis` |
| Entries | Service: `service`; layers: `orb`, `pointer`; bar widget: `bar`; shortcut: `toggle` |

## Requirements

Install and run [linux-jarvis](https://github.com/abhinavverma0907/linux-jarvis). The plugin only displays what the
assistant is doing, so without it nothing appears except the idle bar icon. The assistant itself needs Hyprland.

## Usage

Enable the plugin and start the assistant. The `service` entry then shows the other parts when they are needed:

- `orb`: the orb and captions appear while the assistant is active. The orb turns amber when it is asking for permission.
- `pointer`: a ring marks a place on the screen when the assistant points at something or is about to click.
- `bar`: add this widget to the bar for a small status icon. Click it to hide or show the overlay.
- `toggle`: add this shortcut to the control center to hide or show the overlay.

The overlay never takes clicks or keyboard focus.

## Settings

| Setting | Type | Default | Description |
| --- | --- | --- | --- |
| `enabled` | `bool` | `true` | Shows the overlay while the assistant is active. |
| `position` | `select` | `bottomCenter` | Where the orb and captions appear on the focused screen. |
| `orb_size` | `int` | `120` | Diameter of the orb in pixels, from 60 to 260. |
| `accent` | `select` | `primary` | Color of the orb, captions and ring: a theme color or white. |
| `show_captions` | `bool` | `true` | Shows what you said and the reply under the orb. |
| `show_pointer` | `bool` | `true` | Shows the ring on the screen. |
| `state_file` | `string` | empty | Path of the assistant's state file. Empty means `$XDG_RUNTIME_DIR/jarvis/state.json`. |

## IPC

```sh
noctalia msg plugin abhinavv/jarvis:service all toggle
noctalia msg plugin abhinavv/jarvis:service all show
noctalia msg plugin abhinavv/jarvis:service all hide
```

## Notes

- The plugin reads one local file, the state file above, 20 times a second while the assistant is active and 4 times a
  second otherwise. It writes no files, starts no processes and uses no network.
- The assistant is a separate program with its own privacy and safety notes, described in its README.
- The orb follows the technique of [thinking-orbs](https://github.com/Jakubantalik/thinking-orbs) (MIT). See `LICENSE`.
