# Niri Display Modes

Choose a laptop/external display mode from a Noctalia panel or a keyboard menu. The last successful choice is restored when the same monitor reconnects or the controller starts.

## Plugin

| Field | Value |
| --- | --- |
| ID | `jerichosiahaya/niri-display-modes` |
| Entries | Panel: `panel`; service: `status`; shortcut: `displays` |

## Requirements

- `niri`: compositor and output-control IPC, with one built-in laptop display.
- `python3`: bundled controller and menu.
- `wl-mirror`: capture-based Duplicate mode.
- `notify-send`: user-facing status and error notifications.
- A Noctalia session with plugin API 43.

## Usage

Enable **Niri Display Modes** in Noctalia, then add **Display Modes** under **Settings → Control Center → Shortcuts**. Click the shortcut to open the panel, select an external display, and choose **PC screen only**, **Duplicate**, **Extend**, or **Second screen only**. With one external display it is selected automatically.

Open the panel directly:

```sh
noctalia msg panel-toggle jerichosiahaya/niri-display-modes:panel
```

For a keyboard menu and a recovery shortcut, add these commands to the `binds` block in your Niri config:

```kdl
Mod+P repeat=false { spawn "noctalia" "msg" "plugin" "jerichosiahaya/niri-display-modes:status" "all" "menu"; }
Mod+Alt+P repeat=false { spawn "noctalia" "msg" "panel-toggle" "jerichosiahaya/niri-display-modes:panel"; }
Mod+Ctrl+P repeat=false { spawn "noctalia" "msg" "plugin" "jerichosiahaya/niri-display-modes:status" "all" "recover"; }
```

Recovery enables the laptop display without erasing the saved preference. If Noctalia is not running, use `niri msg output eDP-1 on` in a terminal, replacing `eDP-1` with your laptop connector from `niri msg outputs`.

## IPC

```sh
noctalia msg plugin jerichosiahaya/niri-display-modes:status all menu
noctalia msg plugin jerichosiahaya/niri-display-modes:status all recover
noctalia msg plugin jerichosiahaya/niri-display-modes:status all refresh
```

## Notes

- Niri has no native output cloning. Duplicate launches a `wl-mirror` fullscreen capture on the external screen: latency, black bars, overlays above the mirror, and screencast privacy rules can differ from hardware cloning. The external output is not an interactive copy of the laptop screen. A notification and the active shortcut indicate screen sharing.
- The controller starts with the plugin and stops when it is disabled. It turns on the laptop display on shutdown if it was disabled. If the external display disconnects while the controller is running, the laptop display is re-enabled; the saved choice is restored on reconnect. A serial number identifies the monitor across ports; otherwise its connector, make and model must match.
- The controller changes only the laptop output and the selected external output. It saves the observed positions and preference to `~/.config/niri-display-modes/config.json` and uses `$XDG_RUNTIME_DIR/niri-display-modes` for a private socket and lock. Niri configuration reloads may override temporary IPC changes.
- The plugin launches its bundled `controller.py` process and periodically invokes it for status. The controller invokes `niri`, `wl-mirror` and `notify-send`; the menu invokes `noctalia dmenu`. It makes no network requests.
- Automatic tests use simulated Niri and mirror commands: `python3 -m unittest discover -s niri-display-modes/tests -v`. A real external-display and GPU test is still needed.
