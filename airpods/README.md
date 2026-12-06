# AirPods

AirPods in the Noctalia bar: battery for each pod and the case, the listening
modes, adaptive noise level, Conversation Awareness, One-Bud ANC and ear
detection. This is a port of the Omarchy widget
[thisisgm/omarchy-pods](https://github.com/thisisgm/omarchy-pods) by **GM
(thisisgm)**.

## Screenshots

![AirPods panel](screenshots/panel.webp)

## Plugin

| Field | Value |
| --- | --- |
| ID | `harveywuk/airpods` |
| Entries | Bar widget: `airpods`; panel: `panel`; service: `service` |

## Requirements

The panel never talks to Bluetooth itself. It reads the status file published
by the [**pods**](https://github.com/superultrainc/pods) daemon (`podsd`) and
drives it through the `pods` command, so both must be installed and the daemon
must be running.

Install pods with its installer, which sets up the `podsd.service` systemd user
unit:

```sh
curl -fsSL https://github.com/superultrainc/pods/releases/latest/download/install.sh | sh
```

On NixOS, use the pods flake and its Home Manager module
(`services.pods.enable = true;`); see the pods
[NixOS guide](https://github.com/superultrainc/pods/blob/main/docs/nix.md).

`pods` must be on Noctalia's `PATH`, or point the `pods_path` setting at it.
Check the daemon with `pods status`.

Pair your AirPods through the usual Bluetooth flow first.

### Migrating from librepods

Versions before 2.0.0 drove the archived librepods fork through
`librepods-ctl`. Stop and remove that daemon (`systemctl --user disable --now
librepods.service`) and install pods instead. The `ctl_path` setting is now
`pods_path`.

## Usage

Add the **AirPods** widget to a bar from Settings → Bar. The icon stays hidden
until AirPods are connected (see `hide_when_disconnected`).

- **Left click** opens the panel.
- **Right click** cycles the listening mode without opening anything.

The panel is also available directly:

```sh
noctalia msg panel-toggle harveywuk/airpods:panel
```

## Settings

| Setting | Type | Default | Description |
| --- | --- | --- | --- |
| `pods_path` | file | empty | Path to `pods`. Leave empty to find it on `PATH`. |
| `hide_when_disconnected` | bool | `true` | Leave the bar entirely rather than sitting there with nothing to say. |

## IPC

The service exposes events you can trigger from a compositor keybind, a hook, or
the terminal. The main one is cycling the listening mode — the same action as
right-clicking the bar widget:

```sh
noctalia msg plugin harveywuk/airpods:service all cycle-noise
```

Bind it in Hyprland, for example:

```conf
# ~/.config/hypr/hyprland.conf
bind = SUPER, N, exec, noctalia msg plugin harveywuk/airpods:service all cycle-noise
```

| Event | Effect |
| --- | --- |
| `cycle-noise` | Cycle the listening mode through the modes the connected device actually has. |
| `refresh` | Re-read the daemon's status file immediately. |

## Notes

- The daemon publishes to `$XDG_STATE_HOME/pods/status.json` (falling back to
  `~/.local/state/pods/status.json`) and removes the file when it stops. The
  service polls that file; an absent file is shown as "pods is not running".
- Each control runs `pods set <key> <value>`; a refusal from the daemon, such as
  changing the listening mode with no bud in an ear, shows in the panel.
- Controls are optimistic: the panel reflects a click immediately and snaps back
  only if the daemon rejects it or does not confirm within a few seconds.
- The panel reads the daemon's capability keys, so it only draws the modes and
  toggles the connected device actually supports (a plain AirPods 4 gets no
  listening section, an AirPods Max gets one battery and no One-Bud ANC).

## License

The Lua/UI plugin is MIT (see `LICENSE`). It is based on thisisgm's MIT-licensed
Omarchy widget. The **pods** daemon it drives is a separate MIT-licensed work by
Superwhisper and is not distributed with this plugin.
