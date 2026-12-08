# Cookie Clock for Noctalia v5

A desktop analog clock inspired by the original Cookie Clock widget. This port uses Noctalia v5's `plugin.toml`, Luau entry scripts, desktop widget settings, and declarative UI.

## Install locally

Copy this directory to `$XDG_DATA_HOME/noctalia/plugins/cookie-clock` (normally `~/.local/share/noctalia/plugins/cookie-clock`), then enable **Cookie Clock** under Settings → Plugins and add its desktop widget.

Settings let you enable the second hand, switch between dots and numbered hour marks, show a digital time, and resize the widget.

## Notes

Noctalia v5 plugin UI is declarative rather than QML. The cookie silhouette is rendered as the system cookie emoji; the hands, hub, and hour marks are native UI elements. The old QML settings page and Qt-only drop shadow are replaced with the manifest-driven v5 settings editor.

## License

GPL-3.0-or-later
