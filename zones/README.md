# Umbriel FancyZones

FancyZones-style window snapping for the Umbriel compositor: drag windows into
grid zones, build custom layouts with a visual editor, and switch layouts from a
bar widget or hotkeys.

## Plugin

| Field | Value |
| --- | --- |
| ID | `umbriel-fz/zones` |
| Entries | Bar widget: `zones`; panel: `zones-panel`; service: `bridge`; layers: `overlay`, `editor` |

## Requirements

This plugin is the Noctalia (Luau) front-end for the **`umbriel-fz` daemon**, a
separate Rust program that performs the actual window snapping. The plugin does
**not** shell out to any external command and does **not** start the daemon for
you; it talks to an already-running daemon through a file mailbox (see Notes).

Install and run the daemon from
[umbriel-fancy-zones](https://github.com/RubensRainelli/umbriel-fancy-zones):

```sh
./integration/install.sh        # installs umbriel-fz + fzctl to ~/.local/bin
```

or build it yourself with `cargo build --release` in `daemon/`. The daemon must
be running for the plugin to work.

- Compositor: **Umbriel** (Wayland). Tested on Umbriel 1.1.0.
- Noctalia 5.8.0 or newer (`plugin_api = 61`).

## Usage

Add the bar widget to your Noctalia configuration:

```toml
[widget.zones]
type = "umbriel-fz/zones:zones"

[bar.default]
end = [ ..., "zones" ]
```

Click the widget (or run the IPC command below) to open the control panel, where
you can:

- apply a layout to the focused window,
- apply a layout as the default preset for all workspaces,
- switch the current workspace's layout mode,
- open the visual zone editor to create a custom layout.

Open the control panel with:

```sh
noctalia msg panel-toggle umbriel-fz/zones:zones-panel
```

## Settings

| Setting | Type | Default | Description |
| --- | --- | --- | --- |
| `osd_on_layout_change` | `bool` | `true` | Show an on-screen display when the active layout changes. |

## IPC

The daemon pushes events to the plugin through the always-alive `bridge`
service:

```sh
noctalia msg plugin umbriel-fz/zones:bridge all <event> [payload]
```

## Notes

- **Filesystem writes:** the plugin writes request files to a mailbox directory
  (`$XDG_RUNTIME_DIR/umbriel-fz/mailbox/`, override with `UMBRIEL_FZ_MAILBOX`)
  to send commands to the daemon, and polls that directory for responses. It
  writes nowhere else.
- **No network access:** the plugin makes no network calls.
- **No spawned processes:** the plugin does not spawn any process; the daemon is
  started and managed by the user.
- **No remote code:** all logic ships in this repository.
- **License:** PEFL v1.0 (a custom, non-OSI license). Free for personal,
  educational and non-profit use; corporate use requires written authorization
  and a fee. See `LICENSE`.
