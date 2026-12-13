# Capture Center

See at a glance which apps are using your camera, microphone, and screen, the way the
macOS menu bar does. Check yourself in a live camera preview, mute or adjust the
microphone, switch inputs, and stop a screen share from one menu.

![The Capture Center menu with the camera, microphone, and screen all in use](screenshots/menu.webp)

## Plugin

| Field | Value |
| --- | --- |
| ID | `voltcrash/capture-center` |
| Entries | Bar widget: `indicator`; panel: `panel`; service: `service`; shortcut: `mic-mute` |

## Requirements

- `python3` runs the bundled `capture_center.py` helper (standard library only).
- `pw-dump`, `pw-cli`, and `wpctl` from PipeWire and WirePlumber. Most distributions ship
  them in `pipewire` / `pipewire-utils` and `wireplumber`.
- `gst-launch-1.0` with the GStreamer PipeWire plugin (`pipewiresrc`) and the base and
  good plugins (`videoflip` mirrors the preview), for the camera preview. Packages are
  usually `gstreamer1-plugins-base` / `gst-plugins-base`, `gstreamer1-plugins-good` /
  `gst-plugins-good`, plus `pipewire-gstreamer` / `gst-plugin-pipewire`. Everything else
  works without it.
- For the optional virtual camera: PyGObject with GStreamer introspection
  (`python3-gobject` and `gstreamer1` on Fedora, `python-gobject` and `gstreamer` on Arch,
  `python3-gi` and `gir1.2-gstreamer-1.0` on Debian and Ubuntu), plus the GStreamer packages
  above.
- A PipeWire session. Screen sharing detection requires a portal backend that marks
  its video source with `media.role=Screen`. Unidentified video streams are omitted.

## Usage

Add the **Capture Center** widget (`indicator`) to a bar. It shows a dot for each
sensor in use: green for the camera, orange for the microphone, and purple for screen
sharing. Hover it to see which apps are capturing. While nothing is in use the widget
hides itself, unless you turn off **Hide when idle**.

![The bar widget while the camera, microphone, and screen are in use](screenshots/bar.webp)

Click the widget to open the menu, or toggle it from a keybind:

```sh
noctalia msg panel-toggle voltcrash/capture-center:panel
```

The menu has one card per sensor:

- **Camera** shows a live preview while an app uses the camera, the apps using it, and
  which camera it is. With several cameras, pick the one to preview. While no app uses the
  camera, **Show Preview** turns it on for as long as the menu stays open. There is no
  preview while an app opens the camera directly instead of through PipeWire, as Chromium
  browsers do: opening it a second time can freeze that app's video.
  If the selected camera disappears, capture stops. Reconnect it or pick another camera
  in the menu. This also applies to the virtual camera during a call.
- **Virtual camera** (turn on **Virtual camera with zoom and pan**): adds a camera named
  **Capture Center Camera** that apps can pick. The menu's preview then shows exactly what
  apps receive. Drag it to look around, scroll on it or use the slider to zoom from 1× to
  3×, and press **Reset** for the full view. The framing is kept across restarts. The real
  camera turns on only while an app or the preview reads the virtual one, and off two
  seconds after the last one stops. 1× is the camera's full view: zoom crops into it and
  scales the crop back to 720p, so it cannot go wider than the camera itself.
  Apps see it when they use PipeWire for cameras: Firefox, OBS, GNOME apps, and Chromium
  browsers once `chrome://flags/#enable-webrtc-pipewire-camera` is enabled. Without that
  flag, Chromium opens `/dev/video*` directly and lists only the real camera.
- **Microphone** lists the apps using it, lets you pick the input device, mute it, and set
  its input volume.
- **Screen Sharing** lists the apps capturing your screen, each with a **Stop Sharing**
  button.

Add the **Mic on / Mic muted** tile (`mic-mute`) from Settings → Control Center
shortcuts to mute the default microphone with one tap. Right-click the tile to open the
menu.

## Settings

