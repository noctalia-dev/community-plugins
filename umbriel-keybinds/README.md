# Umbriel Keybinds

Browse every keybinding in your Umbriel config from one clean, read-only panel.
Shortcuts keep the groups and order you set in Umbriel Settings, with live search,
collapsible cards, and optional scanning of included config files.

## Plugin

| Field | Value |
| --- | --- |
| ID | `soul/umbriel-keybinds` |
| Entries | Bar widget: `bar`; panel: `panel` |

## Requirements

- [Umbriel](https://github.com/noctalia-dev/umbriel) with a `config.toml`.
- Umbriel Settings is optional. When it is present, its saved config path and
  keybind groups are used automatically.

## Usage

- Add the **Umbriel Keybinds** widget to your bar, then click the keyboard icon.
- Or open the panel from a shortcut or terminal:

```sh
noctalia msg panel-toggle soul/umbriel-keybinds:panel
```

The panel caches its last read, so reopening it is instant. On open it checks
the config, any included files, the config path setting, and whether include
scanning is enabled; if any of them changed, it re-reads the whole config. Use
refresh to bypass the cache and force a full read without closing the panel;
refresh also clears cached plugin manifest lookups. Search by key chord,
action text, program, or group name, and click a group header to collapse it.

## Settings

| Setting | Type | Default | Description |
| --- | --- | --- | --- |
| `config_path` | `file` | empty | Config file to read. Leave empty to find it automatically. |
| `scan_includes` | `bool` | `false` | Also read files listed under `[include]` and `[include.optional]`. |
| `card_columns` | `int` | `2` | Number of group-card columns, from 1 to 3. |
| `optimize_column_heights` | `bool` | `true` | Balance card columns by height instead of splitting groups evenly. |
| `row_columns` | `int` | `1` | Number of shortcut columns inside each card, from 1 to 2. |
| `wrap_text` | `bool` | `true` | Wrap long actions and split crowded key chords onto two lines. |
| `compact_entries` | `bool` | `true` | Use tight spacing between shortcuts. Turn off for more padding. |

If `config_path` is empty, the plugin uses the first config it finds:

1. The path saved by Umbriel Settings.
2. `$XDG_CONFIG_HOME/umbriel/config.toml`, then
   `~/.config/umbriel/config.toml`.
3. Each `$XDG_CONFIG_DIRS` entry (default `/etc/xdg`).
4. `/usr/share/umbriel/config.toml`.

## Notes

- **Read-only.** The plugin never writes, moves, or deletes your config, included
  files, or desktop entries. Its only write is the cache described below.
- Shortcuts are grouped like Umbriel Settings. Empty groups are hidden, and any
  shortcuts without a group appear under **Ungrouped**.
- Consecutive numbered shortcuts are shown as a range, such as
  `Switch to workspace 1 - 9`.
- Icons are chosen locally from each action, app, or installed plugin manifest;
  nothing is downloaded. Unknown actions use a keyboard icon, and spawned
  programs with no matching desktop entry use a generic app icon.
- **No commands are run.** Actions and programs are only displayed; the plugin
  never spawns them or launches their desktop entries.
- Includes are applied in Umbriel's order — required includes, then optional
  includes — and the including file is applied last, so later values win.
- Separate Umbriel `--overrides` TOML files are not read; the plugin reads the
  main config and its `[include]` / `[include.optional]` files only.
- Missing includes, parse errors, include cycles, file limits, and the total size
  budget appear as warnings in the panel. Include scanning stops after 64
  attempted paths, 50 accepted files, or 4 MiB total (including the main config);
  extra entries are skipped with one warning.
- The shortcut list scrolls inside the panel, so large configs stay usable.
- The plugin does not poll in the background. It checks for changes when the
  panel opens and re-reads the whole config if anything it depends on changed;
  refresh bypasses the cache and forces a full read.
- The only persistent file written is `keybinds-cache.json` in the plugin's own
  data directory; a temporary file is renamed into place when it is updated. The
  cache is best-effort: it stores a projected copy of the result, write failures
  are logged and ignored, and the cache never touches your config, included
  files, or desktop entries.
- Panel open, refresh, and config reload clear cached plugin manifest lookups,
  so newly installed or edited plugin icons appear without reloading the plugin.
- The `.desktop` icon index is built once per plugin runtime. New, removed, or
  edited desktop entries appear after a plugin reload; panel refresh and config
  reload do not rescan desktop directories.
