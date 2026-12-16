# Tinted-Sense

Control Acer Predator and Nitro thermal profiles, CPU/GPU fan speeds, hardware toggles, discrete GPU runtime status, and 4-zone RGB keyboard lighting from Noctalia via the [Linuwu-Sense](https://github.com/0x7375646F/Linuwu-Sense) kernel module.

## Plugin

| Field | Value |
| --- | --- |
| ID | `tintedmage/tinted-sense` |
| Entries | Panel: `panel`; shortcut: `shortcut`; service: `service` |

## Requirements

- Noctalia Shell supporting plugin API `43`+.
- The [Linuwu-Sense](https://github.com/0x7375646F/Linuwu-Sense) kernel module loaded on a supported Acer Predator or Nitro laptop, with user write access to its sysfs attributes and `/sys/firmware/acpi/platform_profile`.
- `sh` on `PATH` (used to write sysfs attributes safely via positional arguments).
- `udevadm` on `PATH` (used to look up cached GPU vendor/model metadata).
- `prime-run` on `PATH` (used by the optional **Prime-run** launcher on the **System** tab).

## Usage

Enable **Tinted-Sense** in **Settings → Plugins**. To add the Control Center quick toggle (`shortcut`), open **Settings → Control Center → Shortcuts** and add **Tinted-Sense**, or toggle the panel directly via IPC:

```sh
noctalia msg panel-toggle tintedmage/tinted-sense:panel
```

The panel (`1000×500`) contains two tabs:

- **System:** Switch available ACPI platform profiles (`platform_profile`), adjust CPU and GPU fan speeds (`0` = **Auto**, `1–100%` manual, plus a one-click **Auto** button), toggle **Charge limit** (`battery_limiter`), **Boot sound** (`boot_animation_sound`), and **LCD override** (`lcd_override`), monitor discrete GPU power state at 1 Hz, and launch commands detached with `prime-run`. Unsupported attributes display `N/A`.
- **Keyboard:** Switch between **Static 4-Zone** (`per_zone_mode`, per-zone hex colors or apply to all 4 zones) and **Animated Effects** (`four_zone_mode`: `Breathing`, `Neon`, `Wave`, `Shifting`, `Zoom`, `Meteor`, `Twinkling` with speed `0–9` and direction for `Wave`/`Shifting`), adjust **Brightness** (`0–100%`), toggle **Backlight** or **30s timeout** (`backlight_timeout`), or **Reset** to cyan at `100%`. Opening the tab reads live sysfs state, and the `service` entry restores your last saved `keyboard.json` profile on Noctalia startup.

## Settings

Configure in **Settings → Plugins → Tinted-Sense**:

| Setting | Type | Default | Description |
| --- | --- | --- | --- |
| GPU PCI Address (`gpu_pci_address`) | `string` | `0000:01:00.0` | PCI bus address of the discrete GPU (`0000:bb:dd.f` or `bb:dd.f`), used for `udevadm` lookup and 1 Hz `power/runtime_status` polling. |
| Enable Debug Logging (`debug_logging`) | `bool` | `false` | Log `[tinted-sense]` events to the Noctalia shell log. |

## Notes

- **No network access:** The plugin makes no network requests.
- **Files read and written:** Reads `/sys/firmware/acpi/platform_profile_choices`, `/sys/bus/pci/devices/<slot>/power/runtime_status`, and Linuwu-Sense sysfs files under `/sys/module/linuwu_sense/drivers/platform:acer-wmi/acer-wmi/{predator_sense,nitro_sense,four_zoned_kb}/`. Writes verified keyboard settings to `noctalia.pluginDataDir()/keyboard.json`; `service.luau` reads `keyboard.json` on startup without auto-creating it, and ignores `onConfigChanged` so editing settings does not overwrite live lighting.
- **Processes spawned:** Spawns `sh` (`printf "%s\n" "$1" > "$2"`), `udevadm info` (avoids waking a `Suspended`/D3cold GPU), and detached `prime-run` processes from the **Prime-run** input (tokenized with single/double quote support, no shell expansion).
- **Hardware quirks:** Changing `platform_profile` resets EC fan curves, so the panel re-reads `fan_speed` afterward. On some 2025+ Acer laptops with ENE KB5130 i2c-HID keyboards, `four_zoned_kb` accepts writes without error while LEDs are controlled over HID instead of WMI.
