# Moe Clock

A retro digital desktop clock widget for Noctalia Shell v5 that renders the time using 60 sprite themes from [journey-ad/Moe-Counter](https://github.com/journey-ad/Moe-Counter) (ported from [kilobyt1/moe-clock-plasmoid](https://github.com/kilobyt1/moe-clock-plasmoid)).

## Plugin

| Field | Value |
| --- | --- |
| ID | `ijosuec/moe-clock` |
| Entries | Desktop widget: `clock` |

## Usage

1. Enable the plugin in **Settings -> Plugins** (or via `noctalia msg plugins enable ijosuec/moe-clock`).
2. Enter desktop widget edit mode with `noctalia msg desktop-widgets-toggle-edit` and add the `clock` widget to your desktop.
3. Configure your preferred sprite theme, time format, colon behavior, and sizing in **Settings -> Plugins -> Moe Clock**.

## Settings

| Setting | Type | Default | Description |
| --- | --- | --- | --- |
| `theme` | `select` | `"moebooru"` | Moe-Counter sprite pack (60 GIF/PNG themes) used to render clock digits. |
| `use_24h` | `bool` | `true` | Use 24-hour time instead of 12-hour format. |
| `show_seconds` | `bool` | `false` | Include seconds in the clock display. |
| `show_colon` | `bool` | `true` | Render the `:` separator between hours, minutes, and seconds. |
| `blink_colon` | `bool` | `true` | Pulse the colon separator every second (visible when `show_colon` is `true`). |
| `sprite_height` | `int` | `140` | Height of each digit sprite in logical pixels (`24`–`360`). |
| `sprite_spacing` | `int` | `4` | Horizontal gap between sprites in logical pixels (`0`–`48`). |
| `show_background` | `bool` | `false` | Wrap the clock in a surface container background card. |

## Screenshots

### Desktop Widget

![Moe Clock Desktop Preview](screenshots/clock-preview.webp)

### Widget Settings

![Moe Clock Settings](screenshots/settings-widget.webp)

### Theme Selector

![Moe Clock Theme Selector](screenshots/settings-themes.webp)

## Notes

- On first run, the plugin unpacks `assets/themes.tar.gz` into `noctalia.pluginDataDir()` using `tar` so all 60 sprite themes are cached locally without shipping 600+ individual files.
- Digit sprite assets belong to their respective creators and upstream maintainers at [journey-ad/Moe-Counter](https://github.com/journey-ad/Moe-Counter).
- Widget code is licensed under the MIT License; see [LICENSE](LICENSE).
