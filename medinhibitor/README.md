# Medinhibitor

A frankly simplish Noctalia plugin that automatically enables caffeine whenever there're active MPRIS players.

## Plugin

| Field | Value |
| --- | --- |
| ID | `maeromono/medinhibitor` |
| Entries | Shortcut: `toggle`; service: `monitor` |

## Usage

Monitoring is enabled by default once the plugin is installed, therefore no external setup is required.

For convenient toggling, add Medinhibitor's control center shortcut (Settings > Control Center > Home Shortcuts > Add entry > Medinhibitor).

## Settings

| Setting | Type | Default | Description |
| --- | --- | --- | --- |
| `enable-monitoring` | `bool` | `true` | Enables MPRIS player monitoring for media inhibition. Also can be toggled from the control center shortcut. |
| `interval` | `int` | `3` | How often Medinhibitor checks for active MPRIS players, in seconds. |
| `disable-caffeine-on-shutdown` | `bool` | `true` | If disabled, caffeine will remain in its current state when Medinhibitor is disabled or uninstalled, or when Noctalia is shutting down. |

## Notes

- Medinhibitor drives the global caffeine toggle, meaning if you turn caffeine on or off manually, Medinhibitor WILL override it when monitoring is active. Currently Noctalia's plugin API doesn't provide a state query for caffeine, therefore it's unavoidable for now and you should not forget to turn monitoring off when not needed.