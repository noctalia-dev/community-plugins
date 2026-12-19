# Send via KDE Connect

Shares the files selected in Luciole to a paired KDE Connect device.

## What it does

1. Exits silently when nothing is selected.
2. Lists paired devices that are currently reachable with
   `kdeconnect-cli -a --id-name-only`. A single device is used directly; with
   several, a `noctalia dmenu` picker asks which one, showing the device's id in
   parentheses so duplicate names stay distinct.
3. Shares every selected regular file with
   `kdeconnect-cli -d <id> --share <file>`. The command only queues the share;
   KDE Connect handles the transfer in the background.
4. Finishes with a notification such as
   `Sent 3 to Pixel (skipped 1, failed 0)`.

Folders are counted as skipped because KDE Connect shares files, not
directories. Symlinks to files follow the file rule (`-f` is true), while broken
paths are skipped too.

## Behaviour

- Cancelling the device picker exits without sending anything.
- With exactly one reachable device the picker is skipped, so the common case is
  a single click and a notification.
- If sending one file fails, the remaining files are still attempted and the
  failure is included in the final count.
- Missing `kdeconnect-cli`, no reachable devices, and an unknown device are
  reported through "Luciole" notifications.

## Requirements

| Task | Commands |
| --- | --- |
| Sharing | `kdeconnect-cli`, the KDE Connect daemon |
| Device picker | `noctalia` (`dmenu`) |
| Notifications | `busctl` |

The phone must be paired and reachable on the network, with the Share plugin
available on the device.
