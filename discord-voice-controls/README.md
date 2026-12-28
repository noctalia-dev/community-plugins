# Discord Voice Controls

Discord voice and DM calls in the Noctalia bar. The widget shows who you're talking to and has mute and deafen
buttons; the panel adds volume sliders, per-person volume, and recent calls to rejoin.

![Bar widget in a group call](screenshots/bar.webp)

- **Knows who you're calling.** In a DM or group call the bar shows the other person's avatar and name ("Alice",
  "Alice, Bob +1"). While ringing it shows "Calling…". In a server channel it shows the server icon, channel name,
  member count, and whoever is speaking.
- **Inline controls.** Mic and headphone buttons sit in the bar while you're in a call. Right-click to mute,
  middle-click to deafen, scroll to change mic (or output) volume.
- **Compact panel.** Ping and call duration, mute/deafen/leave, mic and output sliders, and the participant list.
  Click a participant for a 0–200% volume slider and "Mute for me". Outside a call, it lists recent calls and
  channels to rejoin.
- **Works with Vesktop, Discord, Equibop and Flatpak installs**, over Discord's local RPC socket.

![Panel in a group call](screenshots/panel.webp)

## Plugin

| Field | Value |
| --- | --- |
| ID | `mouizahmed/discord-voice-controls` |
| Entries | Bar widget: `bar`; panel: `panel`; service: `bridge` |

## Requirements

- Noctalia v5.6.0 or newer (plugin API 56).
- `python3` 3.10 or newer on `PATH` (standard library only). It runs the bridge that talks to Discord.
- A running Discord desktop client: Discord, Vesktop, Equibop, or a Flatpak build. The web app has no RPC socket.
- A one-time authorization in Discord (see Usage).

## Usage

1. Enable `mouizahmed/discord-voice-controls`, then add the bar widget `mouizahmed/discord-voice-controls:bar` to a
   bar, either in Settings or in `config.toml`:

   ```toml
   [bar.default]
   end = [..., "discord", ...]

   [widget.discord]
   type = "mouizahmed/discord-voice-controls:bar"
   ```

2. Click the widget and select **Authorize**, then approve the prompt in Discord. After that the widget follows
   your calls automatically.

Open or close the panel from a keybind or script with:

```sh
noctalia msg panel-toggle mouizahmed/discord-voice-controls:panel
```

### Bar gestures

