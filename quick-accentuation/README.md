# Quick Accentuation

Type accents the easy way in Noctalia. Hold a key, press the activator, pick an accent, and it’s inserted right away. Also you can configure your own triggers and symbols.
Inspired by PowerToys Quick Accent, built for Noctalia on Wayland.

## Plugin

| Entry | ID |
| --- | --- |
| Plugin | `fagdev07/quick-accentuation` |
| Panel `selector` | `fagdev07/quick-accentuation:selector` |
| Panel `config` | `fagdev07/quick-accentuation:config` |
| Service `helper` | `fagdev07/quick-accentuation:helper` |

## Usage

Enable Quick Accentuation in Noctalia's plugin manager. Hold a configured trigger key, press `Space`, choose an accent, and release the trigger key to insert it.

Open the selector panel directly with:

```sh
noctalia msg panel-toggle fagdev07/quick-accentuation:selector
```

## Requirements

- `wtype`
- `python3` 3.11+
- Read access to `/dev/input/event*` (add your user to the `input` group)
- A Wayland session

### Install dependencies

**Arch Linux**
```sh
sudo pacman -S wtype python
sudo usermod -aG input "$USER"
```
Log out and back in so the group change applies.

**NixOS**
```nix
environment.systemPackages = with pkgs; [ wtype python3 ];
users.users.<your-user>.extraGroups = [ "input" ];
```
Rebuild/switch, then log out and back in.

> When installed from the Noctalia plugin store, the helper starts automatically. If you add a missing dependency later, reload the plugin or restart Noctalia.

## How it works

1. Hold a trigger key (`a e i o u n` by default).
2. Press `Space` to open the accent menu.
3. Press `Space` again to move through the options.
4. Release the trigger key to insert the selected accent instantly.
5. Press `Escape` to cancel.

You can keep typing normally while using the menu, and the accent is placed as soon as you release the key.

## Configure your own triggers

Has a config panel to customize which keys trigger the menu and which characters each one offers.
To open, press `Backspace` on the accent menu (The accentuation action would be canceled after pressing), or execute:

```sh
noctalia msg panel-toggle fagdev07/quick-accentuation:config
```

For each trigger you can define a comma-separated list of options (the first one is selected by default). It saves changes automatically so you don't have to do anything else.

## Settings

| Setting | Default | What it does |
| --- | --- | --- |
| `hold_ms` | `200` | How long a key must be held before the gesture is armed. |
| `activation_window_ms` | `650` | How long you have to press the activator after holding the key. |
| `activator_key` | `space` | Key used to open the menu and cycle through options. |
| `backspace_before_inject` | `true` | Replaces the typed trigger with the selected accent. Activator presses are erased immediately. |

## IPC

```sh
noctalia msg plugin fagdev07/quick-accentuation:selector all cycle      # next accent
noctalia msg plugin fagdev07/quick-accentuation:selector all cycle 3    # jump to accent 3
noctalia msg plugin fagdev07/quick-accentuation:selector all prev       # previous accent
noctalia msg plugin fagdev07/quick-accentuation:selector all close      # close without inserting
noctalia msg plugin fagdev07/quick-accentuation:selector all status     # log index/count
```

## Notes

- The helper starts and stops with the plugin; no manual setup needed after installation.
- Plugin data is stored in `~/.local/state/noctalia/plugins/data/fagdev07/quick-accentuation/` (`triggers.conf`, `helper.log`, `helper.lock`).
- After updating the plugin, reload or restart Noctalia so the helper restarts with the new version.

## Troubleshooting

```sh
# helper running?
pgrep -af quick-accentuation-daemon

# helper log
tail -f ~/.local/state/noctalia/plugins/data/fagdev07/quick-accentuation/helper.log
```

If nothing gets typed, check that `wtype` is available, that you are on Wayland (`echo $WAYLAND_DISPLAY`), and that your user is in the `input` group (`id`).
