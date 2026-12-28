# Moe Clock (Noctalia v5 Desktop Widget)

A retro digital desktop clock plugin for **Noctalia Shell v5** (Niri / Wayland) that renders the time using 60 sprite themes from [journey-ad/Moe-Counter](https://github.com/journey-ad/Moe-Counter).

Ported from [kilobyt1/moe-clock-plasmoid](https://github.com/kilobyt1/moe-clock-plasmoid) (KDE Plasma 6) to Noctalia v5's Luau `[[desktop_widget]]` plugin architecture.

---

## Screenshots

### Desktop Widget
<img src="screenshots/clock-preview.webp" alt="Moe Clock Desktop Preview" width="680" />

### Widget Settings
<img src="screenshots/settings-widget.webp" alt="Moe Clock Settings" width="450" />

### Theme Selector (60 Themes)
<img src="screenshots/settings-themes.webp" alt="Moe Clock Theme Selector" width="450" />

---

## Features

- **60 built-in sprite themes** (`0`–`9` in GIF/PNG) selectable from the plugin settings dropdown (`moebooru`, `gelbooru`, `miku`, `minecraft`, `capoo-1`, `nixietube-1`, and more).
- **Exact per-digit aspect ratios** precomputed in `themes.luau` so sprites of varying widths scale without distortion.
- **12/24-hour format** and optional **seconds** display.
- **Colon separator (`:`)** with optional blinking every second, plus support for custom `colon.<ext>` assets (`hasColon = true` in `themes.luau`).
- **Configurable sprite height, spacing, and optional card background**.

---

## Project Structure

```text
moe-clock-noctalia/
├── plugin.toml
├── desktop_widget.luau
├── themes.luau
├── translations/
│   ├── en.json
│   └── es.json
├── assets/
│   └── themes/          # 60 sprite themes (0–9, GIF/PNG) from Moe-Counter
├── screenshots/
├── LICENSE
└── README.md
```

---

## Local Installation (Noctalia v5)

1. Clone or link this repository into Noctalia's local plugins directory:

   ```bash
   mkdir -p ~/.local/share/noctalia/plugins
   ln -s "$(pwd)" ~/.local/share/noctalia/plugins/moe-clock
   ```

   Or clone it directly:

   ```bash
   git clone https://github.com/ijosuec/moe-clock-noctalia.git ~/.local/share/noctalia/plugins/moe-clock
   ```

2. Validate the plugin manifest and settings:

   ```bash
   noctalia plugins lint ~/.local/share/noctalia/plugins/moe-clock
   ```

3. Enable the plugin in **Settings → Plugins** (or via `noctalia msg plugins enable ijosuec/moe-clock`), then place it on your desktop with:

   ```bash
   noctalia msg desktop-widgets-toggle-edit
   ```

---

## Credits & License

- Original KDE Plasma 6 widget: [kilobyt1/moe-clock-plasmoid](https://github.com/kilobyt1/moe-clock-plasmoid) (MIT License — see [LICENSE](LICENSE)).
- Digit sprite assets under `assets/themes/` are sourced from [journey-ad/Moe-Counter](https://github.com/journey-ad/Moe-Counter) and belong to their respective creators and upstream maintainers.
