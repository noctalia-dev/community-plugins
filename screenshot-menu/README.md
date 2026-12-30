# Screenshot Menu

A small screenshot chooser for Noctalia. Click a tile (or use the keyboard)
and Noctalia's own screenshot backend takes over.

![Screenshot Menu panel](screenshots/panel.webp)

## Plugin

| Field | Value |
| --- | --- |
| ID | `crian/screenshot-menu` |
| Entries | Bar widget: `button`; panel: `panel` |

## Requirements

`noctalia` (the shell itself) and `sleep` from coreutils. Both are already on
`PATH` in a normal setup.

Region, whole-monitor and frozen-screen capture need
`wlr-screencopy-unstable-v1` from the compositor; window capture needs
`ext-image-copy-capture-v1` and
`ext-foreign-toplevel-image-capture-source-manager-v1` instead. Stock KWin
provides neither, so Noctalia reports capture unavailable there - use Plasma's
own tools.

## Usage

No extra tools needed. The plugin only runs `noctalia msg screenshot-*`, so
saving, clipboard, annotation and freeze behaviour come from your
`[shell.screenshot]` settings.

The easiest way in is the bar widget: add it under Settings → Bar. Left click
opens the panel, right click opens the widget actions menu where you can rebind
it. In the config it is the entry `crian/screenshot-menu:button`.

You can also open the panel directly:

```sh
noctalia msg panel-toggle crian/screenshot-menu:panel
```

or bind it, for example to Print in `~/.config/umbriel/config.toml`:

```toml
"Print" = { action = "spawn noctalia msg panel-toggle crian/screenshot-menu:panel", repeat = false }
```

The panel opens with keyboard focus. Arrow keys and Tab move between tiles,
Enter or Space takes the screenshot, Escape closes the menu. The delay row
under the tiles shows the current capture delay; its buttons or the `-`/`+`
keys change it in 1 s steps, and the value is saved to `delay_s` when the
panel closes.

## Tiles

| Tile | Command |
| --- | --- |
| Region | `screenshot-region` |
| Region + annotate | `screenshot-region --annotate` |
| Whole monitor | `screenshot-fullscreen` |
| Window | `screenshot-window` |
| Freeze screen + annotate | `screenshot-annotate` |

Two more exist but are off by default: `monitor-pick`
(`screenshot-fullscreen pick`) and `region-freeze`
(`screenshot-region --freeze-screen`). Labels follow the shell language.

## Settings

| Setting | Default | What it does |
| --- | --- | --- |
| `actions` | the five tiles above | Tile ids to show, in order: `region`, `region-annotate`, `monitor`, `window`, `freeze-annotate`, `monitor-pick`, `region-freeze` |
| `extra_flags` | empty | Appended to every screenshot command, e.g. `--freeze-screen` or `--directory "~/My Pictures"`. Quote values with spaces. `~` is expanded at the start of a value and after `=` |
| `capture_delay_ms` | `80` | Safety margin in ms after the menu has closed, before the capture starts |
| `delay_s` | `0` | Extra delay in seconds on top of the margin, up to 60. Use it to prepare a scene; from 1 s on, a notification announces the capture. Can also be adjusted in the panel, which writes the value back here |

Changing the tiles from the command line:

```sh
noctalia msg config-set 'plugin_settings."crian/screenshot-menu".actions' '["window", "region-annotate", "monitor"]'
noctalia msg config-reload
```

To add your own tile, add an entry to `CATALOG` in `panel.luau` (glyph,
translation keys, command, flags), put its id into `actions`, and add the
translation keys to `translations/en.json`. Edits to `.luau` files hot-reload,
manifest changes need `config-reload`.

## Notes

- The menu is closed before the capture starts (`onClose`), so it never shows
  up in the screenshot. There's no timer in the plugin API, so both delays add
  up to one `sleep` process.
- If a screenshot command fails or can't be started, you get a notification
  and a line in `noctalia.log`.
- Escape is handled by the shell, which is why it's not in `capture_keys`.
- No network access; the only file the plugin writes is the screenshots
  Noctalia saves. Panel delay changes go through `noctalia msg config-set`.
- Built for plugin API 43 (Noctalia 5.4 or newer) and tested on Umbriel with
  Noctalia 5.8.0. The tiles rely on the capture protocols above, so what works
  depends on the compositor.

## License

MIT, see [LICENSE](LICENSE).
