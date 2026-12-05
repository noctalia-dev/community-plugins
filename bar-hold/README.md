# Bar Hold

A bar widget that pins a bar in place. While the target bar uses smart
auto-hide, the pin glyph is dim; clicking it turns the hide mode off so the
bar stays always visible, and the pin lights up. Clicking again re-enables
smart auto-hide.

Useful for a bottom bar that should usually get out of the way but sometimes
needs to stay put while you arrange windows.

## Plugin

| Field | Value |
| --- | --- |
| ID | `tomaswade/bar-hold` |
| Entries | Bar widget: `pin`; service: `watcher` |

## Requirements

Install `noctalia` on `PATH` (the running shell binary itself — the plugin
writes the new value through `noctalia msg config-set`, which validates it,
persists it to `settings.toml`, and hot-reloads). Reading the target bar's
state uses the native `noctalia.getSetting()` API and spawns no process.

## Usage

Reference the widget by its full name in any regular bar's widget list:

```toml
[bar.default]
start = [ "launcher", "workspaces", "tomaswade/bar-hold:pin" ]
```

The pin usually lives on a regular bar (for example the top bar) and controls
another bar. By default it targets the bar named `dock`
(`bar.dock.smart_auto_hide`), so the example above pins a bar defined as
`[bar.dock]` — not `bar.default` itself. To control a different bar, override
`config_path` with that bar's hide key:

```toml
[plugin_settings."tomaswade/bar-hold"]
config_path = "bar.bottom.smart_auto_hide"
```

(The override can also be set from the Noctalia settings GUI.)

- Dim pin: the target bar is in smart auto-hide mode.
- Lit pin (accent color): the bar is pinned and always visible.
- Click to toggle; a desktop notification confirms each change.
- A bar running both `smart_auto_hide` and `auto_hide` cannot be pinned:
  clearing smart auto-hide alone would leave the bar hiding through
  `auto_hide`. The pin reports that configuration as unsupported instead of
  lighting up.
- The widget checks the setting every 2 seconds, so external changes (for
  example from the settings GUI) are reflected automatically.

## Settings

| Setting | Type | Default | Description |
| --- | --- | --- | --- |
| `config_path` | `string` | `bar.dock.smart_auto_hide` | Config path of the boolean to toggle. Point it at any bar's `smart_auto_hide` or `auto_hide` key. |
| `glyph` | `glyph` | `pin-filled` | Glyph shown on the bar |
| `pin_color` | `color` | `primary` | Color of the pin while pinned |

## Notes

The toggle writes through `noctalia msg config-set`, which validates the value,
persists it to `settings.toml`, and hot-reloads — the change survives restarts.
Reads go through `noctalia.getSetting()`, so the 2-second poll runs without
spawning a process.
