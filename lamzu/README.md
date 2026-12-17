# LAMZU Mouse

Shows the battery level of a LAMZU Atlantis mouse in the bar, and opens a panel to switch profiles and change sensor
settings. Everything goes through the `lamzu` command-line tool, so no Windows configurator is needed.

## Plugin

| Field | Value |
| --- | --- |
| ID | `mikahatdichlieb/lamzu` |
| Entries | Bar widget: `bar`; panel: `panel`; service: `service` |

## Requirements

- `lamzu-cfg`: install it with `cargo install --git https://github.com/leadsun/lamzu-cfg`. The plugin runs the
  resulting `lamzu` binary.
- Permission to open the mouse's `/dev/hidraw*` node. Without it `lamzu list` prints `Permission denied`. A udev rule
  that grants access to the logged-in user is in the
  [project repository](https://github.com/mikahatdichlieb/noctalia-lamzu) as `71-lamzu-compx.rules`; the mouse reports
  USB vendor `3554`.

Developed on an Atlantis Pro 1K wireless (`3554:f50d`) on Hyprland.

## Usage

Add the bar widget in Settings, or in `config.toml`:

```toml
[widget.mouse]
type = "mikahatdichlieb/lamzu:bar"

[bar.default]
end = ["mouse", "clock"]
```

The widget shows a mouse icon and the battery percentage. It turns red at or below the low-battery threshold and
shows a crossed-out mouse when the mouse can't be reached. Click it to open the panel, or bind this command:

```sh
noctalia msg panel-toggle mikahatdichlieb/lamzu:panel
```

The panel lets you switch between profiles 1-4 and change polling rate, DPI stage, lift-off distance, debounce, motion
sync, angle snapping, ripple control, peak performance and high performance for the active profile. Changes are
written as partial profile updates, so the rest of the profile is left alone.

The `service` entry starts on its own and does all the talking to the mouse; you don't add it anywhere.

## Settings

| Setting | Type | Default | Description |
| --- | --- | --- | --- |
| `binary` | `string` | `~/.cargo/bin/lamzu` | Path to the `lamzu` binary. Use a full path: Noctalia usually doesn't inherit your shell `PATH`. |
| `refresh_interval` | `int` | `60` | Seconds between battery reads (15-600). |
| `low_threshold` | `int` | `20` | Battery percent at or below which the widget turns red (5-50). |

## IPC

```sh
noctalia msg plugin mikahatdichlieb/lamzu:service all refresh   # read battery and profile now
noctalia msg plugin mikahatdichlieb/lamzu:service all dump      # write the current state to the Noctalia log
```

## Notes

- Spawns the `lamzu` binary, one command at a time. No network access, and the plugin writes no files.
- The mouse sleeps when idle. A read against a sleeping mouse times out after 10 seconds; the widget keeps the last
  known battery value and the next poll tries again. Moving the mouse wakes it.
- The mouse doesn't report charging state, so the widget can't show it.
- Button remapping, macros, colours and editing DPI stage values aren't in the panel; use the `lamzu` CLI for those.
