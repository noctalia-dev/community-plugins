# Omarchy Themes

Use [Omarchy](https://omarchy.org)'s themes in Noctalia: its 23 built-in themes
and the 400+ community themes on [themes.omarchy.org](https://themes.omarchy.org).
Applying a theme turns its colors into a Noctalia palette (so the shell and every
enabled template follow it), switches light/dark mode, sets one of its
wallpapers, and plays its intro and live loop the way Omarchy does.

> An unofficial plugin, not affiliated with or endorsed by Omarchy, Basecamp or
> 37signals. It downloads themes from Omarchy's public repos and
> themes.omarchy.org's public catalog.

![Theme browser](screenshots/themes.webp)

## Plugin

| Field | Value |
| --- | --- |
| ID | `iwasironman/omarchy-themes` |
| Entries | Panel: `browser`; bar widget: `button`; shortcut: `toggle`; launcher provider: `themes`; service: `video` |
| Launcher Prefix | `/omarchy` |

## Requirements

- `git`: downloads Omarchy's themes, their media, and community themes.
- `mpvpaper`: plays intros and loops. Stills work without it. Don't run
  Noctalia's Video Wallpaper plugin at the same time, since both drive mpvpaper.
- Optional, for card thumbnails: `vipsthumbnail`, `magick` or `ffmpeg`. Without
  one, cards show the full-size images, which is slower. `ffmpeg` also makes
  stills for video-only backgrounds and shows video wallpapers in the
  Community tab's previews.
- A compositor with `wlr-layer-shell` for intros and loops (every compositor
  Noctalia supports has it).

## Usage

Open the theme browser from the `button` bar widget (right-click it for the
active theme's wallpapers), the `toggle` control-center shortcut, or:

```sh
noctalia msg panel-toggle iwasironman/omarchy-themes:browser
```

The first time it opens it downloads Omarchy's themes (about 12 MB of colors and
previews). A theme's wallpapers, intros and loops are fetched the first time you
apply it or open its wallpapers.

- **Installed** tab: click a card to apply the theme. Its picture button opens
  the theme's wallpapers: click one to set it (and the theme, if it isn't
  active). Badges mark wallpapers with an intro or a live loop. The star button
  adds a theme to your starred themes (the filter menu has a **Starred**
  option). Community themes have a trash button to remove them. In the header,
  the shuffle button switches to another theme and the refresh button updates
  everything with git.
- **Community** tab: browse themes.omarchy.org. Search by name, author or tag,
  filter by dark/light, color, or **Animated** (themes with video wallpapers,
  intros or loops), sort by stars, date added, last update or name, and install
  with one click. A card's picture button previews the theme's wallpapers before
  you install it, with the same intro, loop and video badges. Installed themes
  show **Apply**. You can also paste a themes.omarchy.org link, a theme name or a
  GitHub URL.

### Rotating themes and wallpapers

The plugin can switch themes, wallpapers, or both on its own, as set in its
settings:

- **Rotate themes**: among your starred themes or all of them, every so many
  minutes. A new theme brings one of its wallpapers (per **Wallpaper**).
- **Rotate wallpapers**: among the active theme's wallpapers, on its own timer,
  which restarts whenever the theme changes.
- **Switch at login** and **Switch after waking from sleep**: switch the theme
  if theme rotation is on, otherwise the wallpaper. An interval of 0 switches
  only on these.
- Random or in order. A timer starts counting when you turn its rotation on.

To switch when you unlock, add a Noctalia hook (in any `*.toml` under
`~/.config/noctalia/`):

```toml
[hooks]
session_unlocked = "noctalia msg plugin iwasironman/omarchy-themes:video all rotate"
```

![Community themes](screenshots/community.webp)

![Wallpaper picker](screenshots/wallpapers.webp)

The panel takes an optional view, `themes`, `wallpapers` (the active theme's)
or `community`, so each can have its own keybind:

```sh
noctalia msg panel-toggle iwasironman/omarchy-themes:browser themes
noctalia msg panel-toggle iwasironman/omarchy-themes:browser wallpapers
noctalia msg panel-toggle iwasironman/omarchy-themes:browser community
```

To switch to another theme or wallpaper from a key (starred themes only when
theme rotation is set to starred), bind:

```sh
noctalia msg plugin iwasironman/omarchy-themes:video all rotate theme
noctalia msg plugin iwasironman/omarchy-themes:video all rotate wallpaper
```

Omarchy uses Super+Ctrl+T and Super+Ctrl+W for the pickers; Super+Ctrl+Shift+T
and Super+Ctrl+Shift+W suit the two above. With `T` standing for
`noctalia msg panel-toggle iwasironman/omarchy-themes:browser`:

| Compositor | Theme picker (the wallpapers bind is the same with `W` / `wallpapers`) |
| --- | --- |
| Umbriel (`config.toml`, `[keybinds]`) | `"Mod+Ctrl+T" = { action = "spawn T themes", repeat = false }` |
| niri (`config.kdl`, `binds`) | `Mod+Ctrl+T { spawn-sh "T themes"; }` |
| Hyprland 0.55+ (`hyprland.lua`) | `hl.bind("SUPER + CTRL + T", hl.dsp.exec_cmd("T themes"))` |
| Hyprland before 0.55 (`hyprland.conf`) | `bind = SUPER CTRL, T, exec, T themes` |
| Sway / Scroll (`config`) | `bindsym $mod+Ctrl+t exec T themes` |
| Mango (`config.conf`) | `bind=SUPER+CTRL,t,spawn,T themes` |
| labwc (`rc.xml`, `<keyboard>`) | `<keybind key="W-C-t"><action name="Execute" command="T themes"/></keybind>` |

In the launcher, type `/omarchy` followed by part of a theme's name, for example
`/omarchy tokyo`, and activate a result to apply that theme.

## Settings

| Setting | Type | Default | Description |
| --- | --- | --- | --- |
| `wallpaper_mode` | `select` | `remember` | Which background to show when a theme is applied: the one you last used with it, its first, a random one, or keep your current wallpaper. |
| `animations` | `select` | `all` | Intros and loops, intros only, or off (stills only). Needs `mpvpaper`. |
| `loops_on_battery` | `bool` | `false` | Keep playing loops on battery. Off by default, as on Omarchy, because decoding video costs several watts. Intros still play. |
| `follow_mode` | `bool` | `true` | Switch Noctalia's light/dark mode to the theme's, so GTK and Qt apps follow. |
| `auto_download` | `bool` | `true` | Download Omarchy's built-in themes the first time the browser opens. |
| `theme_rotation` | `select` | `off` | Rotate themes: off, among starred themes, or among all. |
| `theme_interval` | `int` | `120` | Minutes between theme switches; 0 switches only at login or on waking. |
| `wallpaper_rotation` | `bool` | `false` | Rotate the active theme's wallpapers. |
| `wallpaper_interval` | `int` | `30` | Minutes between wallpaper switches; 0 switches only at login or on waking. |
| `rotation_order` | `select` | `random` | Pick the next theme or wallpaper at random, or in order. |
| `rotate_on_login` | `bool` | `false` | Switch when Noctalia starts. |
| `rotate_on_wake` | `bool` | `false` | Switch after the computer wakes from sleep. |
| `extra_theme_dirs` | `string_list` | `["~/.config/omarchy/themes"]` | Folders of Omarchy themes (one per subfolder) listed as local themes. |

## IPC

The `video` service takes theme actions, for keybinds and scripts:

```sh
noctalia msg plugin iwasironman/omarchy-themes:video all apply tokyo-night
noctalia msg plugin iwasironman/omarchy-themes:video all next             # or previous, random
noctalia msg plugin iwasironman/omarchy-themes:video all wallpaper-next   # or wallpaper-previous
noctalia msg plugin iwasironman/omarchy-themes:video all install aetheria # name, themes.omarchy.org link or git URL
noctalia msg plugin iwasironman/omarchy-themes:video all remove aetheria  # a community theme
noctalia msg plugin iwasironman/omarchy-themes:video all update           # git-update everything
noctalia msg plugin iwasironman/omarchy-themes:video all stop-video
noctalia msg plugin iwasironman/omarchy-themes:video all rotate           # what the rotation settings say
noctalia msg plugin iwasironman/omarchy-themes:video all rotate theme     # or wallpaper
noctalia msg plugin iwasironman/omarchy-themes:video all star tokyo-night # or unstar, toggle-star
```

`apply`, `install`, `remove`, `star`, `unstar` and `toggle-star` take a theme's
name or slug; the star commands default to the active theme.

## Notes

### How themes map to Noctalia

Colors go through a Luau port of Omarchy's own resolver (`omarchy-theme-color`),
so legacy `color0`..`color15` themes, short names and derived shades come out as
they do on Omarchy. Themes older than `colors.toml` are read from their
`alacritty.toml`. Palettes are written to
`~/.config/noctalia/palettes/Omarchy <Name>.json` and grouped under "Omarchy" in
the palette picker. The plugin only replaces or deletes palettes it wrote
itself: if you already have a palette by that name, the theme's palette is
saved as `Omarchy <Name> (2)` instead.

| Noctalia | Omarchy |
| --- | --- |
| `primary` | `accent` |
| `secondary`, `tertiary`, `hover` | the theme's own ANSI colors, picked to differ in hue from the accent |
| `surface` / `on_surface` | `background` / `foreground` |
| `surface_container` | `lighter_background` |
| `outline_variant` | `muted` |
| `error` | `red` |
| terminal colors | exactly as Omarchy's alacritty template |

Fills are nudged where needed so text on them stays readable (contrast of at
least 3:1).

### Network, files and processes

- **Network**: GitHub, through `git`, for Omarchy's
  [themes](https://github.com/omacom/omarchy) and media repos
  ([backgrounds](https://github.com/omacom/omarchy-themes-backgrounds),
  [intros](https://github.com/omacom/omarchy-themes-intros),
  [loops](https://github.com/omacom/omarchy-themes-loops)) and for community
  theme repos you install. `cdn.themes.omarchy.org` for the community catalog
  (cached for 6 hours) and its preview images. `raw.githubusercontent.com` for
  wallpaper previews in the Community tab: a theme's stills, and the first frame
  of its video wallpapers (read by `ffmpeg`), at the catalog's commit. Nothing
  else, and nothing at all in Noctalia's offline mode.
- **Files**: everything downloaded lives in
  `~/.local/state/noctalia/plugins/data/iwasironman/omarchy-themes/`. Palettes
  go to `~/.config/noctalia/palettes/`. Omarchy's theme repos are small, but each
  theme's media is fetched on first use, and community themes ship their
  wallpapers in their repos (50 to several hundred MB with video). Remove
  community themes you don't use with their trash button. Wallpaper previews
  are shrunk to card size, and only the last theme previewed is kept.
- **Processes**: `git`, `find` (removes links from downloads, only inside the
  plugin's data folder), `mpvpaper` (one per output while a video plays), the
  thumbnail tool, `ffmpeg` for preview frames, `rm` (only inside the plugin's
  data folder), `pkill` (on start, only players running this plugin's own mpv
  script), `xdg-open` for the website, and `noctalia msg` to set the color
  scheme and mode and to pass the panel's shuffle button to the service.
- **Theme code is never run.** Only colors, images and videos are read from a
  theme. The Lua, terminal, VS Code and script files some themes ship are
  ignored.
- **No links in downloads.** `git` checks symlinks out as plain text files
  (`core.symlinks=false`), and every download is swept for anything that isn't
  a regular file or folder before it is used, so a theme can't point the
  plugin at files outside its own folder. Downloads made by versions before
  0.2.1 are checked once on start, and until that check has passed, the
  plugin lists, shows and plays nothing from them.
- **Uninstalling** the plugin deletes its data folder and the palettes it
  wrote, and switches Noctalia back to its default scheme if an Omarchy palette
  was active. Pick another wallpaper afterwards if yours was a theme background.

### Compositors

Theming works wherever Noctalia runs. Intros and loops play on the layer-shell
`bottom` layer, above Noctalia's wallpaper, so hand-overs never show a gap. If
Noctalia's desktop widgets are on, loops go on the `background` layer and
Noctalia's wallpaper is switched off under them. On KDE Plasma, where Noctalia's
own wallpaper is on the `bottom` layer, it is switched off while a video plays,
so expect a brief blink when an intro ends.

A see-through bar can show the still instead of the moving video: compositors
often blur bars against a cached copy of the wallpaper layer, which holds the
still. To blur the live video instead, set `blur_optimized = false` for the
`noctalia-bar-*` layers on Umbriel, or `xray false` on niri (some GPU cost while
a video plays).

Developed and tested on Umbriel; reports from other compositors are welcome.

### Limits

Noctalia limits how many processes a plugin entry can wait on at once: eight
`runAsync` calls with a callback in flight per entry (32 across all plugins),
and four `runStream` streams per entry. A call over a limit is refused and
never reports back. The plugin is built around these limits:

- **Displays.** Video players run detached and don't count toward either
  limit, so any number of displays can play. Each intro uses one short timer
  per display, and each switch uses one per player it retires, so the
  eight-timer limit is reached with about six displays switching mid-intro.
  Past that, hand-overs get less smooth but never break: a refused timer
  retires its old player at once instead of letting the new one cover it
  first (a brief blink), and the intro's still is placed when the intro starts
  instead of after the fallback delay. Tested on up to four displays.
- **Other plugins.** The 32-call limit is shared by every plugin. If other
  plugins keep many processes in flight, theme switches can be refused; the
  plugin then reports "Noctalia is busy; try again in a moment" instead of
  hanging.
- **Downloads and previews.** `git` and the link sweep run one at a time.
  The Community tab reads at most two video frames with `ffmpeg` at a time,
  leaving stream slots for downloads. A refused download reports an error
  rather than stalling.

### Credits

Themes, backgrounds, intros and loops are Omarchy's and their authors'
(MIT, © David Heinemeier Hansson and contributors). Community themes belong to
their authors under their own licenses. The color resolver is a port of
Omarchy's `bin/omarchy-theme-color`.