| Gesture | Action |
| --- | --- |
| Left click | Open the panel (launches Discord if it isn't running) |
| Right click | Toggle mute (authorize when signed out) |
| Middle click | Toggle deafen |
| Scroll | Mic volume ±5% (or output volume, or nothing; see `scroll_action`) |

Any gesture can be rebound in `[widget.<name>.actions]`, like other Noctalia widgets.

### Keyboard shortcuts

Plugins can't register global shortcuts, so bind the [IPC](#ipc) commands in your compositor. This works
system-wide, unlike Discord's own keybinds, which on Wayland usually only fire while the Discord window is focused.
The examples use `Mod+Shift+M` to mute, `Mod+Shift+D` to deafen and `Mod+Shift+H` to hang up.

**niri** (`binds { }` in `config.kdl`):

```kdl
Mod+Shift+M { spawn-sh "noctalia msg plugin mouizahmed/discord-voice-controls:bridge all toggle_mute"; }
Mod+Shift+D { spawn-sh "noctalia msg plugin mouizahmed/discord-voice-controls:bridge all toggle_deaf"; }
Mod+Shift+H { spawn-sh "noctalia msg plugin mouizahmed/discord-voice-controls:bridge all leave"; }
```

**Hyprland** (`hyprland.lua`):

```lua
local discord = "noctalia msg plugin mouizahmed/discord-voice-controls:bridge all "
hl.bind("SUPER + SHIFT + M", hl.dsp.exec_cmd(discord .. "toggle_mute"))
hl.bind("SUPER + SHIFT + D", hl.dsp.exec_cmd(discord .. "toggle_deaf"))
hl.bind("SUPER + SHIFT + H", hl.dsp.exec_cmd(discord .. "leave"))
```

**Sway / Scroll** (`~/.config/sway/config`):

```bash
set $discord noctalia msg plugin mouizahmed/discord-voice-controls:bridge all
bindsym $mod+Shift+m exec $discord toggle_mute
bindsym $mod+Shift+d exec $discord toggle_deaf
bindsym $mod+Shift+h exec $discord leave
```

**Umbriel** (`~/.config/umbriel/config.toml`):

```toml
[keybinds]
"Mod+Shift+M" = "spawn noctalia msg plugin mouizahmed/discord-voice-controls:bridge all toggle_mute"
"Mod+Shift+D" = "spawn noctalia msg plugin mouizahmed/discord-voice-controls:bridge all toggle_deaf"
"Mod+Shift+H" = "spawn noctalia msg plugin mouizahmed/discord-voice-controls:bridge all leave"
```

## Settings

Plugin setting:

| Setting | Type | Default | Description |
| --- | --- | --- | --- |
| `client_command` | `string` | `""` | Command used to launch Discord. Empty auto-detects Vesktop, Discord, Equibop and Flatpak installs. Advanced. |

Bar widget settings:

| Setting | Type | Default | Description |
| --- | --- | --- | --- |
| `show_title` | `bool` | `true` | Show the call name: the people you're calling, or the voice channel. |
| `show_server_icon` | `bool` | `true` | Show the server icon in voice channels, followed by the avatars of whoever is speaking. |
| `show_controls` | `bool` | `true` | Show mute and deafen buttons in the bar during a call. |
| `controls_when_idle` | `bool` | `false` | Keep the mute and deafen buttons visible outside calls. |
| `show_hangup` | `bool` | `false` | Add a leave button next to mute and deafen. |
| `scroll_action` | `select` | `input` | What scrolling adjusts: `input` (mic volume), `output` (output volume) or `none`. Steps are 5%. |
| `hide_when_idle` | `bool` | `false` | Hide the widget entirely when you're not in a call. |
| `glyph` | `glyph` | `brand-discord` | Icon shown outside calls. |

## IPC

Commands go to the `bridge` service:

```sh
noctalia msg plugin mouizahmed/discord-voice-controls:bridge all <command> [payload]
```

| Command | Payload | Effect |
| --- | --- | --- |
| `toggle_mute` | | Toggle mic mute. Unmuting also undeafens, as in Discord. |
| `toggle_deaf` | | Toggle deafen. |
| `leave` | | Leave the current call or voice channel. |
| `input_volume` | `80` or `{"delta":-10}` | Set or change mic volume (0–100). |
| `output_volume` | `150` or `{"delta":5}` | Set or change output volume (0–200). |
| `authorize` | | Start the Discord authorization prompt. |
| `refresh` | | Re-read the current call, including renamed channels and groups. |
| `dump` | | Log a state summary. |
| `restart` | | Restart the bridge process. |

## Notes

- **How it works.** The `bridge` service runs `python3 -B bridge/main.py`, which keeps one local RPC session with your
  Discord client over its Unix socket (only sockets owned by your user are used) and streams state back to the
  widget and panel. Clicks in the bar and panel are passed to the bridge as small JSON files in
  `$XDG_RUNTIME_DIR/noctalia-mouizahmed-discord-voice-controls/cmd/`, so no process is spawned per click. The bridge
  reconnects when Discord restarts.
- **Authorization relies on StreamKit.** Discord only grants voice RPC scopes to allow-listed apps, so the plugin
  uses Discord StreamKit's public client ID and its token exchange at `streamkit.discord.com`, as OBS overlays do.
  Scopes: `rpc`, `rpc.voice.read`, `rpc.voice.write`. The plugin has no access to messages. If Discord changes or
  retires StreamKit, authorization stops working until the plugin is updated.
- **Token.** Stored in the plugin data directory as `token.json` (mode `0600`). It is only sent to your local
  Discord client and never passes through Luau or process arguments. StreamKit tokens can't be refreshed; when one
  expires you get a notification with an **Authorize** button.
- **Network.** The token exchange above, plus avatar and server-icon downloads from `cdn.discordapp.com`.
- **Files written.** `token.json` and `recents.json` in the plugin data directory; cached images in
  `$XDG_CACHE_HOME/noctalia/mouizahmed-discord-voice-controls/`; the command inbox and a `bridge.lock` instance lock
  in the runtime directory above.
- **Processes.** `python3` for the bridge; your Discord client when you click the widget while Discord isn't
  running; `xdg-open` with a `discord://` link for "Open in Discord".
- **Volume.** Changes made over RPC belong to the RPC session, so Discord may restore earlier levels when the bridge
  disconnects.
- **Not available over RPC:** camera and screen-share state.
