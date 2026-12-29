# Wallpaper Widget

A slanted wallpaper carousel across your screen and an interactive bar widget for Noctalia.

## Plugin

| Field | Value |
| --- | --- |
| ID | `ashur-d/wallpaper-widget` |
| Entries | Panel: `hub`; layer: `strip`; bar widget: `widget`; shortcut: `toggle` |

## Requirements

- `find`, `sh` and the usual command line tools, which every distribution has.
- `magick` (ImageMagick, or `convert` from version 6) or `ffmpeg` with `ffprobe`, optional: makes thumbnails and reads sizes and colors. Without either, the carousel loads the full pictures, and filters and sorting by size or color are not available. With both installed, ImageMagick is used.
- `gio` (GLib), optional: moves wallpapers to the trash.

## Usage

### Carousel

Open the carousel directly or bind it to a custom compositor keybind:

```sh
noctalia msg panel-toggle ashur-d/wallpaper-widget:hub
```

The buttons at the top come in three groups: finding wallpapers (search, sort, folders, filters), the selected wallpaper (theme, details, preview), and the carousel itself (monitor, layout, undo, shortcuts, settings). Most of them open a row of choices. Closing a row keeps what you chose, and its button stays outlined while something is active.

- **Slanted Strip**: Your wallpapers run across the whole screen as slanted slices that open up as they reach the middle. Click a slice to slide to it, click the middle card to apply it, and click next to the strip or press `Esc` to close it.
- **Layouts**: Press `v` or click the layout button to switch between **Strip**, **Stack** (smaller pictures behind a large one), **Fan** (like a hand of cards) and **Wall** (a grid, where `Up` / `Down` and the wheel move by a row). The choice is remembered.
- **Active Indicator**: The currently active wallpaper is outlined, and has a check mark next to its name (names can be turned off).
- **Fast Keyboard Navigation**: Browse with arrow keys (`Left` / `Right` / `Up` / `Down`), hold one to keep going, or use the mouse wheel, and apply with `Enter`.
- **Buttons by Keyboard**: `Tab` and `Shift+Tab` go through the buttons, and `Enter` or `Space` presses the highlighted one (only `Enter` while searching). The choices a button opens come right after it. The arrow keys go back to the wallpapers.
- **Search**: Press `/` or click the search button and type part of a file name.
- **Folders**: When your wallpaper folder has subfolders, press `d` or click the folder button to show one of them.
- **Filters**: Press `f` or click the filter button to show only wallpapers of one color, shape (landscape, ultrawide, portrait) or minimum size (1080p, 1440p, 4K). **Shape** and **Size** open their choices below. **Clear** turns all filters off. A wallpaper counts for every color that stands out in it. Filters and sorting by size or color need ImageMagick or `ffmpeg`, which read each wallpaper once in the background.
- **Details**: Press `i` or click the details button to turn the middle card around. Its back shows the resolution, file size, date, folder and colors, and has buttons to show the file in your file manager, copy the file or its path, and move it to the trash. `Delete` does that too. Both ask once more, and a wallpaper in use cannot be moved. Moving to the trash needs `gio`.
- **Preview**: Press `p` to see the selected wallpaper on the whole screen without applying it. Browse with the arrow keys, apply with `Enter`, or go back with `p` or a click.
- **Theme per Wallpaper**: Press `t` or click the theme button to give the selected wallpaper its own dark or light mode and colors: either made from the wallpaper, or a named theme. Named themes are Noctalia's own, the community themes it has downloaded (choose one once in Noctalia's settings to get it here), and your custom palettes. Every choice shows its colors. Click a choice again to take it back, or **Clear** to remove the whole theme. They are saved with Noctalia's wallpaper favorites, so the wallpaper gets a star in Noctalia's wallpaper panel, themes chosen there show up here, and Noctalia switches to them however the wallpaper is changed. All other wallpapers return to your general theme.
- **Shortcut List**: The most important shortcuts are listed below the carousel, and pointing at a button shows its name and key. Press `?` or click the keyboard button to hide or show them.
- **Hidden Buttons**: Press `h` to hide or show the buttons at the top. All shortcuts still work without them, and `Tab` brings them back for as long as you use it. This and the shortcut list are also in the settings, which follow what you choose with the keys once the carousel closes.
- **Sort Order**: Click the sort button or press `s` to choose **Name**, **Newest**, **Last used**, **Largest**, **Colorful**, **Color** (like a rainbow) or **Shuffle**. The choice is remembered, and Shuffle makes a new order each time the carousel opens.
- **Per-Monitor Wallpapers**: With more than one monitor, choose which one to change with the monitor button, or press `m` to cycle through them.
- **Undo**: Press `u` or click the undo button to go back to the previous wallpaper, up to 10 changes. The notification shown after a change has an **Undo** button too.
- **Settings**: The gear button opens this plugin's settings.
- **Quick Actions**: Press `Space` to instantly apply a random wallpaper.

