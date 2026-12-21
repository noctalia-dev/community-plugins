# ASUS Control

Performance profiles, AC/battery auto-switching, battery charge limit, keyboard backlight, sensors, and optional ASUS hardware extras for laptops running `asusd`/`asusctl`. It is useful if you want platform controls that generic power tools do not expose, with non-ROG laptops covered by fallbacks where `asusd` does not provide a feature.

![ASUS Control panel on a Vivobook, showing performance, battery, keyboard lighting, and sensors](screenshot.png)

## Plugin

| Field | Value |
| --- | --- |
| ID | `reynelfe/asus-control` |
| Entries | Bar widget: `bar`; panel: `panel`; Control Center shortcut: `mode`; service: `service` |

## Requirements

- An ASUS laptop with `asusctl` installed and `asusd.service` running.
- `busctl` (systemd) on `PATH`.
- `gdbus` (glib2) on `PATH`.
- `sh` on `PATH`. The service uses the shell for fixed `busctl` queries (UPower keyboard backlight and `supergfxd` graphics mode) and `gdbus monitor` commands. No user input is interpolated into those commands.
- Optional: UPower, for the generic keyboard-backlight fallback (`org.freedesktop.UPower.KbdBacklight`) and the charge-threshold fallback when `asusd` does not expose them.
- Optional: `supergfxd` if your laptop supports graphics mode switching, or `asus-shutdown.service` on models that use it for that purpose.

## Usage

Enable `reynelfe/asus-control` from the plugin catalog, then use its entries:

- **Bar widget (`bar`):** add the ASUS Control widget to a bar. It shows the active performance mode as an icon, or with the mode name next to the icon when `show_label` is enabled. Hovering shows the mode, battery charge limit, keyboard backlight, and graphics mode when reported. Clicking opens the panel. With `scroll_changes_mode` enabled (the default), a vertical scroll flick over the widget steps between performance modes.
- **Control Center shortcut (`mode`):** add the ASUS Control shortcut in Settings under the Control Center shortcuts. The tile shows the current mode; clicking it steps to the next mode, and right-clicking opens the panel.
- **Panel (`panel`):** open it from the bar widget, the Control Center shortcut, or by running:

```sh
noctalia msg panel-toggle reynelfe/asus-control:panel
```

The panel shows only the sections your hardware and daemons report: performance profiles; AC/battery auto-switching with separate plugged-in and on-battery defaults; CPU EPP linking; battery charge limit with 60%/80%/100% presets, ±5% steppers, and a one-time full-charge action; keyboard backlight and RGB/Aura lighting; graphics mode; panel overdrive; boot sound (POST); Slash lighting; and live sensor readings. Sensors are sampled from sysfs once per second only while the panel is open.

## Settings

| Setting | Scope | Type | Default | Description |
| --- | --- | --- | --- | --- |
| `show_osd` | Global | `bool` | `true` | Briefly shows performance-mode and keyboard-lighting changes on screen. |
| `show_power_tuning` | Global | `bool` | `true` | Shows the AC/battery auto-switch toggles, per-source default profiles, and CPU EPP linking controls in the panel. |
| `rgb_keyboard` | Global | `bool` | `false` | Enables RGB Aura keyboard colour controls. Leave off for single-colour or non-Aura keyboards. |
| `show_label` | Bar widget `bar` | `bool` | `false` | Shows the active performance-mode name next to the icon on horizontal bars. |
| `scroll_changes_mode` | Bar widget `bar` | `bool` | `true` | Scrolling vertically over the bar widget steps between performance modes. |

## IPC

The service entry accepts these events. The `all` target applies to every enabled instance:

```sh
noctalia msg plugin reynelfe/asus-control:service all next-profile
noctalia msg plugin reynelfe/asus-control:service all previous-profile
noctalia msg plugin reynelfe/asus-control:service all next-kbd-brightness
noctalia msg plugin reynelfe/asus-control:service all previous-kbd-brightness
noctalia msg plugin reynelfe/asus-control:service all next-aura
noctalia msg plugin reynelfe/asus-control:service all previous-aura
noctalia msg plugin reynelfe/asus-control:service all set-charge-limit 80
noctalia msg plugin reynelfe/asus-control:service all refresh
```

`set-charge-limit` takes a percentage (for example `80`) and requires `asusd` to expose a numeric charge threshold. If only the UPower charge-threshold fallback is available, use the panel to turn the threshold on or off; the fallback cannot set a percentage.

`next-aura` and `previous-aura` require supported Aura effects. `refresh` re-reads all backends (`asusd`, UPower keyboard backlight and charge state, and `supergfxd` when present).

## Notes

- **Compatibility:** tested only on an ASUS Vivobook 16 M1607KA (AMD APU, `amd-pmf` + `asus-nb-wmi`, single-colour keyboard backlight via UPower, `acpitz`/`amdgpu`/`nvme` temperatures, `asus` hwmon dual-fan reporting) with `asusctl`/`asusd` 6.5.0, UPower 1.91.6, and Noctalia 5.8.0. Other models (for example Zenbook, ExpertBook, ProArt, TUF, and ROG) are capability-dependent: controls and sensors appear only when `asusd`, UPower, `supergfxd`, and sysfs report them. A missing control normally means the firmware, kernel drivers, or daemons on that model do not expose it.
- **How it works:** the service uses `gdbus monitor` to observe `asusd`, UPower, and `supergfxd`, including services that become available later. It restarts closed streams and retries failed backend refreshes on a 20-second update tick. Live sysfs sensors are read only while the panel is open.
- **Keyboard backlight fallback:** when `asusd` does not expose `xyz.ljones.Aura` (common on Vivobook and Zenbook models), brightness comes from UPower's `org.freedesktop.UPower.KbdBacklight`. The battery charge limit likewise falls back to UPower's `EnableChargeThreshold` toggle when `asusd` does not expose a threshold property.
- **Processes and D-Bus:** the plugin spawns `busctl` calls to `asusd` (`xyz.ljones.Asusd` platform/Aura properties and methods, including `OneShotFullCharge`), to UPower (keyboard backlight and charge threshold), and to `supergfxd` (`SetMode`) when present; `gdbus monitor` streams as above; the two fixed `sh -c` `busctl` query loops described under Requirements; and `noctalia msg panel-toggle session` when the user confirms a graphics-mode change that requires logging out. All hardware changes go through these system daemons — the plugin never writes to sysfs or firmware interfaces directly.
- **Filesystem access:** reads sysfs for device identification, sensors, and battery/AC state. Reads and writes only its own `prefs.json` for lighting preferences, such as theme-colour following and keyboard colour, inside Noctalia's plugin data directory.
- **Network:** none. The plugin makes no network calls and downloads nothing.
- **Failures and recovery:** if `asusd` is unreachable, the bar widget shows a placeholder icon whose tooltip carries the current error (for example, "asusd isn't running", "asusd doesn't expose platform controls on this machine", or "busctl and gdbus are needed (systemd and glib2)"), and failed actions raise an error notification naming the action. Starting or restarting `asusd`, UPower, or `supergfxd` is normally picked up without restarting Noctalia; use the `refresh` IPC command to force a re-read. For bug reports, include the laptop model, `asusctl`/`asusd` and UPower versions, Noctalia version, whether `asusd.service`/`supergfxd` are running, and any error notification or tooltip message shown.
- **Credits:** based on the architecture of [ROG Control](https://github.com/noctalia-dev/community-plugins/tree/main/rog-control) by GenuineMoron (MIT), and powered by [OpenGamingCollective/asusctl](https://github.com/OpenGamingCollective/asusctl).
