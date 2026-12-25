# Browse KDE Connect Device

Opens a paired KDE Connect device's files in Luciole, without leaving the window
you started from if it can be avoided. The selection is ignored, so it can be
run from anywhere in Luciole.

## What it does

1. Lists paired devices that are currently reachable with
   `kdeconnect-cli -a --id-name-only`. A single device is used directly; with
   several, a `noctalia dmenu` picker asks which one, showing the device's id in
   parentheses so duplicate names stay distinct.
2. Mounts the device through KDE Connect's filesystem module over D-Bus and asks
   the daemon for the mount point.
3. Opens Android's main storage (`storage/emulated/0`) when present, otherwise
   the mount root.
4. Types the path into the Luciole window the script was started from: `Ctrl+L`,
   `Ctrl+A`, the path, and `Enter`. If that cannot be done safely, it opens a
   new Luciole window at the path and says why in a notification.

## Same window vs. new window

The switch is a variable at the top of the script:

- `SAME_WINDOW=1` (default) tries to reuse the starting window. The script asks
  the compositor which window is focused, remembers it, brings it back after the
  device picker, and checks that it really has focus before typing anything.
  Focus verification uses the running compositor's IPC and works with niri,
  Hyprland, and Umbriel. When none of them can be queried the focus cannot be
  verified, so the script opens a new window instead of typing. Typing needs
  `wtype`.
- `SAME_WINDOW=0` always opens a new window and skips the typing logic.

If same-window opening is not possible, the script falls back to
`luciole "<path>"` and reports the reason with a notification, for example that
the starting window was not Luciole, that `wtype` is missing, that no supported
compositor could verify the focus, or that the focus check did not stick. No
compositor-specific setup is needed: the running compositor is detected from its
session variables, with a fallback probe of the compositor CLI.

## Requirements

| Task | Commands |
| --- | --- |
| Notifications | `busctl` |
| Multiple devices | `noctalia` (`dmenu`) |
| Device list and mounting | `kdeconnect-cli`, the KDE Connect daemon |
| Same-window typing | `wtype` |
| Focus verification (optional) | The running compositor's IPC: niri, Hyprland, or Umbriel (`niri`, `hyprctl`, `umbriel`) |
| New window fallback | `luciole` |
| Mounting on the computer | `sshfs`, and Filesystem access enabled for the computer in the phone's KDE Connect app |

The phone must be paired and reachable on the network. If the Filesystem plugin
is not enabled on the phone, the mount is refused and you get a notification
instead.

## Failure messages

All messages are sent as notifications titled "Luciole": missing
`kdeconnect-cli`, no reachable devices, unknown device, filesystem access not
available, mount failure (usually missing `sshfs` or storage access denied on
the phone), and a mount point that could not be found. Cancelling the device
picker exits quietly.