### Bar Widget

Add the `widget` entry to your Noctalia bar:
- **Left click**: Toggles the carousel.
- **Right click**: Immediately picks and applies a random wallpaper.
- **Scroll wheel down / up**: Cycles to the next or previous wallpaper.
- **Custom folder**: When `wallpaper_dir` is set, right click and scrolling use that folder, like the carousel.
- **Tooltip**: Displays the currently active wallpaper filename and control tips.

### Control Center Shortcut

Add the `toggle` shortcut in **Settings -> Control Center** to open and close the carousel with a click.

## Settings

Configure Wallpaper Widget in **Settings -> Plugins -> Wallpaper Widget**:

| Setting | Type | Default | Description |
| --- | --- | --- | --- |
| `wallpaper_dir` | `folder` | *(empty)* | Path to your wallpapers directory. Leave empty to automatically use Noctalia's configured wallpaper folder. |
| `close_on_apply` | `bool` | `false` | Automatically close the Wallpaper Widget carousel after applying a wallpaper. |
| `notify_on_change` | `bool` | `true` | Send a desktop notification whenever the wallpaper is switched. |
| `osd_on_change` | `bool` | `false` | Briefly show the wallpaper name in Noctalia's on-screen popup whenever the wallpaper is switched, including by scrolling on the bar widget. |
| `show_names` | `bool` | `true` | Show the name of the selected wallpaper below the carousel. |
| `show_buttons` | `bool` | `true` | Show the buttons above the carousel. `h` changes it too. |
| `show_shortcuts` | `bool` | `true` | Show the list of shortcuts below the carousel. `?` changes it too. |
| `background_dim` | `int` | `35` | How much the screen behind the carousel is darkened, from 0 to 90 percent. |
| `side_opacity` | `int` | `100` | How solid the pictures around the selected one are, from 20 to 100 percent. Lower values let your windows show through. |
| `card_size` | `int` | `100` | Size of the pictures, from 60 to 125 percent. |
| `card_gap` | `int` | `3` | Space between the pictures, from 0 to 40 pixels. |
| `corner_radius` | `int` | `12` | How round the corners of the pictures are, from 0 (square) to 40. |
| `slant` | `int` | `7` | How slanted the pictures of the Strip layout are, from 0 to 20. 0 also makes the buttons straight, in every layout. |

### Image Formats

PNG, JPEG, WebP, AVIF, JPEG XL, HEIC, GIF and BMP, like Noctalia itself. GIFs show their first frame. AVIF and HEIC need `libheif`.

## Notes

- Nothing is sent or downloaded.
- Thumbnails are kept in `~/.cache/noctalia/wallpaper-widget/thumbnails/` and made in the background at low priority. They are 960x540, or up to 1920x1080 on large screens.
- Colors and sizes of the wallpapers, the last used ones, the chosen layout and sort order, and which favorites the carousel added are kept in the plugin's data folder.
- Themes per wallpaper are saved to Noctalia's `wallpaper.favorite` setting. `h` and `?` change this plugin's own settings.
- Version 2.0.0 replaces the old panel. If you had moved that panel in the settings, the carousel resets its position the first time it closes.
- When `h` or `?` changed a setting, the **Undo** button of notifications shown before closing the carousel no longer works. `u` in the carousel still does.

## License

MIT
