# Submap Hints

Shows a bar with the available keys while an Umbriel submap is active, so you don't have to
remember every bind. The bar is built from your keybinds automatically, or from text you write yourself.

![Submap Hints showing the layouts submap](screenshots/example.png)

## Plugin

| Field | Value |
| --- | --- |
| ID | `deep4lpha/submap-hints` |
| Entries | Service: `service`; layer: `bar` |

## Requirements

- `umbriel` on `PATH`, running as the current compositor. The plugin does nothing on other compositors.
- A Noctalia version with plugin API 54 or newer.

## Usage

Enable the plugin in Settings > Plugins, or run:

```sh
noctalia msg plugins enable deep4lpha/submap-hints
```

Enter any Umbriel submap and the bar appears on the focused screen. It hides when you leave the submap.

By default, every submap gets a bar built from its Umbriel keybinds. To use your own text for a
submap, open Settings > Plugins > Submap Hints (gear icon) and add an entry to **Submap hints**.
For a submap called `layouts`, use `layouts` as the key and this as the value:

```
[A] Scrolling [S] Master [D] Dwindle [F] Stacking [Esc] Cancel
```

The key must match the submap name in Umbriel exactly. `[X]` is drawn as a key badge; everything
else is plain text.

## Settings

| Setting | Type | Default | Description |
| --- | --- | --- | --- |
| `submaps` | `string_map` | `{}` | Your own text for each submap name. Replaces the automatic bar for that submap. |
| `auto` | `bool` | `true` | Build a bar from the Umbriel keybinds for submaps without their own text. When off, only submaps listed in `submaps` show a bar. |
| `position` | `select` | `bottom` | Where the bar appears: `top`, `center` or `bottom`. |
| `show_name` | `bool` | `false` | Show the submap name at the start of the bar. |
| `min_width` | `int` | `600` | Minimum bar width in pixels. The bar grows when the text needs more room. |
| `height` | `int` | `40` | Minimum bar height in pixels. The bar grows when the hints wrap onto more rows. |
| `margin_bottom` | `int` | `10` | Gap in pixels to the top or bottom edge, whichever `position` uses. Not used in the center. |
| `radius` | `int` | `12` | Corner radius of the bar in pixels. |
| `badge_radius` | `int` | `6` | Corner radius of the key badges and the submap name in pixels. `0` is square. |
| `font_size` | `int` | `14` | Text size. |
| `opacity` | `double` | `1.0` | Background opacity, from `0.0` to `1.0`. |

The same settings can be written in Noctalia's `config.toml`. Values changed in Settings take
precedence over this file.

```toml
[plugin_settings."deep4lpha/submap-hints"]
auto = true
position = "bottom" # or "top", "center"
min_width = 600
height = 40
margin_bottom = 10

[plugin_settings."deep4lpha/submap-hints".submaps]
layouts = "[A] Scrolling [S] Master [D] Dwindle [F] Stacking [Esc] Cancel"
resize = "[H] Narrower [L] Wider [Esc] Done"
```

## Notes

- The plugin follows Umbriel's `submap` events and runs `umbriel config get keybinds` when you enter
  a submap that has no text of its own. It makes no network requests and writes no files.
- Automatic hints are sorted by key, not by their order in the Umbriel config, and long actions are shortened.
- The bar only displays hints and is not clickable.

### Hide from screenshots and capture

You can configure Umbriel to hide the bar from screenshots and screen capture like this:

```toml
[[layer_rule]]
match.namespace = "submap-hints:bar$"
block_capture = true
```
