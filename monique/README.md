# Monique

Switch monitor profiles from the bar. The plugin shows the active
[Monique](https://github.com/ToRvaLDz/monique) profile and lets you apply any
saved profile with one click, without opening the Monique GUI.

![Panel](screenshots/panel.webp)

## Plugin

| Field | Value |
| --- | --- |
| ID | `torvaldz/monique` |
| Entries | Bar widget: `widget`; panel: `panel`; service: `service` |

## Requirements

Install `monique` on `PATH` and save at least one profile with the Monique GUI.
Monique supports Hyprland, Sway, Niri and Umbriel.

## Usage

Add the **Monique** widget (`torvaldz/monique:widget`) to a bar from
**Settings → Bar**.

- **Left click** toggles the profile panel. Click a profile to apply it; the
  active one is highlighted.
- **Right click** opens the Monique GUI.
- **Middle click** opens the widget settings.

The tooltip shows the active profile. The icon turns red when `monique` is not
installed.

Toggle the panel from the shell:

```sh
noctalia msg panel-toggle torvaldz/monique:panel
```

## Settings

| Setting | Type | Default | Description |
| --- | --- | --- | --- |
| `refresh_interval` | `int` | `5000` | How often, in milliseconds, the service polls Monique for the active profile (1000 to 30000). Plugin setting. |
| `show_profile_label` | `bool` | `false` | Show the active profile name next to the icon. Widget setting. |

## IPC

```sh
# Apply a saved profile by name
noctalia msg plugin torvaldz/monique:service all switch "Profile name"

# Reload the profile list and the active profile
noctalia msg plugin torvaldz/monique:service all refresh
```

## Notes

- The service runs the `monique` CLI: `monique --current-profile` on every
  refresh, `monique --list-profiles` when it starts and when the panel opens,
  and `monique --switch-profile <name>` when you pick a profile. It also runs
  `command -v monique` once to resolve the executable.
- Right click and **Open Monique** start the Monique GUI.
- The plugin makes no network requests and writes no files itself. Applying a
  profile makes Monique rewrite your compositor's monitor configuration.
- The active profile also refreshes when monitors are plugged in or removed
  and after resume, so profile changes made by the Monique daemon show up
  right away.
