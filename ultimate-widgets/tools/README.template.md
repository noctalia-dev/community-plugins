# Ultimate Widgets

{{count}} desktop widgets for Noctalia in one matching style. They use your palette, light or dark mode and corner
radius, so they change with your theme. A gallery panel lets you search them and add one with a click.

![A desktop with clock, weather, music, a calendar and more](screenshots/desktop.webp)

## Plugin

| Field | Value |
| --- | --- |
| ID | `jgarza/ultimate-widgets` |
| Entries | Bar widget: `gallery-button`; panels: `gallery`, `prompt`; desktop widgets: {{ids}} |

## Requirements

Nothing here is needed for the plugin as a whole. Each program is used only by the widgets next to it, and a widget says
so when its program is missing.

| Programs | Used by |
| --- | --- |
{{programs}}

## Usage

Enable the plugin and open the gallery:

```sh
noctalia msg plugins enable jgarza/ultimate-widgets
noctalia msg panel-toggle jgarza/ultimate-widgets:gallery
```

For a button in the bar, add the **Ultimate Widgets** widget (`jgarza/ultimate-widgets:gallery-button`) to a bar section
in Settings. Left-click opens the gallery and right-click arranges your widgets.

In the gallery, click a size (**S**, **M**, **L**, **XL** or **Free**) or **+** to put a widget on the focused screen.
Click **Arrange** to move, set up or delete widgets in Noctalia's own editor (`noctalia msg desktop-widgets-edit`),
which also sets each card's background, opacity and radius.

Desktop widgets cannot take keyboard input, so anything you type goes through a small prompt panel. Widgets open it by
themselves. This command only shows it empty:

```sh
noctalia msg panel-toggle jgarza/ultimate-widgets:prompt
```

### Screenshots

| Games | Light mode |
| :---: | :---: |
| ![Games](screenshots/fun.webp) | ![Light mode](screenshots/light.webp) |

## Sizes

{{sized}} have a few fixed sizes on one grid, with 16 px between cells, so they line up. Each size has its own layout: a
small widget shows the one thing that matters, a bigger one shows more. The other widgets follow their content.

| Size | Cells | Pixels |
| --- | --- | --- |
| Small | 1 × 1 | 160 × 160 |
| Medium | 2 × 1 | 336 × 160 |
| Large | 2 × 2 | 336 × 336 |
| Extra large | 4 × 2 | 688 × 336 |
| Free | 2 wide | 336 wide, grows with the list |

Change the size in the widget's settings. Dragging a corner in the editor only zooms it. Keep the card padding at 10 for
the exact pixels.

## Widgets

"Needs" lists the setup, program or online service a widget depends on.

{{widgets}}

## Settings

Every widget has `accent`, the color used for highlights (default `primary`). Widgets without fixed sizes also have
`show_title` (default `true`), which shows the icon and name at the top. The bar button has `glyph` (its icon) and
`label` (text next to it, hidden on vertical bars).

| Widget | Setting | Default | Description |
| --- | --- | --- | --- |
{{settings}}

## Notes

**Network.** Widgets go online only while they are on your desktop. There is no tracking and no shared server. These are
all the services they contact by themselves:

| Service | Widget | What is sent |
| --- | --- | --- |
| `air-quality-api.open-meteo.com` | Air Quality | Your location, from Noctalia's settings |
| `nominatim.openstreetmap.org`, `router.project-osrm.org`, `routing.openstreetmap.de` | Commute | Your location and the places you add |
| `api.transitous.org` | Departures | The stop you set |
| `query1.finance.yahoo.com` | Stocks | The symbols you set |
| `api.coingecko.com` | Crypto | The coins you set |
| `api.frankfurter.dev` | Currency | The currencies you set |
| `site.api.espn.com` | Scores | The league you set |
| `lrclib.net` | Lyrics | Artist, title, album and length of the current song |
| `api.mymemory.translated.net` | Translate | The text you translate |
| `api.dictionaryapi.dev` | Dictionary | The word you look up, and its recording if you play it |
| `zenquotes.io`, `uselessfacts.jsph.pl` | Quote, Random Fact | Nothing |
| `somafm.com` | Radio | Nothing; `mpv` then plays the station you choose |
| GitHub, through `gh` | GitHub widgets | Your `gh` login |
| Addresses you enter | News, Mail, Home Assistant, 3D Printer, Ping, Radio | The login or token you set for them |

Weather and Sunrise and Sunset read what Noctalia already downloaded. Now Playing downloads the cover when the player
gives a web address for it. Packages only opens the carrier's page in your browser.

**Files.** Notes, tasks, habits, scores and album covers are saved in
`~/.local/state/noctalia/plugins/data/jgarza/ultimate-widgets/`. QR Code writes a temporary image. Recorder writes
videos to the folder you set. AI Usage reads token counts from Claude Code's logs in your home folder, and SSH reads host
names from `~/.ssh/config`; neither sends them anywhere.

**Sensitive data.** Clipboard and Notifications are kept in memory only. Mail and Home Assistant logins are stored in
Noctalia's settings. The mail password is never part of a command line; it passes through a file only you can read, which
is deleted before connecting. Mail is opened read-only. Ask AI runs the command you set and gives it your question.

**Actions.** Processes can end a process after a second click. Services can restart a unit. Updates opens a terminal with
your package manager's update command, which asks for your password itself. Session can log out, restart or shut down.

**Compositors.** Workspaces and Windows support Umbriel, Niri and Hyprland, and were tested on Umbriel.

## Development

Widgets are listed in `tools/widgets.py`. Run `python3 tools/build.py` after changing it: it writes `plugin.toml`, the
translations, `lib/catalog.luau` and this README from `tools/README.template.md`. `lib/kit.luau` holds the shared look and
helpers. The code is formatted with StyLua at 120 columns.
