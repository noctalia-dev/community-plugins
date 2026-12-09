# Tinted Sense

Tinted Sense controls Linuwu Sense features on supported Acer Predator and Nitro laptops through a Noctalia panel, a Control Center shortcut, and a background service for keyboard theme synchronization.

![Power & display](view.png)

## Plugin

| Field               | Value                                                         |
| ------------------- | ------------------------------------------------------------- |
| ID                  | `tintedmage/tinted-sense`                                     |
| Version             | `1.0.1`                                                       |
| Noctalia plugin API | `43`                                                          |
| Entries             | Panel: `panel`; shortcut: `open-panel`; service: `theme-sync` |
| Author              | [TintedMage](https://github.com/TintedMage)                   |
| License             | MIT                                                           |

## Usage

Install and enable **Tinted Sense** in **Settings → Plugins**. Add the **Tinted Sense** shortcut from **Settings → Control Center → Shortcuts**, or open the panel directly:

```sh
noctalia msg panel-toggle tintedmage/tinted-sense:panel
```

The panel has **Power & display** and **Keyboard** tabs. Controls are detected from the driver's sysfs files, so controls not provided by a laptop or module version are omitted. More power controls can be shown by enabling **Show all power settings** in the plugin settings.

On the **Power & display** tab, select an available platform profile, adjust supported CPU and GPU fans, toggle available power/display features, view GPU status, or launch an application using the configured Prime-run command.

On the **Keyboard** tab, select static or animated lighting, choose colors and brightness, configure separate static zone colors when available, and set the backlight timeout. Settings are retained per lighting mode and restored by the service at startup.

To follow Noctalia's wallpaper-derived palette, enable **Theme color sync**. Configure a `colors_changed` hook in a TOML file under `~/.config/noctalia/`:

```toml
[hooks]
colors_changed = "noctalia msg plugin tintedmage/tinted-sense:theme-sync all sync"
```

The service reads the `primary` palette color and updates keyboard lighting while the panel is closed. **Theme lightness** adjusts HSL lightness from 0% to 100%; 50% is the pure hue. Neutral grays, black, and white remain unchanged. The color picker is disabled while theme sync is on. If a `colors_changed` hook is already configured, preserve its existing action and add this plugin command using the hook format supported by your Noctalia version.

## Requirements

- Noctalia Shell supporting plugin API 43.
- The [Linuwu Sense kernel module](https://github.com/0x7375646F/Linuwu-Sense), installed and loaded on a supported Acer Predator or Nitro laptop.
- The Noctalia user must have permission to access the relevant sysfs attributes. The plugin does not elevate privileges or change system permissions.
- `cat` and `sh` are used for sysfs reads and safe file writes.
- `mv` is used to atomically replace the saved keyboard profile file.
- `udevadm` is used for GPU name detection when available.
- `prime-run` is the default application-launch command. It is only needed for launching apps through that default; configure another command in plugin settings if desired.

## Settings

Open **Settings → Plugins** and select the gear beside **Tinted Sense**.

| Setting                     | Type     | Default        | Description                                                                                                                                                                                                 |
| --------------------------- | -------- | -------------- | ----------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| GPU status command override | `string` | _(empty)_      | Optional one-shot command that prints the GPU runtime status. When empty, the panel reads `power/runtime_status` for the configured PCIe address. Do not use a command that keeps running, such as `watch`. |
| GPU PCIe address            | `string` | `0000:01:00.0` | PCI address used to read runtime power status and look up the GPU name with `udevadm`.                                                                                                                      |
| Prime-run command           | `string` | `prime-run`    | Command and optional arguments prepended to the application command.                                                                                                                                        |
| Show all power settings     | `bool`   | `false`        | Show additional power controls, including battery calibration and USB charging when available.                                                                                                              |

Commands are parsed as arguments without shell expansion. Quote arguments containing spaces.

## IPC

Toggle the panel:

```sh
noctalia msg panel-toggle tintedmage/tinted-sense:panel
```

Request a keyboard theme sync from the service:

```sh
noctalia msg plugin tintedmage/tinted-sense:theme-sync all sync
```

The service is a singleton, so target it with `all`.

## Notes

- The plugin reads available controls from sysfs and writes supported controls as the Noctalia user. This includes `/sys/firmware/acpi/platform_profile`; detected Predator/Nitro attributes under `/sys/module/linuwu_sense/drivers/platform:acer-wmi/acer-wmi/{predator_sense,nitro_sense}/`; and keyboard lighting attributes under `/sys/module/linuwu_sense/drivers/platform:acer-wmi/acer-wmi/four_zoned_kb/`. GPU runtime status is read from `/sys/bus/pci/devices/<PCIe-address>/power/runtime_status` unless a status command override is configured. Do not run Noctalia as root to work around permissions.
- Theme-sync preferences are saved in `noctalia.pluginDataDir()` as `keyboard-theme-sync-enabled` and `keyboard-theme-sync-lightness`. Keyboard profiles are saved as `keyboard-lighting-settings.json`; the service writes a temporary sibling file and renames it into place.
- Battery calibration, when exposed, charges to 100%, drains to 0%, then recharges. Keep the laptop connected to AC power throughout calibration.
- The plugin starts `cat` for the default GPU status read and `udevadm info` for GPU identification when available. It uses `sh` to write sysfs values, persist settings, and launch the app command; `mv` is used for the keyboard-profile file replacement. A configured GPU status override is run once per second while the panel is open. The app launcher defaults to `prime-run` and launches the user-provided application command.
- The plugin makes no network requests. GPU runtime status, name detection, and Prime-run launching may be unavailable on some systems.

## Code layout

- `panel.luau` is the panel entrypoint and owns hardware state and Noctalia callbacks.
- `views/components.luau` contains reusable panel cards, controls, and status rows.
- `views/power-tab.luau` and `views/keyboard-tab.luau` build the Power & Display and Keyboard tab layouts.
- `lib/shared-utils.luau` contains utility functions shared by the panel and service, including keyboard sysfs parsing, color conversion, and persisted-profile validation.
- `keyboard-theme-sync.luau` is the background service entrypoint for palette synchronization and keyboard preference persistence.
- `shortcut.luau` is the Control Center shortcut entrypoint.

For Noctalia's development and publishing conventions, see [Workflow & Publishing](https://docs.noctalia.dev/noctalia/plugins/development/workflow/), [Manifest & Settings](https://docs.noctalia.dev/noctalia/plugins/development/manifest/), and the [community plugin contribution guide](https://github.com/noctalia-dev/community-plugins#readme).
