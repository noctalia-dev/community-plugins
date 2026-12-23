# Noctalia Steam Launcher

A Noctalia launcher provider for searching and launching installed Steam games.

## Plugin

| Field | Value |
| --- | --- |
| ID | `d-itu/steam` |
| Entries | Launcher provider: `steam` |
| Launcher Prefix | `/steam` |

## Requirements

- Noctalia with plugin API 53 or newer.
- Either a native Steam client with `steam` on `PATH`, or Flatpak Steam
  (`com.valvesoftware.Steam`) with `flatpak` on `PATH`. You do not need both.
- `dd` to read `appinfo.vdf` files larger than 4 MiB.
- `unzip` to extract Linux shortcut icon ZIP files.
- `ln` and `readlink` to publish generated icons in the user hicolor icon theme
  when that setting is enabled.
- ImageMagick's `magick` command to convert BMP/DIB layers from ICO files into
  hicolor PNG icons.

## Usage

Enable Steam Launcher in Noctalia, then open the launcher and type `/steam`
followed by a game name, for example `/steam Portal`. Select a result and press
Enter to launch it with the Steam client that owns its library.

## Settings

- `excluded_app_types` (default: `["Tool"]`) hides entries by their Steam app type,
  case-insensitively. This hides Proton and Steam Linux Runtime by default.
  Set it to `[]` to disable type filtering. Entries with no known type are not
  hidden by this filter.
- `excluded_name_prefixes` (default: `[]`) optionally hides entries whose names
  start with any configured prefix, case-insensitively. This filter applies
  independently of `excluded_app_types`.
- `publish_hicolor_icons` (default: `true`) publishes generated Steam game icons
  as `steam_app_<AppID>.png` symlinks in the user hicolor icon theme so Noctalia
  can find them by AppID. Disabling this setting removes the generated hicolor
  icons and their symlinks without touching user-provided icons.

## Notes

The plugin reads local Steam library files and downloads missing shortcut icons
from `media.steampowered.com` when needed. It stores downloaded and generated
icons in its Noctalia plugin data directory. With `publish_hicolor_icons`
enabled, it also creates icon symlinks under `$XDG_DATA_HOME/icons/hicolor`
(or `~/.local/share/icons/hicolor` if `XDG_DATA_HOME` is unset).

## Development

Install `luau-lsp` and StyLua. Place Noctalia's Luau type definitions in the
repository root as `noctalia.d.luau`. This file is not tracked by version control.

Run these commands from the repository root to check types, lint, and verify formatting:

```sh
luau-lsp analyze --platform=standard --definitions=@noctalia=noctalia.d.luau launcher.luau lib/*.luau
stylua --check .
```

To apply formatting, run `stylua --syntax Luau launcher.luau lib/*.luau`.
