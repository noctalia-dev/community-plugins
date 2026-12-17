# Idle Power Saver

Switches the system to the `power-saver` profile after a few minutes without
input and restores the profile you had on the next input. On desktops where
`balanced` already boosts to full clock under load, this cuts idle power draw
without costing performance while you work.

## Plugin

| Field | Value |
| --- | --- |
| ID | `derhier/idle-power-saver` |
| Entries | Service: `service`; shortcut: `toggle` |

## Requirements

Install `powerprofilesctl` on `PATH`. It ships with
[power-profiles-daemon](https://gitlab.freedesktop.org/upower/power-profiles-daemon),
which must be running.

## Usage

Enable the plugin. The service starts right away and watches for idle time.

Add the **Idle Saver** tile in **Settings → Control Center → Home Shortcuts**
(`derhier/idle-power-saver:toggle`). The home tab shows at most six tiles, so
swap it in for one you use less. Clicking the tile turns the plugin on or off;
the choice survives restarts.

What happens:

1. After the idle timeout, the plugin remembers the active profile
   (`balanced` or `performance`) and switches to `power-saver`.
2. On the next input, it restores the remembered profile.
3. If the profile is already `power-saver`, it does nothing.

By default, apps holding an idle inhibitor (Caffeine, media playback) keep the
profile unchanged. Turn on `ignore_inhibitors` to switch anyway, for example
while music plays and you are away. Games that only receive controller input then
count as idle too.

## Settings

| Setting | Type | Default | Description |
| --- | --- | --- | --- |
| `timeout_minutes` | `int` | `10` | Minutes without input before switching to `power-saver` (1–240). |
| `ignore_inhibitors` | `bool` | `false` | Switch even while an app holds an idle inhibitor. |

## IPC

```sh
noctalia msg plugin derhier/idle-power-saver:service all toggle
noctalia msg plugin derhier/idle-power-saver:service all enable
noctalia msg plugin derhier/idle-power-saver:service all disable
```

## Notes

- Spawns `powerprofilesctl get` and `powerprofilesctl set <profile>`, without a shell.
- Writes two small files in the plugin data directory: `disabled` while the plugin is
  turned off, and `saved` (the remembered profile) while idle. No network access.
- Disabling, reloading or uninstalling the plugin while idle restores the remembered
  profile. After a crash, the next start restores it if the system is still in
  `power-saver`.
- Work that runs while you are away (builds, renders, downloads) runs slower in
  `power-saver`. Turn the tile off for those sessions.
