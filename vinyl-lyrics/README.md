# Vinyl Lyrics

Vinyl Lyrics adds a music overlay to Noctalia with a spinning album cover, karaoke-style lyrics, and quick access to playback controls. It also shows recently played tracks and the status of connected Bluetooth headphones.

![Expanded player with synchronized lyrics](screenshots/player.png)

## Plugin

| Field | Value |
| --- | --- |
| ID | `xomis/vinyl-lyrics` |
| Entries | Service: `media`; layers: `disc`, `player-body` |

## Requirements

- Noctalia with Plugin API 52 or newer and an MPRIS-compatible media player.
- `noctalia` on PATH for media controls and the optional Oppo Pods integration.
- `busctl` for direct MPRIS seeking, shuffle, and repeat.
- `bluetoothctl` and `env` for Bluetooth headset status.
- `magick` from ImageMagick for local cover thumbnails.
- The [Oppo Pods plugin](https://github.com/noctalia-dev/community-plugins/tree/main/oppo-pods) is optional. It provides individual earbud and case battery levels and noise control on compatible devices.

## Usage

Enable **Vinyl Lyrics** from the community plugin source. Start playback in an MPRIS player. The `media` service shows a track announcement in the `disc` layer when a new track starts. This command opens and closes the full player, which uses both the `disc` and `player-body` layers.

```sh
noctalia msg plugin xomis/vinyl-lyrics:media all toggle-player
```

Click a timed lyric line or the progress bar to seek. When only plain lyrics are available, the panel shows them for reading. Adjust the timing with **−** and **+** below the lyrics. The adjustment is saved per track and can be reset beside its value.

Click the track title or the history button below the lyrics to see the last six tracks. If you close the player while viewing history, it reopens to the same view. While history is selected, new lyrics requests wait until you switch back to the lyrics view.

![Listening history and Oppo Pods controls](screenshots/history.png)

### Hyprland shortcuts and wheel scrolling

Add this example to your Hyprland Lua configuration. Choose a different shortcut if `Super+Tab` is already assigned.

```lua
local vinyl = "noctalia msg plugin xomis/vinyl-lyrics:"
local playerLayer = "noctalia-plugin:xomis/vinyl-lyrics:player-body"

hl.bind("SUPER + Tab", hl.dsp.exec_cmd(vinyl .. "media all toggle-player"))

local function onVinylPanel(callback, hitTest)
    for _, surface in ipairs(hl.get_layers()) do
        if surface.mapped and surface.namespace == playerLayer then
            if not hitTest or hitTest(surface) then
                callback()
                return
            end
        end
    end
end

hl.bind("Escape", function()
    onVinylPanel(function()
        hl.exec_cmd(vinyl .. "media all close-player")
    end)
end, { non_consuming = true })

local function overLyrics(surface)
    local cursor = hl.get_cursor_pos()
    if not cursor or not surface.monitor then return false end
    local x = cursor.x - surface.monitor.x - surface.x
    local y = cursor.y - surface.monitor.y - surface.y
    local scale = surface.w / 350
    return x >= 12 * scale and x < surface.w - 12 * scale
        and y >= 100 * scale and y < surface.h - 132 * scale
end

local function scrollLyrics(direction)
    onVinylPanel(function()
        hl.exec_cmd(vinyl .. "player-body all lyrics-scroll " .. direction)
    end, overLyrics)
end

hl.bind("mouse_up", function() scrollLyrics("up") end, { non_consuming = true })
hl.bind("mouse_down", function() scrollLyrics("down") end, { non_consuming = true })
```

## Settings

Open **Settings → Plugins → Vinyl Lyrics** or run `noctalia msg settings-open-plugin xomis/vinyl-lyrics`.

| Setting | Type | Default | Description |
| --- | --- | --- | --- |
| `announcement_seconds` | `double` | `4.2` | Seconds an announcement stays fully open. |
| `lyric_rows` | `int` | `8` | Visible lyric rows. Changes the height of the player. |
| `scroll_step` | `int` | `10` | Number of lyric rows per mouse wheel step. |

## IPC

```sh
noctalia msg plugin xomis/vinyl-lyrics:media all toggle-player
noctalia msg plugin xomis/vinyl-lyrics:media all close-player
noctalia msg plugin xomis/vinyl-lyrics:player-body all lyrics-scroll up
noctalia msg plugin xomis/vinyl-lyrics:player-body all lyrics-scroll down
```

## Notes

- Lyrics queries send track title, artist, and, for LRCMux when available, duration to [LRCMux](https://lrcmux.dev/) and [LRCLIB](https://lrclib.net/). Remote artwork is downloaded from the media player's artwork URL.
- The plugin's Noctalia data directory holds track history, saved timing offsets, and cover thumbnails. History and thumbnails are limited to six entries.
- Generic Bluetooth detection reads connected audio devices using BlueZ. With Oppo Pods enabled, the plugin also reads its runtime status file and forwards compatible noise-control actions.
- The MIT license applies to the plugin code. Artwork shown in screenshots belongs to its respective owners.
