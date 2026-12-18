# Dux Icons

Configure, preview, and regenerate the dynamic [Dux Icons](https://github.com/duxlabs-dev/dux-icons) theme directly inside Noctalia, with automatic rebuilds whenever your active Noctalia Material palette changes.

## Plugin

| Field | Value |
| --- | --- |
| ID | `binido/dux-icons` |
| Entries | Bar widget: `widget`; panel: `panel`; shortcut: `shortcut`; service: `sync` |

## Requirements

- `dux-icons` installed and available on `PATH` (for example from AUR on Arch Linux or built from `github.com/duxlabs-dev/dux-icons`).
- `gsettings` on `PATH` (provided by `glib2`) for detecting the active icon theme and applying it when you click **Activate theme**.
- `python3` (with Pillow / `python-pillow`) and `rsvg-convert` (from `librsvg`) on `PATH` for per-app tile modes (**Edge Match**, **App Tonal**, and **Ring**). Plain **Theme** mode runs `dux-icons` directly without invoking Python.

## Usage

Open the configuration panel from the Control Center tile (add **Dux Icons** under Settings -> Control Center shortcuts), from the optional bar button (add the **Dux Icons** widget from the bar widget picker), or via IPC:

```sh
noctalia msg panel-toggle binido/dux-icons:panel
```

Inside the panel:

1. **Current theme preview** shows real generated SVG icons (folders, file types, and installed apps) from the target icon directory along with the resolved tile and glyph colors. If the active desktop icon theme does not match the target directory name, an inline banner offers an explicit **Activate theme** button.
2. **Style** configures `--shape` (squircle, circle, rounded, square, hexagon, cookie, clover), `--app-style` (color, tinted, themed, monochrome, glass), `--files-style` (standard, color), and surface finishes (`--gradient`, `--highlight`, `--shadow`, `--finish-strength`).
3. **Colors** lets you pick the **App tile coloring** mode (**Theme**, **Edge Match**, **App Tonal**, or **Ring** — plus logo sampling, saturation, and lightness controls), follow live Noctalia Material palette roles (`primary`, `on_primary`, etc.) or pick fixed hex overrides via Noctalia's color picker (`--tile`, `--glyph`, optional `--back`), and optionally point `--tiles` at a custom JSON file.
4. **Advanced** exposes every remaining `dux-icons` CLI flag: `--auto-cutout`, `--initials`, `--optical-size`, `--plate-bleed`, `--small-sizes`, `--symbolic`, `--folder-colors`, `--own-tile`, `--own-tone`, `--min-raster`, `--inherits`, `--name`, and `--out`.
5. **Command** toggles an inline view of the exact `dux-icons` CLI invocation that will run, with a **Copy** button for full transparency and reproducibility.
6. **Save & Regenerate** saves your configuration and runs an atomic rebuild. **Auto-sync** in the header controls whether the background service automatically rebuilds when Noctalia's active palette changes.

## Settings

These manifest settings are available in Noctalia Settings under the **Dux Icons** plugin entry (all icon-generation options live inside the plugin panel and are persisted in the plugin's data directory):

| Setting | Type | Default | Description |
| --- | --- | --- | --- |
| `poll_interval_ms` | `int` | `2000` | How often (in milliseconds, `500`-`60000`) the background `sync` service checks whether Noctalia's active palette changed when **Auto-sync** is enabled. |
| `notify_on_rebuild` | `bool` | `true` | Whether to show a desktop notification when a rebuild succeeds or fails. |

## IPC

The background `sync` service handles two IPC events for keybinds, scripts, or Noctalia hooks:

```sh
noctalia msg plugin binido/dux-icons:sync all rebuild
```

Triggers an immediate serialized rebuild using the saved plugin configuration and current Noctalia colors.

```sh
noctalia msg plugin binido/dux-icons:sync all activate-theme
```

Sets the target `dux-icons` theme directory name as the active desktop icon theme via `gsettings` and GTK 3/4 `settings.ini`.

## Notes

- **Network:** None. This plugin makes zero network requests and runs entirely offline.
- **Files written:**
  - `<NOCTALIA_STATE_HOME>/plugins/data/binido/dux-icons/config.json` (your panel configuration), plus `tile-seeds.json` (mtime/size cache of sampled app logos) and `generated-tiles.json` when using **Edge Match**, **App Tonal**, or **Ring**.
  - The target icon theme directory (default `$XDG_DATA_HOME/icons/dux-icons`). Builds run in a sibling staging directory (`.dux-icons-stage-<timestamp>`) and swap atomically so an interrupted build never leaves a broken icon theme. `scalable/apps` is rotated to `scalable/apps-<timestamp>` (with a relative `scalable/apps` symlink and updated `index.theme`) so Noctalia's dock immediately drops cached icon surfaces.
  - Only when you explicitly click **Activate theme** or call the `activate-theme` IPC event: `gsettings` key `org.gnome.desktop.interface icon-theme`, `$XDG_CONFIG_HOME/gtk-3.0/settings.ini`, and `$XDG_CONFIG_HOME/gtk-4.0/settings.ini` (`gtk-icon-theme-name` under `[Settings]`, preserving all other keys).
- **Processes spawned:**
  - `dux-icons` invoked directly via an argv array (no shell interpolation).
  - `python3 -B bin/tiles.py` (which invokes `dux-icons --dump-sources` and `rsvg-convert` for SVG icons) only when **Edge Match**, **App Tonal**, or **Ring** is selected without a manual `--tiles` file.
  - Standard coreutils `mv`, `ln`, and `rm` (direct argv arrays with `--`) for atomic staging swap, `scalable/apps` cache-busting symlink, and cleanup of staging/previous build directories.
  - `gsettings` (`get` on panel open and `set` only on explicit activation).
