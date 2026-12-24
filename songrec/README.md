# SongRec

SongRec identifies the song that is playing on your speakers. Click the bar icon
and it records a few seconds of audio, asks Shazam through the `songrec` command
line tool, then shows the cover art, the artist, the album and a history list in
a panel.

![SongRec panel](thumbnail.webp)

<video controls src="runtime.mp4" aria-label="SongRec runtime demo"></video>

## Plugin

| Field | Value |
| --- | --- |
| ID | `nakedlittlezombie/songrec` |
| Entries | Bar widget: `bar`; panel: `panel`; service: `engine` |

| Entry | Purpose |
| --- | --- |
| `bar` | Bar icon with the last recognized title; a click starts a recognition and opens the panel |
| `panel` | Audio input picker, recognition result with cover art, and the recognition history |
| `engine` | Runs `songrec`, parses its JSON, downloads the cover art and keeps the history |

## Usage

1. Enable **SongRec** in **Settings → Plugins**.
2. Add the **SongRec** widget to a bar.
3. Play a song and click the icon. The panel opens and shows **Listening…**.
4. When Shazam answers, the panel shows the cover art, title, artist, album and
   genre. **Search on YouTube** opens the song in your browser.
5. Every result is added to **Recognition history**. Click a row to search that
   song on YouTube, or **Clear history** to empty the list.

Open the panel without listening:

```sh
noctalia msg panel-toggle nakedlittlezombie/songrec:panel
```

### Audio input

The panel has a **Device** dropdown at the top. The first entry, **Default output
monitor**, listens to what the default output plays, so speakers work without any
setup. The other entries are the inputs `songrec` reports for this machine, which
is where a microphone or a specific monitor appears.

The choice is saved in the plugin data directory (`device.json`) and reused after
a restart. Clear the plugin data, or pick the first entry again, to go back to the
default output monitor.

The bar icon turns primary after a match and warning while it listens. With
**Show song title on the bar** enabled, the icon is followed by the last title;
turn it off for the icon alone.

## Requirements

- Noctalia plugin API 43 or newer.
- `songrec` on `PATH` (package `songrec` on Arch Linux, Debian and Ubuntu). The
  plugin calls `songrec recognize -j` and `songrec recognize --list-devices`.
- `pactl` (package `libpulse` or `pipewire-pulse`) to read the default output
  sink. Without it, an explicit device must be picked in the dropdown.
- `xdg-open` for the YouTube search buttons.

## Settings

| Setting | Scope | Default | Effect |
| --- | --- | --- | --- |
| `request_timeout` | Plugin | `20` | Seconds one recognition listens before it stops. Range 5 to 60. Raise it for quiet or unfamiliar audio. |
| `show_title` | Bar widget | On | Shows the last recognized title next to the bar icon. Off leaves the icon alone. |

The audio device is not a text setting: it is the **Device** dropdown in the
panel, because the list comes from `songrec` itself.

## IPC

```sh
noctalia msg plugin nakedlittlezombie/songrec:engine all recognize
noctalia msg plugin nakedlittlezombie/songrec:engine all clear
noctalia msg plugin nakedlittlezombie/songrec:engine all devices
noctalia msg plugin nakedlittlezombie/songrec:engine all device <device-id>
```

- `recognize` runs one recognition, the same work a click does.
- `clear` empties the recognition history and deletes its cover images.
- `devices` refreshes the device list from `songrec`.
- `device <device-id>` selects an input; an empty id means the default output
  monitor.

## Notes

- **Processes:** `songrec` once per recognition and once to list devices, `pactl`
  to read the default sink, `xdg-open` for a search. Nothing else is spawned.
- **Network:** SongRec sends an audio fingerprint, not the recording, to the
  Shazam servers and receives the metadata. The cover art is downloaded from the
  Shazam image CDN. No other network call is made.
- **Privacy:** audio is captured only after you click the icon or send
  `recognize`. The plugin never listens in the background.
- **Files:** `history.json`, `device.json` and one `cover-<tagid>.jpg` per
  recognized song are written to the plugin data directory. Covers that leave the
  history are deleted.
- **History:** the newest 20 results are kept, deduplicated by artist and title.
- **SongRec files:** SongRec's own history, favorites and settings under
  `~/.config/songrec` are never read or changed by this plugin.

## License

The plugin is released under the MIT License.

Third-party software: this plugin runs [SongRec](https://github.com/marin-m/SongRec),
which is licensed under the GNU General Public License v3.0. SongRec is a separate
program that the plugin starts as a process; no SongRec code is copied into or
linked with this plugin. Shazam metadata and cover art belong to their respective
owners.
