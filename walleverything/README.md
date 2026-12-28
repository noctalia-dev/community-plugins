# WallEverything

One browser for all your wallpapers: images and videos from your own folders, your favorites, Wallhaven,
MoeWalls, MotionBGS and GitHub wallpaper collections, plus your Wallpaper Engine wallpapers from the Steam
Workshop (scenes, web and video wallpapers, with per-wallpaper scene settings). Filter, sort, preview (videos
play right in the panel), download and set them per monitor from one place. Video wallpapers are played with
`mpvpaper` and Wallpaper Engine scenes with `linux-wallpaperengine`, so no separate live wallpaper plugin is
needed, and wallpapers can rotate on a timer.

## Plugin

| Field | Value |
| --- | --- |
| ID | `v1rus-dev/walleverything` |
| Entries | Bar widget: `button`; panel: `browser`; service: `service`; shortcut: `shortcut` |

## Requirements

- `python3` runs the helper script `walls.py` (standard library only).
- `ffmpeg` and `ffprobe` make thumbnails of local files, read video sizes, cut video previews into frames, crop
  images and take the frame of a video wallpaper used for the theme colors.
- `mpvpaper` plays video wallpapers (version 1.9 or newer for the window-based pause modes).
- `mpv` opens a video preview in a window ("Open in mpv").
- Optional, for the **Wallpaper Engine** source: Steam with Wallpaper Engine installed (a paid app; it is a
  Windows app, so enable Steam Play for it, scenes need its assets) and `linux-wallpaperengine` for scene and
  web wallpapers. Without them the source stays empty and everything else works as usual. The source shows the
  first missing piece (Steam, Wallpaper Engine, `linux-wallpaperengine`, Workshop items) with a button: the store
  page, Steam, installing `linux-wallpaperengine-git` from the AUR in a terminal (paru or yay), or the project's
  install instructions on other distributions. Video wallpapers from the Workshop work without
  `linux-wallpaperengine`; rotation skips scenes while it is missing.

## Usage

Add the **WallEverything** bar widget (`button`) or the control center shortcut (`shortcut`), or open the panel
directly:

```sh
noctalia msg panel-toggle v1rus-dev/walleverything:browser
```

Left click on the bar widget opens the browser, right click switches to the next wallpaper.

1. Pick a source at the top left: **My library**, **Favorites**, **MoeWalls (video)**, **MotionBGS (video)**,
   **Wallhaven**, **Wallpaper Engine (Steam)** or one of the **GitHub** collections from the settings.
2. Narrow the grid with the type (images / videos), category, minimum resolution and search, and choose a sort
   order. Categories come from the source: site categories, Wallhaven's general/anime/people, the top-level
   folders of a GitHub repository, or the sub-folders of your library.
3. Click a wallpaper to open it. Videos start playing as a preview, GitHub images load a larger version.
4. Choose **All monitors** or one monitor and press **Set wallpaper**. Remote wallpapers are downloaded into
   your image or video folder first; **Download** only saves them. The star adds a wallpaper to favorites.
5. For images, **Crop** chooses the visible part first: the frame has the shape of the selected monitor, the
   sliders set the zoom (1–4×) and the horizontal and vertical position, and the preview shows exactly what
   will be on the screen. **Set wallpaper** saves the cropped copy (scaled to the monitor width) and sets it;
   the original file is not changed. The frame position is remembered per image.

### Wallpaper Engine

**Where the wallpapers come from.** The plugin does not download Wallpaper Engine wallpapers itself. It lists
what Steam has already downloaded:

1. Own Wallpaper Engine on Steam and install it (it is a Windows app: Properties → Compatibility → force a
   Steam Play / Proton version, then Install). Scenes need its `assets` folder.
2. Open the Wallpaper Engine Workshop in Steam (the **Open Workshop** button in the panel does this) and
   **Subscribe** to wallpapers.
3. Steam downloads them to `steamapps/workshop/content/431960/<id>/` in one of your Steam libraries.
4. Pick the **Wallpaper Engine (Steam)** source again: new wallpapers show up. Unsubscribing in Steam removes them.

The source scans every Steam library (native and Flatpak Steam). Categories are the types: `scene`, `video`,
`web`. Video wallpapers play through `mpvpaper` like any other video; scene and web wallpapers run one
`linux-wallpaperengine` per monitor on the bottom layer. Noctalia gets a full-size frame of the wallpaper as
its wallpaper (see Files below), so the theme colors follow the live wallpaper. The **Steam** button on a wallpaper opens its Workshop page.

**Scene settings.** Scene and web wallpapers have a **Scene settings** button. It holds, per wallpaper:

- the engine options of `linux-wallpaperengine`: mute and volume, keep sound while other apps play audio,
  audio processing (audio-reactive effects), particles, mouse interaction, parallax, FPS limit, pause under
  fullscreen windows, scaling (fill / fit / stretch / wallpaper default) and texture edge mode;
- the wallpaper's own properties from its `project.json` (toggles, sliders, lists, colors, text), shown and
  hidden by their conditions the same way Wallpaper Engine does, passed with `--set-property`.

