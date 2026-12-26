# Wallpaper Widget

A cinematic horizontal wallpaper switcher carousel and interactive bar widget for Noctalia.

## Plugin

| Field | Value |
| --- | --- |
| ID | `ashur-d/wallpaper-widget` |
| Entries | Panel: `hub`; bar widget: `widget`; shortcut: `toggle` |

## Usage

Wallpaper Widget provides convenient ways to browse and switch your desktop wallpapers:

### Visual Carousel Panel

Open the floating carousel panel directly or bind it to a custom compositor keybind:

```sh
noctalia msg panel-toggle ashur-d/wallpaper-widget:hub
```

- **Cinematic Carousel**: Focus on your wallpapers with an active center spotlight card and adjacent previews.
- **Active Indicator**: The currently active wallpaper is highlighted with a primary accent border and active badge.
- **Fast Keyboard Navigation**: Browse with arrow keys (`Left` / `Right` / `Up` / `Down`), hold one to keep going, and apply with `Enter`.
- **Search**: Press `/` or click **Search** and type part of a file name.
- **Sort Order**: Choose **Name**, **Newest** or **Shuffle** at the top, or press `s` to cycle through them. The choice is remembered, and Shuffle makes a new order each time the carousel opens.
- **Per-Monitor Wallpapers**: With more than one monitor, choose which one to change at the top right, or press `m` to cycle through them.
- **Undo**: Press `u` or click **Undo** to go back to the previous wallpaper, up to 10 changes. The notification shown after a change has an **Undo** button too.
- **Quick Actions**: Press `Space` to instantly apply a random wallpaper.
- **Instant Switch**: Uses in-process wallpaper switching for seamless transitions with zero latency.

### Bar Widget

Add the `widget` entry to your Noctalia bar:
- **Left click**: Toggles the Wallpaper Widget carousel panel.
- **Right click**: Immediately picks and applies a random wallpaper.
- **Scroll wheel down / up**: Cycles to the next or previous wallpaper.
- **Custom folder**: When `wallpaper_dir` is set, right click and scrolling use that folder, like the carousel.
- **Tooltip**: Displays the currently active wallpaper filename and control tips.

### Control Center Shortcut

Add the `toggle` shortcut to your Control Center to toggle the widget panel with a single click.

### Performance & Background Thumbnail Caching

Wallpaper Widget automatically generates and caches downscaled thumbnails (up to 960x540) in `~/.cache/noctalia/wallpaper-widget/thumbnails/` for buttery-smooth 60 FPS carousel navigation:
- **Low-Priority Background Processing**: Runs thumbnail jobs in the background with `nice -n 19` so your desktop compositor and user input never hitch.
- **Auto-Detection**: Automatically detects `magick` (ImageMagick 7), `convert` (ImageMagick 6), or `ffmpeg`.
- **Graceful Fallback**: If none of these image utilities are installed, Wallpaper Widget falls back to original wallpaper files with zero required dependencies.

## Settings

Configure Wallpaper Widget in **Settings -> Plugins -> Wallpaper Widget**:

| Setting | Type | Default | Description |
| --- | --- | --- | --- |
| `wallpaper_dir` | `folder` | *(empty)* | Path to your wallpapers directory. Leave empty to automatically use Noctalia's configured wallpaper folder. |
| `notify_on_change` | `bool` | `true` | Send a desktop notification whenever the wallpaper is switched. |
| `osd_on_change` | `bool` | `false` | Briefly show the wallpaper name in Noctalia's on-screen popup whenever the wallpaper is switched, including by scrolling on the bar widget. |
| `close_on_apply` | `bool` | `false` | Automatically close the Wallpaper Widget carousel after applying a wallpaper. |

## License

MIT
