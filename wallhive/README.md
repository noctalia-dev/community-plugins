# Wallhive

A lively, full-screen wallpaper picker. Your wallpapers fill the screen as a honeycomb, and the selected one swells up
and pushes its neighbours aside. Filter by colour, shuffle like a slot machine, or switch to one of four other views.

![The honeycomb, sorted by colour](screenshots/honeycomb.webp)

## Plugin

| Field | Value |
| --- | --- |
| ID | `jgarza/wallhive` |
| Entries | Bar widget: `widget`; panel: `picker`; layer: `stage`; service: `service` |

The panel is the control bar at the bottom. It opens and closes the `stage` layer, which draws the wallpapers.

## Requirements

- `magick` (ImageMagick 7 with WebP support) makes the thumbnails.
- `find` (GNU findutils) lists the wallpaper folders.

## Usage

Add the **Wallhive** widget (`jgarza/wallhive:widget`) to a bar section in Settings. Click it to open the picker, or
right-click it for a random wallpaper.

To open it from a terminal or a keybind, run this. You can add the name of a view: `honeycomb`, `slices`, `fan`, `grid`
or `bubbles`.

```sh
noctalia msg panel-toggle jgarza/wallhive:picker
noctalia msg panel-toggle jgarza/wallhive:picker slices
```

Move to a wallpaper and press `Enter`, or click it. It is set through Noctalia, so your own transition, theming and
hooks run as usual.

### Views

Switch with the buttons in the control bar or the number keys, and the cards fly to their new places.

| Bubbles | Slices |
| :---: | :---: |
| ![Bubbles](screenshots/bubbles.webp) | ![Slices](screenshots/slices.webp) |

| Card fan | Grid |
| :---: | :---: |
| ![Card fan](screenshots/fan.webp) | ![Grid](screenshots/grid.webp) |

### Keys

| Key | Action |
| --- | --- |
| Arrows or `h` `j` `k` `l` | Move. Hold to glide. |
| `Enter` | Set the wallpaper and close. |
| `Space` | Peek: hide the cards and show the wallpaper in full. |
| `r` | Shuffle: spin, slow down and land on a random wallpaper. |
| `/` | Search by name. `Enter` goes back to the cards. |
| `s` | Sort by name, colour or newest. |
| `f` | Add the wallpaper to your favourites, or remove it. |
| `Tab` | Show only favourites. |
| `1` to `5` | Honeycomb, slices, card fan, grid, bubbles. |
| `Esc` | Close. |

### Mouse

- In the honeycomb, bubbles and grid, point at a card to select it and click to set it. In the slices and the fan, click
  once to select and again to set.
- Turn the wheel over a card to move.
- Click a colour dot in the control bar to show only wallpapers of that colour.
- Click next to the cards to close.

### Manual install

To install it from GitHub instead of the plugin store, clone it into a folder for local plugins, add that folder as a
source, and enable the plugin:

```sh
git clone https://github.com/jgarza9788/wallhive ~/.local/share/noctalia-plugins/wallhive
noctalia msg plugins source add local path ~/.local/share/noctalia-plugins
noctalia msg plugins enable jgarza/wallhive
```

## Settings

| Setting | Type | Default | Description |
| --- | --- | --- | --- |
| `default_view` | `select` | `honeycomb` | The view the picker opens in: `honeycomb`, `slices`, `fan`, `grid` or `bubbles`. |
| `wallpaper_dir` | `folder` | empty | The folder to show. Empty uses the wallpaper folder set in Noctalia. |
| `extra_dirs` | `string_list` | empty | More folders to show. |
| `subfolders` | `bool` | `true` | Also look inside subfolders. |
| `speed` | `select` | `snappy` | `relaxed`, `snappy`, or `instant` for no motion. |
| `backdrop` | `bool` | `true` | Show the selected wallpaper, dark and blurred, behind the cards. |
| `pause_blur` | `bool` | `false` | Umbriel only: turn the compositor's blur off while the picker is open. See Performance. |

The bar widget has one setting of its own:

| Setting | Type | Default | Description |
| --- | --- | --- | --- |
| `view` | `select` | `default` | The view this button opens. `default` uses the plugin's `default_view`. |

## IPC

While the picker is open, the `stage` entry accepts the name of a key from the table above, such as `r`, `space` or `2`:

```sh
noctalia msg plugin jgarza/wallhive:stage all r
```

The event `stats` writes the frame times since the last `stats` to Noctalia's log.

## Performance

While you move, only positions, scales and opacities change, and drawing stops once everything rests. The compositor
still has to redraw every window behind the picker on each frame. With translucent, blurred windows on a 4K screen and
integrated graphics, that can cost more than the picker itself and make it stutter.

If that happens on Umbriel, turn on `pause_blur`. In a test with four translucent windows on an Intel UHD 630, the
compositor's time per frame fell from 26 to 8 ms.

## Notes

- **Files:** thumbnails, the index and your favourites are stored in the plugin's data folder. Your wallpapers are only
  read. 128 wallpapers took about 45 seconds and 27 MB the first time, and you can use the picker meanwhile. After that,
  only new or changed files are processed.
- **Commands:** `find` and `magick` as described above, `true` to let the service take a short break during long work, and
  `noctalia msg wallpaper-random` for a right-click on the bar widget. With `pause_blur` on, it also checks
  `appearance.blur.enabled` with `umbriel config get`, turns it off with `umbriel config set` when the picker opens, and
  restores it with `umbriel config unset` when it closes. This does not change your config file.
- **Network:** none.
- Files that ImageMagick can't read are skipped and named in the log. HEIC needs an ImageMagick built with HEIC support.
- Video wallpapers are not supported.
- If wallpaper rotation is on in Noctalia, it replaces your pick at its next turn.
- Made for and tested on Umbriel. Nothing except `pause_blur` depends on it.

## Credits

Inspired by [Wallpaper Deck](https://github.com/ishan0121/wallpaper-deck) and [skwd](https://github.com/liixini/skwd).
No code was copied from either. The wallpapers in the screenshots were generated for this page.
