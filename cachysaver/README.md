# CachySaver

A Noctalia bar toggle for CachySaver's animated terminal screensaver. The icon follows the current Noctalia theme: a filled monitor means automatic animations are enabled, and an outlined monitor means they are disabled.

## Plugin

| Field | Value |
| --- | --- |
| ID | `kadhiravaneg/cachysaver` |
| Entries | Bar widget: `toggle` |

## Requirements

Install the [`cachysaver` executable](https://github.com/KADHIRAVANEG/cachysaver) on `PATH` before enabling this plugin. CachySaver currently targets CachyOS with niri and Noctalia; follow its installation instructions to configure Noctalia's idle action and the niri window rule. The store plugin supplies the bar toggle only.

## Usage

In Noctalia Settings, add `kadhiravaneg/cachysaver:toggle` to a bar. Click the monitor icon to enable or disable automatic CachySaver animations. Hover over it to read the current state. Clicking the icon does not start an immediate preview; run `cachysaver --preview` in a terminal for that.

The widget requires CachySaver v0.12.7 or newer with its Noctalia setup completed. If the installed executable is older or setup is missing, the widget shows an update message and refuses to toggle. New setups leave automatic animations off until you enable them.

The screensaver starts after the idle timeout configured in CachySaver. Noctalia's Caffeine mode suppresses its native idle action. The toggle leaves Noctalia's Monitor off, Lock, and Lock & Suspend actions unchanged.

## IPC

The widget accepts `refresh` to reread the current state and `toggle` to change it:

```sh
noctalia msg plugin kadhiravaneg/cachysaver:toggle all refresh
noctalia msg plugin kadhiravaneg/cachysaver:toggle all toggle
```

## Notes

The widget checks `cachysaver --widget-capability` before reading state and again before every toggle. It then runs `cachysaver --enabled` every two seconds and `cachysaver --enable` or `--disable` on click. These commands read or update CachySaver's local configuration and Noctalia idle action. The widget makes no network requests. CachySaver opens an external terminal window for its animation when Noctalia's idle action fires. The screensaver is visual and does not lock the session.

## Settings

Open this widget's settings and change **Animation idle timeout (seconds)**. Values from 1 to 86400 are accepted. The delay applies to CachySaver on this computer.

You can also run `cachysaver --timeout 300` to set a five-minute delay or `cachysaver --timeout` to read the saved value. Noctalia receives changes immediately. The app installer also offers a timing prompt and checks missing dependencies before installation.

## Fullscreen setup

CachySaver v0.12.8 automatically installs and validates the niri fullscreen window rule. Update the separate app and rerun `./install.sh --widget` to apply it. Reinstalling avoids duplicate managed rules and saves a backup of the previous niri config.
