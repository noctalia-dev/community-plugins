# Rival Mouse

See the battery level of a SteelSeries mouse in the bar and change its DPI, polling rate and lighting from a native Noctalia panel. Available controls depend on the connected model.

## Plugin

| Field | Value |
| --- | --- |
| ID | `demencia89/rivalcfg` |
| Bar widget | `battery` |
| Panel | `panel` |
| Background service | `mouse` |

## Requirements

- Noctalia with plugin API 42 or newer.
- `python3` and [`rivalcfg`](https://flozz.github.io/rivalcfg/), with its udev rules installed and a supported mouse connected over USB or a 2.4 GHz receiver.
- For the Aerox 3 Wireless Gen 2, use a rivalcfg build that recognizes the mouse. The [upstream Gen 2 issue](https://github.com/flozz/rivalcfg/issues/276) tracks profile support.

### Supported mice

The tested rivalcfg build contains 78 USB profiles. This count includes separate connection modes and special editions. See the [upstream device list](https://rivalcfg.flozz.org/devices.html) for USB IDs and per-model documentation.

| Family | Models |
| --- | --- |
| Aerox | 3, 3 Wireless, 3 Wireless Gen 2, 5, 5 Wireless, 9 Wireless |
| Rival | Original Rival, 3 and 3 Wireless (both generations), 5, 95, 100, 105, 106, 110, 300, 300S, 310, 500, 600, 650 Wireless, 700, 710 |
| Prime | Prime, Prime+, Prime Mini, Prime Wireless, Prime Mini Wireless |
| Sensei | 310, RAW, Ten |
| Kana and Kinzu | Kana v2, Kinzu v2 |

The Aerox 3 Wireless Gen 2 Ghost was tested on a physical 2.4 GHz receiver. Wired Gen 2 operations were tested with simulated USB reports. Battery, DPI and lighting capabilities on other mice come from their installed profiles. All 78 tested profiles expose polling controls, usually 125, 250, 500 and 1,000 Hz. Bluetooth connections are outside rivalcfg's USB interface.

## Usage

1. Enable **Rival Mouse** in **Settings → Plugins**. In **Settings → Bar**, add the **battery** widget from Rival Mouse.
2. Left-click the widget to open the panel. Right-click for plugin settings. The mouse service starts when the plugin is enabled.
3. If multiple mice are connected, choose one from the device list. **Automatic** prefers the wired connection when a charging mouse and its receiver are both present.

Open the panel from a terminal or key binding with:

```sh
noctalia msg panel-toggle demencia89/rivalcfg:panel
```

![Aerox 3 Wireless Gen 2 Ghost with two DPI presets](screenshots/dpi.png)

| Tab | Controls |
| --- | --- |
| DPI | Drag a slider up to 8,000 DPI or type any value supported by the mouse. Choose the active preset, edit separate X/Y axes where supported, and select **Apply DPI**. **Revert** loads the current values. The Aerox Gen 2 reads back its presets. Other profiles start from defaults or the last successful apply. |
| Polling | Choose a supported rate and select **Apply polling rate**. Profiles with write-only settings show the last rate successfully applied by this plugin for that USB ID. The Aerox 3 Wireless Gen 2 reads its rate back from the mouse, preserves the other connection’s rate and offers up to 4,000 Hz over its receiver. |
| RGB | Choose a zone, effect, color and brightness, then select **Apply lighting**. The power button turns the lights off or restores their previous brightness. **Follow wallpaper colors** syncs the mouse to Noctalia's primary color. |
| Clicks | On mice with reactive lighting, keep the device setting, disable click flashes, match the main color or select a custom color. Choosing a mode or confirming the click color applies it immediately. |

## Settings

| Plugin setting | Default | Effect |
| --- | --- | --- |
| Refresh interval | 30 seconds | Checks mouse status every 10–300 seconds. Opening the panel also refreshes it. |
| Low battery notification | On | Notifies once when battery falls to the configured threshold. |
| Low battery threshold | 20% | Configurable from 5–50%. |
| Save changes to mouse memory | Off | Requests an onboard save after explicit DPI, polling or main lighting changes on supported devices. Automatic color updates use live settings. |
| Default wallpaper following | Off | Used until a per-mouse choice is made in the RGB tab. |
| Default click lighting / click color | Device setting / primary | Used until a per-mouse choice is made in the Clicks tab. |
| rivalcfg executable | `rivalcfg` | Command name or absolute path. For pipx and virtualenv installs, the helper uses the Python interpreter from the launcher's shebang. |

Widget settings control the battery percentage, charging indicator, visibility while disconnected, and icon color. A sleeping receiver can report an unknown battery level.

## IPC

Send an event to the background service with:

```sh
noctalia msg plugin demencia89/rivalcfg:mouse all refresh
```

Replace `refresh` with `toggle` to open or close the panel, `toggle-lights` to switch lighting power, or `sync-theme` to apply the current theme when wallpaper following is enabled. The legacy `vivid` event reapplies the remembered main lighting settings.

## Notes

The service runs one local Python helper at a time and communicates with the selected mouse through rivalcfg and Linux HID. It stores preferences in Noctalia's per-plugin data directory. Rivalcfg can also save its own device settings in the user's configuration directory. The plugin operates offline and requires no SteelSeries GG installation.

Related mouse models share original unlit illustrations. The Aerox Gen 2 reports its finish separately from its USB ID. [Artwork and hardware provenance](PROVENANCE.md)