**Save** stores the settings in `we-options.json` in the plugin data folder (only values that differ from
the wallpaper's defaults) and restarts the wallpaper where it plays; **Reset** goes back to the defaults.
Wallpaper Engine features that `linux-wallpaperengine` does not implement (some shader effects, media
integration, user shortcuts and textures) cannot be configured here.

The footer shows what is on every monitor, with **Stop video** while a video wallpaper plays.

## Settings

| Setting | Type | Default | Description |
| --- | --- | --- | --- |
| `image_dir` | `folder` | *(empty)* | Folder of image wallpapers, also where downloaded images go. Empty uses the XDG Pictures folder. |
| `video_dir` | `folder` | *(empty)* | Folder of video wallpapers, also where downloaded videos go. Empty uses the XDG Videos folder. |
| `github_repos` | `string_list` | 8 popular collections | GitHub repositories offered as sources: `owner/name` or any GitHub link to the repo (public repos only). The file list and image sizes are cached until the reload button next to the source is pressed. |
| `wallhaven_api_key` | `string` | *(empty)* | Optional Wallhaven API key; raises the rate limit. Only SFW results are requested. |
| `motionbgs_quality` | `select` | `4k` | MotionBGS file to download: `4k` (3840×2160) or `hd` (1920×1080). |
| `video_mute` | `bool` | `true` | Plays video and Wallpaper Engine wallpapers without sound. |
| `video_hwdec` | `bool` | `true` | GPU video decoding (`hwdec=auto`). |
| `video_auto_pause` | `select` | `full` | Pauses video wallpapers: `off`, `hidden` (wallpaper fully covered), `full` (a fullscreen window), `max` (a maximized or fullscreen window). |
| `we_fps` | `int` | `30` | Frame rate limit for Wallpaper Engine scene and web wallpapers. |
| `we_interactive` | `bool` | `true` | Lets scene wallpapers react to the mouse (cursor effects and parallax). |
| `rotation_enabled` | `bool` | `false` | Changes the wallpaper on a timer. |
| `rotation_minutes` | `int` | `30` | Rotation interval in minutes. |
| `rotation_source` | `select` | `favorites` | Where rotation picks from: downloaded `favorites`, the whole `library`, library `images` or library `videos`. |
| `rotation_per_output` | `bool` | `false` | Picks a different wallpaper for every monitor. |
| `glyph` | `glyph` | `photo` | Bar widget icon. |

## IPC

```sh
noctalia msg plugin v1rus-dev/walleverything:service all next              # next wallpaper (rotation source)
noctalia msg plugin v1rus-dev/walleverything:service all apply <path>      # set an image or video file on all monitors
noctalia msg plugin v1rus-dev/walleverything:service all stop-video [DP-1] # remove video wallpapers (all or one monitor)
noctalia msg plugin v1rus-dev/walleverything:service all reapply           # restart the assigned video wallpapers
```

`stop-video` removes the video from the monitor and gives it its image wallpaper back; it does not pause.
`reapply` restarts the videos that are still assigned, for example after `mpvpaper` crashed or a monitor was
reconnected; a monitor cleared with `stop-video` stays on its image.

## Notes

- **niri overview.** Videos and Wallpaper Engine scenes play on the `background` layer, and Noctalia's own
  wallpaper surface is removed while they play. If your niri config places Noctalia's wallpaper in the overview
  backdrop, add the players to that rule, or the overview shows a plain background:

  ```kdl
  layer-rule {
      match namespace="^noctalia-wallpaper"
      match namespace="^mpvpaper$"
      match namespace="^linux-wallpaperengine"
      place-within-backdrop true
  }
  ```

  niri gives no mouse input to surfaces in the backdrop, so with this rule Wallpaper Engine scenes do not react
  to the mouse.
- **Network.** The plugin talks to `moewalls.com` and `motionbgs.com` (their pages are parsed, as they have no
  API), `wallhaven.cc` (official API), `api.github.com` (one file-list request per collection, cached until
  you press the reload button next to the source; the unauthenticated limit is 60 requests per hour) and
  `raw.githubusercontent.com`. To show the size of a GitHub image without downloading it, the first 4 KB of the
  file are requested; the sizes are cached the same way. Files stored in Git LFS are detected from that request
  and loaded from `media.githubusercontent.com`.
  GitHub thumbnails are resized by the public image proxy `wsrv.nl`, which therefore sees the URLs of those
  public images.
- **Files.** Downloads go to `image_dir` / `video_dir`. Favorites, the list of downloads, the video
  assignments, the remembered crop frames, the last 30 cropped images (`cropped/`) and the Wallpaper Engine scene
  settings (`we-options.json`) are stored in the plugin data folder, as well as one full-size frame per monitor of the
  video or live wallpaper on it (`stills/`; videos: cut by `ffmpeg` at 1 s, Wallpaper Engine scenes: taken by
  `linux-wallpaperengine --screenshot` on their first start). It is set as Noctalia's wallpaper, so the theme colors
  (palette source *Wallpaper*), the lock screen and the greeter follow the video instead of the last image. Steam libraries are only read. Thumbnails, preview frames, GitHub file lists and image
  sizes are cached in `~/.cache/noctalia/walleverything`; preview frames are deleted when the preview is
  closed. Once a day thumbnails not shown for 30 days are removed, then the oldest while the folder is
  over 200 MB.
- **Processes.** `walls.py` (Python), `ffmpeg`/`ffprobe`, one `mpvpaper` or `linux-wallpaperengine` per monitor
  with a live wallpaper (started detached, stopped by its recorded pid after checking the process name), and `mpv` for "Open in mpv".
  `xdg-open` opens `steam://` links (Workshop, a wallpaper's Workshop page, installing Wallpaper Engine). The
  install button of the Wallpaper Engine source runs `paru`/`yay -S --needed linux-wallpaperengine-git` in a
  terminal, only when pressed. Downloads run detached so
  they finish even when the panel is closed.
- While a video plays on a monitor, Noctalia's own wallpaper is disabled there. Disabling the plugin stops
  the videos and gives the monitors their image wallpaper back.
- Do not run another live wallpaper plugin (such as `noctalia/mpvpaper` or `tadomika_ari/w-engine`) at the same time.