| Setting | Type | Default | Description |
| --- | --- | --- | --- |
| `ignored_apps` | `string_list` | `[]` | App names or executables to leave out everywhere, for example `easyeffects`. Case-insensitive. |
| `camera_preview` | `select` | `in_use` | When the menu shows the live preview: `in_use` while an app uses the camera, `always` every time the menu opens, or `never`. Showing the preview turns the camera on. |
| `mirror_preview` | `bool` | `true` | Flip the preview horizontally, like a mirror. Apps still receive the unflipped image. |
| `virtual_camera` | `bool` | `false` | Add **Capture Center Camera**, a virtual camera with zoom and pan set from the menu's preview. Needs PyGObject with GStreamer. |
| `camera_color` | `color` | `#34C759` | Indicator color while the camera is in use. |
| `mic_color` | `color` | `#FF9F0A` | Indicator color while the microphone is in use. |
| `screen_color` | `color` | `#AF52DE` | Indicator color while the screen is being shared. |
| `scan_v4l2` | `bool` | `true` | Every 3 seconds, look for apps that open `/dev/video*` directly instead of through PipeWire. It also keeps the preview off a camera held that way. |
| `hide_when_idle` | `bool` | `true` | Widget setting: hide the bar widget while nothing is captured. |

## IPC

```sh
noctalia msg plugin voltcrash/capture-center:service all toggle-mic-mute
noctalia msg plugin voltcrash/capture-center:service all stop-sharing
noctalia msg plugin voltcrash/capture-center:service all dump
```

- `toggle-mic-mute` mutes or unmutes the default microphone.
- `stop-sharing` ends all detected screen shares.
- `dump` writes the current detection snapshot to the Noctalia log, which is useful for
  bug reports.

## Notes

- **Processes.** The service runs one long-lived `python3 capture_center.py monitor`
  process, which runs `pw-dump --monitor`. It reads the PipeWire graph and, when
  `scan_v4l2` is on, the `/proc/<pid>/fd` links of your own processes. It prints a small
  JSON snapshot whenever something changes. It keeps only the parts of the graph it
  reads, so it stays around 10 MB. It reconnects by itself when PipeWire restarts, and if
  the process ever dies, the service starts a new one within 15 seconds. Noctalia stops
  it when the plugin reloads or is disabled.
- **Camera preview.** While the menu shows the preview, it runs `python3
  capture_center.py preview`, which runs `gst-launch-1.0` to read the camera through
  PipeWire, so the app already using the camera keeps working. Frames go to Noctalia
  over a Unix socket at `$XDG_RUNTIME_DIR/capture-center/preview-<time>.sock`, only
  accessible to your user, and are never saved. The helper removes the socket and exits
  a few seconds after the menu closes, or once the camera stops sending frames. A helper
  that was killed leaves its socket behind; the next one removes it. The preview's own
  camera stream does not count as an app using the camera, and it never switches to a
  different camera when the chosen one goes away. On GStreamer 1.22 and later (checked
  with `gst-inspect-1.0 --exists videoconvertscale` when the preview starts) it converts
  and scales each frame in one pass, which roughly halves `gst-launch-1.0`'s memory.
- **Virtual camera.** With `virtual_camera` on, the monitor also runs `python3
  capture_center.py vcam`. It publishes the **Capture Center Camera** PipeWire node with
  GStreamer and, only while something reads that node, reads the real camera through
  PipeWire, crops it, and passes the frames on. It never opens a camera an app holds
  outside PipeWire, and never falls back to a different camera. The zoom, the centre, and
  the chosen camera are stored in `framing.json` in the plugin's data directory
  (`~/.local/state/noctalia/plugins/data/voltcrash/capture-center/`). The helper uses about
  45 MB, most of it GStreamer, and nothing runs when the setting is off.
- **Actions.** Muting, volume, and input selection run `wpctl set-mute`, `wpctl
  set-volume`, and `wpctl set-default`. **Stop Sharing** runs `python3 -I capture_center.py
  stop-sharing ID SERIAL`. The helper takes a fresh `pw-dump` snapshot and checks that
  the ID and serial still identify an active screen share before running `pw-cli destroy`.
- **No network access.** Nothing leaves your machine. The plugin creates only the preview
  socket and, with the virtual camera on, `framing.json`.
- **Camera settings** such as zoom or exposure are not offered: apps choose those
  themselves, and some cameras (Apple Silicon's FaceTime camera on Asahi Linux) expose
  none.
- An app counts as capturing while its PipeWire stream is running. A stream that is open
  but corked, such as a muted call, does not light the indicator. Filter chains, loopbacks,
  and level meters are not apps and never appear.
