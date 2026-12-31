# Cava Wallpaper

Draws a live cava audio spectrum along the bottom of the desktop, behind
normal windows and above the wallpaper, in the active Noctalia palette. A bar
button opens a settings panel that previews every change live.

## Plugin

| Field | Value |
| --- | --- |
| ID | `faminec/cava-sides` |
| Entries | Bar widget: `widget`; panel: `panel`; layer: `spectrum`; service: `runtime` |

## Requirements

- **`cava`** on `PATH`, built with PipeWire support. Capture uses `method = pipewire` with `source = auto` (the monitor of the default output).
- **`cc`** and **`make`** to build the native frame renderer from `native/spectrumd.c` on first use (C11 compiler and libm only).
- A Wayland compositor with wlr-layer-shell (Hyprland, Niri, Sway, ...). The visualizer is a bottom-layer, click-through surface, so normal windows stay above it and fullscreen windows cover it.

## Usage

1. Add the **Cava Wallpaper** bar widget (`widget`) from the bar's widget picker. Click it to open the settings panel attached to the bar.
2. Or toggle the panel from anywhere:

   ```sh
   noctalia msg panel-toggle faminec/cava-sides:panel
   ```

3. The spectrum strip appears automatically on every output. Its colours follow the active palette (`primary` and `primary_container`), so changing the wallpaper or light/dark mode recolours it live.
4. **Pause** hides the strip and stops audio capture; **Resume** brings it back. Every other control applies live and is saved automatically.

## Settings

The panel is the configuration UI and the only declared manifest setting is
the bar widget's `glyph`. Panel controls are saved in the plugin data
directory (`tuning.json`) and take effect immediately:

| Setting | Default | Description |
| --- | --- | --- |
| Number of bars | `160` | Bars across the output, 20–320. cava always captures at a fixed resolution and the renderer folds it down. |
| Max height | `360 px` | Tallest bar at full level, 60–800. |
| Bar fill | `50%` | Fraction of each bar slot filled by the bar, 10–100%. |
| Corner radius | `4 px` | Rounded corners on bars and peak caps, 0–20. |
| Bottom margin | `0 px` | Gap between the bars and the bottom edge of the output, 0–300. |
| Side margin | `24 px` | Gap at the left and right edges, 0–400. |
| Sensitivity | `1.5` | Visual gain applied after capture, 1–40. Raise it for quiet sources. |
| Opacity | `85%` | Bar opacity, 5–100%. |
| Mirror spectrum | on | Low frequencies at both edges and highs in the centre; off puts lows on the left. |
| Peak caps | on | Short marks that hang above recent peaks. |
| Cava sensitivity | `130` | cava's own input sensitivity, 10–300. Changing it restarts cava after a short debounce. |
| Framerate | `30 fps` | Capture and render frame rate, 15–60. Lower uses less CPU; changing it restarts cava. |
| Silence cutoff | `1.2` | Raw cava values below this count as silence, 0–10. |
| Smoothing | `25%` | How much each bar falls back per frame, 0–90%. Higher is slower. |

The bar widget declares one setting:

| Setting | Type | Default | Description |
| --- | --- | --- | --- |
| `glyph` | glyph | `chart-bar` | Icon shown in the bar for the settings button. |

## IPC

Toggles the settings panel, the same as clicking the bar widget:

```sh
noctalia msg plugin faminec/cava-sides:widget all toggle
```

## Notes

- **Processes:** on first run the service runs `make -C native` to compile
  `native/spectrumd.c` into `<plugin dir>/bin/cava-spectrum`. The service
  supervises that renderer; the renderer spawns `cava -p <data
  dir>/cava.conf` and restarts it after a short debounce when cava
  sensitivity/framerate change, or when it exits. cava captures the monitor of
  the default audio output through PipeWire; nothing is recorded or stored.
- **Files:** the plugin data directory (`noctalia.pluginDataDir()`, e.g.
  `~/.local/state/noctalia/plugins/data/faminec/cava-sides/`) holds
  `tuning.json`, `cava.conf`, `runtime.conf`, the `paused` marker, and
  `stream.sock`. Temporary `.tmp` siblings are used for atomic replacement.
  The socket is created with mode 0600 inside the plugin data directory and
  only accepts same-user peers. The renderer writes only the compiled binary
  `<plugin dir>/bin/cava-spectrum` in the plugin directory.
- **Cleanup:** disabling or uninstalling the plugin stops the service, its
  supervised renderer and layer, and cava. The plugin data directory is kept
  by Noctalia so settings survive reinstall; delete it to reset. The binary
  is rebuilt from source on the next enable when missing.
- **Rendering:** the native renderer draws the bars on the CPU and sends RGBA
  frames through `ui.pixelStream` over sealed memfd buffers. Frame requests
  stop while the spectrum is idle, and pausing stops both renderer frames and
  cava.
- **Network:** none.
- **Compositor layer:** the layer surface has namespace
  `noctalia-plugin:faminec/cava-sides:spectrum` and reserves no exclusive
  zone, so bars and other panels are unaffected.
