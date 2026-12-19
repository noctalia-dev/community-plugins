# Cookie Clock for Noctalia v5

A desktop analog clock inspired by the original Cookie Clock widget. This port uses Noctalia v5's `plugin.toml`, Luau entry scripts, desktop widget settings, and declarative UI.

## Plugin

- Manifest ID: `imkruma/cookie-clock`
- Desktop widget entry: `clock` (`clock.luau`)
- Dependencies: none

## Usage

Copy this directory to `$XDG_DATA_HOME/noctalia/plugins/cookie-clock` (normally `~/.local/share/noctalia/plugins/cookie-clock`). Enable **Cookie Clock** under Settings → Plugins, then add the **clock** desktop widget.

## Settings

- **Sides**: choose the cookie face shape, from 3 to 20 sides.
- **Show seconds**: show or hide the second hand.
- **Dial style**: choose dots, numbers, a full dial, or no hour marks.
- **Hour hand style**: choose fill, classic, or hide.
- **Minute hand style**: choose bold, medium, thin, or hide.
- **Second hand style**: choose a dot, line, or hide.
- **Date style**: choose a bubble, rectangle, or hide.

## Notes

Noctalia v5 plugin UI is declarative rather than QML. The cookie face is rendered using bundled SVG assets selected according to the configured number of sides. The hands, hub, and hour marks are rendered using native UI elements. The old QML settings page and Qt-only drop shadow are replaced with the manifest-driven v5 settings editor.

This port is based on the original Cookie Clock by **elrondforwin** and incorporates work from **end-4's Illogical Impulse**.

## License

GPL-3.0-or-later
