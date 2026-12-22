# Better Wallpaper

Browse images, solid colors, GIFs and videos in one gallery. Choose a wallpaper per display, preview videos on hover and rotate a collection according to the current Noctalia theme.

## Plugin

| Field | Value |
| --- | --- |
| ID | `zigzag/better-wallpaper` |
| Entries | Bar widget: `mpvpaper`, panel: `picker`, service: `service`, shortcut: `shortcut`, layers: `background` and `handoff` |

## Requirements

- `noctalia` 5.8, plugin API 50, a Wayland compositor with layer shell, EGL and OpenGL ES 3.
- `python3` with Pillow (including WebP) and tomlkit for previews, settings and media processing.
- `mpvpaper` for video playback with the standard store installation. Install `ffmpeg` and `ffprobe` for frames, hover previews and video processing.
- `nice`, `mkdir`, `sleep` and `pkill` for scheduling, cache setup, timeouts and playback control.
- `niri` for window coverage detection, `loginctl` for lock detection, and `systemd-run` and `systemctl` for optional per-output scopes.
- The optional persistent renderer uses C++20, pkg-config, libmpv, GTK4, GTK4 Layer Shell, libepoxy, EGL and json-c. To build it manually from this plugin directory, run `bash renderer/build.sh "$PWD/bw-renderer"` and reload the plugin. The store does not compile it. Updates may require rebuilding it.

## Usage

1. Enable Better Wallpaper in Settings → Plugins. Open the picker with the command below.
2. If the official Video Wallpaper plugin is running, disable it. Use the takeover button to disable native wallpaper rendering before applying a wallpaper. To switch back, disable Better Wallpaper and re-enable the native wallpaper service in Settings → Wallpaper.
3. Choose one display or all displays. Click a tile to apply it, hover over a video for a short preview, or use the star to save a favorite.
4. Add Better Wallpaper to the bar in bar settings or to the control center shortcuts. Both open the picker. The service manages assignments. The background and handoff layers run automatically when needed.

```sh
noctalia msg panel-toggle zigzag/better-wallpaper:picker
```

## Settings

- **General** controls takeover, image fit and fill color. Directories and Screens configure shared or per-display paths. Video directory defaults to the shared folder. The bar widget glyph defaults to `library-photo`.
- **Transitions** controls the effect, duration in milliseconds, edge smoothness, startup animation and synchronization.
- **Automation** rotates images, videos or both. Set the interval in seconds, order, recursion and fullscreen behavior. Daylight matching uses Noctalia's effective theme. Unclassified files remain available for manual selection.
- **Theme** changes the shared Noctalia theme mode and palette.
- **Video options** controls mute, additional mpv options, extracting a still on stop and optional systemd scopes. Limits cover CPU quota in percent, CPU list, memory limit, CPU weight and nice level. Zero or empty limits leave the corresponding override unset.
- **Performance** controls hardware decoding and automatic pause. With the persistent renderer, lock detection and release after five seconds of coverage can suspend playback. Balanced mode defaults to display resolution at 30 FPS, Saver targets up to 720p at 24 FPS, and Original plays the source. Optimized copies use a configurable cache budget of 2048 MiB by default.

## IPC

```sh
noctalia msg plugin zigzag/better-wallpaper:service all pause
noctalia msg plugin zigzag/better-wallpaper:service all resume
noctalia msg plugin zigzag/better-wallpaper:service all clear-all
noctalia msg plugin zigzag/better-wallpaper:service all reapply
```

Pause, resume and toggle accept an optional output name. Clear takes a single output name. Reapply restores saved assignments.

## Notes

Media processing is local. The plugin writes Noctalia settings, per-display assignments, playback requests, slideshow state and favorites. It stores thumbnails, brightness data, transition frames and optimized copies in the Noctalia cache. It uses local sockets for mpv control and pixel streams. Clearing optimized copies leaves source media intact.

Based on [Noctalia Video Wallpaper](https://github.com/noctalia-dev/official-plugins/tree/main/mpvpaper) and [Noctalia's wallpaper shaders](https://github.com/noctalia-dev/noctalia/tree/v5.8.0/src/shell/render/programs). See [LICENSE](LICENSE).
