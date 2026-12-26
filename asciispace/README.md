# asciispace

Pick a live ASCII wallpaper from 38 scenes, or turn a photo into text art. Try different colors, movement and seasonal effects in a live preview before switching on the wallpaper.

## Plugin

| Field | Value |
| --- | --- |
| ID | `dr6m6/asciispace` |
| Entries | Bar widget `asciispace`, panel `studio`, service `engine`, shortcut `toggle`, desktop widget `lock`, layer `background` |

## Requirements

Install [asciispace 0.15.0](https://github.com/dr6m6/asciispace/blob/v0.15.0/docs/packages.md) and make sure Noctalia can run `asciispace-render`, `node` (22.2 or newer), `ffmpeg` and `sh` on its PATH. The renderer is a separate native executable. This package asks it for pixels and displays them through Noctalia's layer and widgets. No browser is needed for this plugin. Keep the standalone wallpaper switched off while using this one.

## Usage

Enable the plugin and open its studio.

```sh
noctalia msg panel-toggle dr6m6/asciispace:studio
```

Add **asciispace** to the bar in Settings → Bar → Widget list. Left-click the sparkle to open the studio or right-click it to toggle the wallpaper. Add the **asciispace** shortcut to the control center for a second toggle.

Choose Classics, Space, Ocean or Animals below the preview, then select a scene. Edit its palette and motion, or choose an image from disk. Switch on the wallpaper in the upper right. The background layer shows the same scene on all displays at up to 30 fps. Changing Noctalia's wallpaper path stops the animation. This layer ignores clicks, so pets follow their own paths.

New photos keep their colors. After applying a palette, click **Image → Original colors** to restore the photo without changing its framing or motion. For older grayscale imports, choose the original file again.

The optional **lock** widget displays the active scene to anyone who can see your locked screen, including personal photos. Put it behind your clock and login controls. See the [placement example](https://github.com/dr6m6/asciispace#live-lock-screen).

## Settings

| Lock widget setting | Default | Effect |
| --- | --- | --- |
| `monitor` | Empty | Output connector used for sizing. Follows the focused output when empty. |
| `raise_shape` | 0 | Raise the subject on lock by 0 to 35 percent of the screen height. |

## IPC

```sh
noctalia msg plugin dr6m6/asciispace:engine all on
noctalia msg plugin dr6m6/asciispace:engine all off
noctalia msg plugin dr6m6/asciispace:engine all toggle
noctalia msg plugin dr6m6/asciispace:engine all preset 6
```

Preset numbers 1 to 7 select Frost, Dusk, Eclipse, Jupiter, Helix, Koi and Hamster.

## Notes

The service remembers the scene, palettes, templates and resized color copies of imported pictures in the plugin data directory. The file browser lists local folders, mounted drives and bookmarks. It caches thumbnails under `$XDG_CACHE_HOME/asciispace/thumbs`. FFmpeg decodes pictures locally. The renderer uses private sockets under `$XDG_RUNTIME_DIR` for the preview, background and lock screen. If you opt into the lock transition setup, the plugin also updates its own lockscreen.toml and a temporary backdrop there. No network access or code downloads are needed.
