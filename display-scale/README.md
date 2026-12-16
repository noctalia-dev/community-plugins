# Display Scale

Display Scale adds a dedicated Noctalia bar widget for changing a Hyprland monitor's scale. It shows the scale confirmed by Hyprland, opens a compact control panel, and steps through values that satisfy Hyprland's scale rules.

![Display Scale panel](screenshots/panel.png)

## Plugin

| Field | Value |
| --- | --- |
| ID | `janhaverkamp/display-scale` |
| Entries | Bar widget: `widget`; panel: `panel`; service: `service` |
| License | MIT |

## Requirements

- Noctalia with plugin API 54. The tested Noctalia version is 5.8.0.
- Hyprland with the Lua `hl.monitor` API. The tested combination is Hyprland 0.57.2 and Noctalia 5.8.0 on ARM64.
- `hyprctl` on `PATH`. The plugin uses it to read structured monitor and layer state, apply monitor configuration, and optionally correct cursor position.
- `sleep` on `PATH`. The service uses short, bounded delays to coalesce interactions and wait for compositor and bar updates.

No background daemon, compiled helper, network connection, elevated privileges, or change to `hyprland.lua` is required.

## Usage

Enable **Display Scale** in Noctalia's plugin settings. In the bar editor, add **Display Scale** (`janhaverkamp/display-scale:widget`) where you want it. The widget shows the selected output's Hyprland-confirmed scale. Its tooltip includes the output name and physical and effective logical resolution.

![Display Scale bar widget](screenshots/bar-widget.png)

- Left click opens the panel. You can also open it with:

  ```sh
  noctalia msg panel-toggle janhaverkamp/display-scale:panel
  ```

- Scroll up for the next higher valid scale; scroll down for the next lower one. Mouse-wheel and touchpad detents use the same path. The plugin accumulates fractional input, coalesces rapid requests, and applies one compositor change at a time.
- Middle click resets to the nearest valid candidate for the configured reset scale.
- The panel selects a monitor, shows its confirmed scale and resolutions, and offers a candidate-index slider, presets, increment and decrement buttons, and reset. Presets appear only when valid for that monitor.

The widget works on horizontal and vertical bars. Scaling a monitor can cause Noctalia to recreate its bar surface. After a scroll-initiated change, the plugin waits for Hyprland confirmation and the new bar geometry before correcting the pointer. External scale changes and panel actions never warp the pointer.

## Settings

| Setting | Default | Description |
| --- | --- | --- |
| `min_scale` | `1.0` | Lower bound for valid candidates; unitless scale factor. |
| `max_scale` | `2.5` | Upper bound for valid candidates; unitless scale factor. |
| `default_scale` | `1.0` | Reset target; the nearest valid candidate is selected. |
| `persistent` | `false` | Save confirmed scales per monitor and restore them after plugin start, monitor reconnect, or compositor reload. |
| `cursor_mode` | `keep_widget` | Preserve distance from the nearest bar edge after widget scrolling; `relative` preserves normalized monitor position; `disabled` turns correction off. |
| `invert_scroll` | `false` | Reverse this widget's up/down mapping without changing system touchpad settings. |

The minimum, maximum, and reset settings accept scale factors from `0.5` to `4.0`. The default candidate range is `1.0` through `2.5`.

## Notes

The plugin calculates valid scales for each monitor's current physical mode and transform. It uses Hyprland's 1/120 fractional grid and rejects candidates whose logical dimensions are invalid. It sends full-precision scale values, preserves the monitor's mode and other reported properties, then queries `hyprctl monitors -j` to verify the result. The bar and panel display confirmed applied scale; they show a pending or unavailable state while confirmation is outstanding. A failed change attempts to restore the previous scale.

The service subscribes to compositor events for external scale changes, reloads, and monitor changes. It does not poll while idle. It starts `hyprctl` only for a user action or relevant event. Optional persistence writes `scales.json` in Noctalia's plugin data directory after a confirmed change. Runtime-only mode does not write scale preferences. Noctalia's own settings remain in Noctalia's settings file. The plugin makes no network calls.

When a monitor reports a serial number, preferences use its make, model, and serial. Otherwise they fall back to description and connector; moving a serial-less display to another port can affect which saved scale is restored. The Noctalia 5.8.0 plugin API does not expose an individual bar widget rectangle, so cursor correction uses the bar surface edge or normalized monitor position. It cannot guarantee that the pointer remains over the widget in every bar layout. If the pointer deliberately moves away before correction, the plugin cancels it.

Only Noctalia 5.8.0 with Hyprland 0.57.2 on the development ARM64 host has been exercised end to end. x86_64 hosts, rotated displays, vertical bars, and physical external-monitor hotplug have not been independently validated for this release. Earlier development builds triggered native Noctalia crashes during bar recreation; the current local behavior was accepted after repeated callback tests and manual use, but the native stack frames could not be symbolized. If a crash recurs, disable the plugin and report the Noctalia version, Hyprland version, and coredump metadata.

Other display-management plugins can change resolution, arrangement, brightness, and many compositor settings. Display Scale focuses on immediate valid scaling from a percentage bar widget and a compact panel. It does not rewrite Hyprland's configuration. Two plugins that restore monitor layouts or scales may override each other's runtime changes.

## Troubleshooting

- If the widget is unavailable, check that `hyprctl` works in the Noctalia session and run `noctalia plugins lint /path/to/display-scale`.
- If a requested scale is rejected, check `hyprctl -j monitors` and `hyprctl -j configerrors`; the panel displays the plugin's last error.
- If a touchpad gesture moves the pointer out of the widget, try a different `cursor_mode` or adjust the widget's bar position. The `invert_scroll` setting affects direction only.
- Reload Noctalia after a manifest update so changed default settings take effect.

## Uninstall

Remove `janhaverkamp/display-scale:widget` from every bar in Noctalia's bar editor, then disable **Display Scale** in Plugins settings. Optionally remove its `scales.json` from Noctalia's plugin data directory. Removing the plugin does not change `hyprland.lua`; Hyprland's own monitor configuration takes effect on its next reload.
