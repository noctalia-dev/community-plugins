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

The screensaver starts after the idle timeout configured in CachySaver. Noctalia's Caffeine mode suppresses its native idle action. The lock action remains separate.

## IPC

The widget accepts `refresh` to reread the current state and `toggle` to change it:

```sh
noctalia msg plugin kadhiravaneg/cachysaver:toggle all refresh
noctalia msg plugin kadhiravaneg/cachysaver:toggle all toggle
```

## Notes

The widget runs `cachysaver --enabled` every two seconds and `cachysaver --enable` or `--disable` on click. These commands read or update CachySaver's local configuration and Noctalia idle action. The widget makes no network requests. CachySaver opens an external terminal window for its animation when Noctalia's idle action fires. The screensaver is visual and does not lock the session.
