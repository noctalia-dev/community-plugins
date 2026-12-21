# Widget Maker

Build custom desktop overlays and widgets for Noctalia using all built-in Tabler icons, custom images, any installed or custom font, live system data tokens, and 8 built-in presets including **Swiss Lab (I-Shell)**.

## Plugin

| Field | Value |
| --- | --- |
| ID | `ishan0121/widget-maker` |
| Entries | Bar widget: `bar`; desktop widget: `widget`; panel: `studio`; layer: `overlay`; service: `service` |

## Requirements

- `python3` — used asynchronously to search and paginate `/usr/share/noctalia/assets/fonts/tabler.json` without blocking Noctalia's Luau UI thread.
- `fc-list` — used to discover installed system font families for the font dropdown (optional; falls back to built-in quick font choices if unavailable).

## Usage

Open the Widget Maker Studio panel from the `bar` widget (`artboard` icon) or via IPC:

```sh
noctalia msg panel-toggle ishan0121/widget-maker:studio
```

Inside **Widget Maker Studio**:

- **Presets** — Click any preset card to preview it, click **Use** to apply it to your desktop overlay, **Edit** to customize it in the Builder, or create/duplicate/delete custom presets.
- **Builder** — Click elements directly on the 16:9 canvas to select them, snap elements to the 3×3 anchor grid, nudge X/Y offsets, adjust opacity/size/font/colors, toggle **Preview on Desktop**, and click **Save & Apply** to persist.
- **Icons & Fonts** — Browse and search all Noctalia Tabler icons (with category filter and pagination), pick an installed font family, or load a custom `.ttf`/`.otf` font file via `noctalia.loadFont`.
- **Data Tokens** — Browse live `{{token}}` bindings for time/date, display/monitor specs, CPU, RAM, GPU, VRAM, swap, load, network, disk, host/session, and media playback.

To place a preset as a draggable tile instead of the full-screen overlay, add the `widget` (`[[desktop_widget]]`) entry in Noctalia's desktop widget editor and set its `preset_id`.

## Built-in Presets

1. **Swiss Lab (I-Shell)** *(default)* — Full-screen wallpaper overlay with 4-corner L-shaped registration marks, top-left host/compositor/display badge, top-right monitor specs, bottom-left status strip, and bottom-right editorial clock with date and uptime.
2. **Minimal Rule Clock** — Clean bottom-right clock with hairline accent rule.
3. **Display Spec Overlay** — Minimalist top-right monitor spec card.
4. **System HUD** — Bottom-left CPU/RAM/Disk progress bars and network/load readout.
5. **Cyber Frame** — Bold 4-corner frame with monospace telemetry in every corner.
6. **Editorial Poster** — Centered Swiss magazine clock poster.
7. **Now Playing** — Bottom-left media track/artist overlay with top-right clock.
8. **Compact Stat Tile** — Dense card designed for Noctalia's `[[desktop_widget]]` slot.

## Settings

| Setting | Type | Default | Description |
| --- | --- | --- | --- |
| `respect_desktop_widgets` | `bool` | `true` | Hide the `overlay` layer automatically when Noctalia's persistent `desktop_widgets.enabled` setting is turned off. |
| `overlay_enabled` | `bool` | `true` | Show or hide the full-screen desktop overlay. |
| `active_preset` | `string` | `"swiss-lab"` | Preset ID rendered on the desktop overlay. |
| `gpu_monitoring` | `bool` | `false` | Enable live GPU usage, temperature, and VRAM tokens (may wake discrete GPUs). |
| `refresh_ms` | `int` | `2000` | Telemetry polling interval in milliseconds (`500`–`10000`). |
| `show_seconds` | `bool` | `false` | Include seconds in clock tokens and update every second. |
| `use_24h` | `bool` | `true` | Format clock tokens in 24-hour time instead of 12-hour time. |
| `custom_font_path` | `string` | `""` | Optional absolute or plugin-relative path to a `.ttf` or `.otf` font loaded via `noctalia.loadFont`. |

### Desktop Widget Settings (`widget`)

| Setting | Type | Default | Description |
| --- | --- | --- | --- |
| `preset_id` | `string` | `"compact-dashboard"` | Built-in or custom preset ID to render inside the tile. |
| `show_background` | `bool` | `true` | Render a container background behind the tile elements. |
| `background_color` | `color` | `"surface_container/0.86"` | Theme color role or hex color for the tile background. |
| `corner_radius` | `int` | `12` | Background corner radius in pixels (`0`–`48`). |
| `padding` | `int` | `16` | Inner tile padding in pixels (`0`–`64`). |

## Notes

- **Files read/written:** Reads `/etc/hostname`, `/etc/os-release`, `/proc/uptime`, `/proc/sys/kernel/osrelease`, and `/usr/share/noctalia/assets/fonts/tabler.json`. Saves custom presets and active overlay state to `<pluginDataDir>/presets.json`.
- **Spawned processes:** Runs `python3` to query `tabler.json` asynchronously and `fc-list` to list installed font families. No network requests are made.
- **Screen space:** The `overlay` layer sets `exclusive_zone = 0` so it respects bars and panels that reserve screen space.
- **Desktop Widgets toggle:** `overlay` follows the persistent `desktop_widgets.enabled` setting; runtime-only IPC toggles (`noctalia msg desktop-widgets-toggle`) are not exposed to Luau plugins.
- **Panel positioning:** Noctalia plugin panels do not expose drag-to-move positioning or raw pointer-drag callbacks, so Studio opens as a centered floating panel (`1040×780`).
