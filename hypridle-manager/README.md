# Hypridle Manager

Edit Hypridle timers from Noctalia's Control Center. Lock after inactivity, turn the screen off after locking, and optionally dim a DDC/CI monitor until you unlock. Hypridle runs independently of the panel.

![Hypridle Manager showing a five-minute lock, one-minute display delay and ten-hour hibernation delay](panel.png)

## Plugin

| Field | Value |
| --- | --- |
| ID | `miguelfm/hypridle-manager` |
| Entries | Panel `panel` and Control Center shortcut `tile` |
| Plugin API | 60 or later |

## Requirements

- Hyprland with `hypridle` (tested with 0.1.8), `noctalia` (tested with 5.8.0), and a working Noctalia lock screen.
- `python3` 3.11 or later, `systemctl` for the systemd user service and power actions, and `loginctl` for session locking and lock state.
- `wlopm` for display power. The bundled helper switches all outputs together.
- `ddcutil` for optional brightness control. The bundled helper targets one external DDC/CI display with readable and writable VCP feature 10. Check `ddcutil getvcp 10 --terse` as your regular user.
- Enable hibernation only on a system where hibernation and resume already work.

## Usage

### Setup

1. Enable **Hypridle Manager** in Settings → Plugins. Disable automatic idle actions under Noctalia's idle settings. Leave the lock screen enabled.
2. Back up your existing Hypridle configuration and hooks. The setup command creates two files and refuses to replace either. For a fresh installation from the community store run

   ```sh
   python3 "${XDG_STATE_HOME:-$HOME/.local/state}/noctalia/plugins/materialized/community/hypridle-manager/manager.py" init
   ```

   For a local checkout run `python3 manager.py init` from this directory. The command creates `~/.config/hypr/hypridle.conf` and installs a standalone copy of `display.py` at `~/.local/bin/lock-dpms`. An existing setup needs a manual merge. Move both originals aside, initialize, then merge your custom general and sleep hooks above the marker. Keep a single set of listeners. Retain the helper calls for lock, wake and unlock. Review the installed helper when upgrading.
3. For locks initiated directly in Noctalia, add the following hooks to your Noctalia configuration. Append them to existing hook lists as needed. Check the effective values in Settings if the UI has saved overrides.

   ```toml
   [hooks]
   session_locked = ["~/.local/bin/lock-dpms dim"]
   session_unlocked = ["~/.local/bin/lock-dpms unlock"]
   ```

4. Start one Hypridle instance using the default configuration. In a systemd graphical session with the Wayland and logind environment available, use `systemctl --user enable --now hypridle.service`. If already active, restart it after setup. Remove any duplicate compositor autostart. A UWSM session can instead launch `uwsm app -t service -u hypridle-manager.service -p Restart=on-failure -- hypridle` once at startup.
5. Add **Hypridle Manager** to Settings → Control Center → Shortcuts. Click the tile to open the panel. You can also use

   ```sh
   noctalia msg panel-toggle miguelfm/hypridle-manager:panel
   ```

### Editing the policy

**Reload** discards edits and reads the file again. **Apply changes** saves the policy and restarts the active user service, resetting its counters. If a restart fails, the manager attempts to restore the previous file and restart it. A failed recovery is reported in the panel.

| Control | Initial value | Behavior |
| --- | --- | --- |
| Lock session | 5 min | 1–120 minutes from the last input. |
| Turn off display | 60 sec | 10–600 seconds after locking. Input wakes the display. If still locked it can turn off again. |
| Dim on lock | Off | Save brightness once and restore on unlock. Waking a locked screen keeps it dim. |
| Locked brightness | 10% | 0–100% of the monitor's range. A lower existing level is preserved. |
| Power action | Off | Select Suspend or Hibernate to enable the delay. |
| Delay | 10 h | Hours and minutes from the last input. Must exceed the lock delay and stay within 24 hours. |
| Respect Caffeine and idle inhibitors | On | Automatic lock and sleep honor inhibitors. Turning this off requests Hypridle's `ignore_inhibit` for both. Display power and wake always use that exception while locked. |

For example, with lock at five minutes and hibernation at ten hours, the first five minutes count towards the ten hours. The display has its own delay so a manual lock also starts the display timer.

## Notes

- The panel starts `manager.py` on demand. It reads Noctalia configuration with credential fields omitted, checks service state, and replaces only the suffix starting at `# Hypridle Manager v1`. Hand edits inside the managed suffix, symlinks and stale panel values are rejected. The last backup is `~/.config/hypr/hypridle.conf.previous`.
- Hypridle runs the configured commands. The helper uses `noctalia msg session lock`, checks logind before power-off, and starts a short-lived Python timer for each lock. It stores a lock file, pending token and saved brightness under `$XDG_RUNTIME_DIR/lock-dpms.*`. It retries a failed brightness restore on the next unlock or unlocked wake.
- The plugin makes no network requests. Disabling it removes the controls. The timers and helper continue to work independently. For removal, restore your previous configuration, hooks and startup command, then restart your original idle service. Remove the installed helper only after removing references to it.
- Hypridle still relies on a working locker for new locks. Existing custom sleep or recovery hooks belong above the marker. The plugin never authorizes a passwordless unlock.

### Development

Run from the plugin directory with Python 3.11+, Noctalia and the Luau CLI installed.

```sh
noctalia plugins lint .
python3 -B -m unittest discover -s tests -v
test_file=$(mktemp --suffix=.luau)
cat tests/panel_test.luau panel.luau > "$test_file"
printf '\ntest()\n' >> "$test_file"
luau "$test_file"
rm "$test_file"
```

The Python tests isolate configuration, monitor and systemd operations. The Luau harness exercises the panel with mock controls and command responses.
