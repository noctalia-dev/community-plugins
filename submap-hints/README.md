# Submap Hints

Shows a bar at the top, center or bottom of the focused screen while an Umbriel submap is active.
Needs Umbriel and a Noctalia version with plugin API 54 or newer.

If you have a submap called `layouts` and define following value for `layouts` key in plugin setting:
```
[A] Scrolling [S] Master [D] Dwindle [F] Stacking [Esc] Cancel
```

then using submap will spawn a small layer with hints you defined above:

![Submap Hints showing the layouts submap](screenshots/example.png)

## Install

1. Put this folder at `~/.local/share/noctalia/plugins/submap-hints/`.
2. Run `noctalia msg plugins enable local/submap-hints`.

## Configure

Every submap gets a bar built from its Umbriel keybinds. Add your own text for a submap to
replace the automatic one, or set `auto = false` to show only the submaps you listed.

Use Settings > Plugins > Submap Hints (gear icon), or Noctalia's `config.toml`:

```toml
[plugin_settings."local/submap-hints"]
auto = true
position = "bottom" # or "top", "center"
min_width = 600
height = 40
margin_bottom = 10 # gap to the top or bottom edge; not used in the center

[plugin_settings."local/submap-hints".submaps]
layouts = "[A] Scrolling [S] Master [D] Dwindle [F] Stacking [Esc] Cancel"
resize = "[H] Narrower [L] Wider [Esc] Done"
```

The name on the left must match the submap name in Umbriel exactly. `[X]` is drawn as a
key badge; everything else is plain text. Values changed in Settings take precedence over `config.toml`.

## Hide from screenshots and capture
You can configure Umbriel to hide the submap bar from screenshots or screen capture like this:

```toml
[[layer_rule]]
match.namespace = "submap-hints:bar$"
block_capture = true
```
