# Aerox 5 Wireless

Shows your SteelSeries Aerox 5 Wireless battery in the Noctalia bar. Click it to change the mouse's DPI, polling rate, timers and lighting.

## Plugin

| Field | Value |
| --- | --- |
| ID | `kingrecycle/aerox5-wireless` |
| Entries | Bar widget: `bar`; panel: `panel`; service: `service` |

## Requirements

- A SteelSeries Aerox 5 Wireless on its 2.4 GHz dongle. Other mice aren't supported.
- `python3`, which runs the battery reader that comes with the plugin.
- `rivalcfg` ([rivalcfg on GitHub](https://github.com/flozz/rivalcfg)), to change the mouse's settings. The battery display works without it.
- Access to the dongle for your user. rivalcfg's udev rules give it. Run `sudo rivalcfg --update-udev` once to install them.

## Usage

Add the Aerox 5 Wireless widget to your bar in Noctalia's settings. It shows the battery percent:

- The color changes at 50% and again at 20%.
- A charging icon shows while it charges.
- A moon means the mouse is asleep. It keeps showing the last level.
- `?` means the dongle isn't plugged in.

Click the widget to open the panel, or run:

```sh
noctalia msg panel-toggle kingrecycle/aerox5-wireless:panel
```

In the panel you can change:

- DPI presets, or one fixed DPI
- Polling rate
- Sleep timer and LED dim timer
- Lighting: Off, Reactive only, Custom zones or Rainbow cycle
- Reactive, which flashes a color each time you click

Changes reach the mouse right away and stay after you turn it off. For a color, pick one from the list or type a name or hex code, like `red` or `#ff0000`, and press Enter.

## Settings

Open them with the gear button in the panel.

| Setting | Type | Default | Description |
| --- | --- | --- | --- |
| `poll_interval` | `int` | `120` | Battery check interval. Seconds between battery checks while the mouse is awake, 30 to 300. |
| `rivalcfg_path` | `string` | `rivalcfg` | rivalcfg path. Use the full path, like `~/.local/bin/rivalcfg`, if Noctalia can't find it. |

## Notes

- The controls gray out while the mouse is asleep or the dongle is unplugged. Move the mouse and they come back within ~10 seconds.
- The mouse can't report its settings, so the panel shows what the plugin last sent.
- DPI presets are grayed out while a fixed DPI is set.
- The color list includes colors from your Noctalia theme. They're copied when you pick them and don't change with your theme later.
- A game may hitch for a moment when you change a setting, because rivalcfg reconnects the dongle. Battery checks don't do this.
- What the plugin runs and writes:
  - It runs `python3` with the bundled `bin/aerox5-battery` for each battery check, and every 10 seconds while the mouse is asleep or unplugged.
  - It runs `rivalcfg` once for each setting you change.
  - It saves the settings it applied to `mouse.json` in Noctalia's plugin data folder.
  - It makes no network requests.

## Development

Run the plugin from a clone of the GitHub repo:

```sh
git clone https://github.com/KingRecycle/noctalia-aerox5-wireless.git ~/.config/noctalia/plugins/aerox5-wireless
noctalia msg plugins source add local path ~/.config/noctalia/plugins
noctalia msg plugins enable kingrecycle/aerox5-wireless
```

After a `git pull` or a branch switch, turn the plugin off and on with `noctalia msg plugins disable` and `enable`. Run every check with `tests/check.sh`.

## AI disclosure

This plugin was created using AI. I respect the opinion of people who rather not use stuff created by AI, so I am disclosing this upfront so you can make an informed choice.

## License

MIT
