# Ultimate Widgets

106 desktop widgets for Noctalia in one matching style. They use your palette, light or dark mode and corner
radius, so they change with your theme. A gallery panel lets you search them and add one with a click.

![A desktop with clock, weather, music, a calendar and more](screenshots/desktop.webp)

## Plugin

| Field | Value |
| --- | --- |
| ID | `jgarza/ultimate-widgets` |
| Entries | Bar widget: `gallery-button`; panels: `gallery`, `prompt`; desktop widgets: `clock`, `analog-clock`, `world-clock`, `calendar`, `agenda`, `countdown`, `timer`, `stopwatch`, `alarm`, `pomodoro`, `progress`, `weather`, `sun`, `moon`, `air-quality`, `news`, `stocks`, `crypto`, `sports`, `packages`, `transit`, `commute`, `system`, `cpu`, `memory`, `gpu`, `temperatures`, `fans`, `disk`, `network-speed`, `battery`, `uptime`, `processes`, `updates`, `quick-settings`, `volume`, `audio-devices`, `privacy`, `brightness`, `night-light`, `wifi`, `bluetooth`, `vpn`, `power-profile`, `do-not-disturb`, `keep-awake`, `keyboard-layout`, `session`, `launcher`, `workspaces`, `windows`, `active-window`, `tray`, `notifications`, `wallpaper`, `theme`, `now-playing`, `visualizer`, `lyrics`, `photo-frame`, `radio`, `calculator`, `converter`, `currency`, `notes`, `todo`, `habits`, `clipboard`, `dictionary`, `translator`, `mail`, `bookmarks`, `screenshot`, `recorder`, `color-picker`, `qr-code`, `emoji`, `password`, `file-search`, `keybinds`, `github`, `pull-requests`, `contributions`, `ci`, `containers`, `services`, `ssh`, `ping`, `ai-chat`, `ai-usage`, `home-assistant`, `phone`, `device-batteries`, `printer`, `printer-3d`, `pet`, `quote`, `fact`, `dice`, `coin`, `magic-ball`, `game-2048`, `minesweeper`, `tic-tac-toe`, `memory-game`, `lights-out` |

## Requirements

Nothing here is needed for the plugin as a whole. Each program is used only by the widgets next to it, and a widget says
so when its program is missing.

| Programs | Used by |
| --- | --- |
| `xdg-open` | Links, files and folders you click |
| `sh`, `awk`, `cat`, `chmod`, `cut`, `grep`, `head`, `nproc`, `od`, `ps`, `rm`, `sed`, `sort`, `tr` | Small shell steps in several widgets |
| `python3` | AI Usage, Mail, Radio volume, Visualizer |
| `busctl` | Notifications, Now Playing (seeking), Power Profile, Tray |
| `pactl`, `parec`, `wpctl` | Audio Devices, Privacy, Quick Settings, Visualizer, Volume |
| `nmcli`, `tailscale` | Wi-Fi, VPN |
| `bluetoothctl` | Bluetooth |
| `ping` | Ping |
| `upower` | Device Batteries |
| `top`, `kill` | Processes |
| `lspci` | GPU (its name) |
| `systemctl`, `journalctl` | Services |
| `checkupdates`, `paru`, `yay`, `dnf`, `apt`, `zypper`, `flatpak`, `sudo` | Updates, whichever you have |
| `umbriel`, `niri`, `hyprctl` | Workspaces, Windows, Active Window, Keybinds, for the compositor you run |
| `mpv`, `pkill` | Radio, Dictionary (recordings) |
| `gpu-screen-recorder`, `wf-recorder`, `wl-screenrec` | Recorder, whichever you have |
| `fd`, `fdfind`, `find` | File Search, whichever you have |
| `gtk-launch` | Apps |
| `gh` | GitHub widgets |
| `docker`, `podman` | Containers |
| `ssh` | SSH |
| `kdeconnect-cli` | Phone |
| `lpstat`, `cancel` | Printers |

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

Clock, Calendar, Weather, System Overview, Now Playing, Photo Frame, Calculator and To-do have a few fixed sizes on one grid, with 16 px between cells, so they line up. Each size has its own layout: a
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

### Time and Planning

| Widget | ID | What it does | Sizes | Needs |
| --- | --- | --- | --- | --- |
| Clock | `clock` | Big digital clock in three styles. | S M L |  |
| Analog Clock | `analog-clock` | Clock face with hands. |  |  |
| World Clock | `world-clock` | The time in other cities, with day or night. |  |  |
| Calendar | `calendar` | Month view with your events. | S M L XL |  |
| Agenda | `agenda` | Upcoming events from Noctalia's calendar, with join buttons. |  | A calendar connected in Noctalia |
| Countdown | `countdown` | Days until the dates you care about. |  |  |
| Timer | `timer` | Countdown timer with presets. |  |  |
| Stopwatch | `stopwatch` | Stopwatch with laps; marks the fastest and slowest. |  |  |
| Alarms | `alarm` | Alarms for every day, weekdays, weekends or once. |  |  |
| Pomodoro | `pomodoro` | Focus sessions and breaks. |  |  |
| Time Progress | `progress` | How much of the day, week, month and year has passed. |  |  |

### Info and Feeds

| Widget | ID | What it does | Sizes | Needs |
| --- | --- | --- | --- | --- |
| Weather | `weather` | Now, the next hours and the coming days. | S M L XL | Weather turned on in Noctalia |
| Sunrise and Sunset | `sun` | Where the sun is on its arc today. |  | Weather turned on in Noctalia |
| Moon Phase | `moon` | Tonight's moon and the next full moon. |  |  |
| Air Quality | `air-quality` | Air quality index and pollutants where you are. |  | Open-Meteo |
| News | `news` | Headlines from any RSS or Atom feed. |  | The feeds you add |
| Stocks | `stocks` | Prices with today's chart. |  | Yahoo Finance |
| Crypto | `crypto` | Coin prices with a 7-day chart. |  | CoinGecko |
| Scores | `sports` | Live scores and upcoming games. |  | ESPN |
| Packages | `packages` | Your tracking numbers, one click from the carrier's page. |  |  |
| Departures | `transit` | Next buses and trains at a stop. |  | Transitous |
| Commute | `commute` | Travel time from your location to places you add. |  | OpenStreetMap |

### System

| Widget | ID | What it does | Sizes | Needs |
| --- | --- | --- | --- | --- |
| System Overview | `system` | CPU, memory, temperature and disk in four rings. | S M L XL |  |
| CPU | `cpu` | Usage, temperature, speed and every core. |  |  |
| Memory | `memory` | RAM and swap. |  |  |
| GPU | `gpu` | Usage, temperature and VRAM, if the driver reports them. |  |  |
| Temperatures | `temperatures` | Every temperature sensor, hottest first. |  |  |
| Fans | `fans` | Fan speeds that spin. |  |  |
| Storage | `disk` | Free space on each disk. |  |  |
| Network Speed | `network-speed` | Live download and upload. |  |  |
| Battery | `battery` | Charge, power draw, time left and health. |  |  |
| Uptime | `uptime` | How long the computer has been on, and what it runs. |  |  |
| Processes | `processes` | What uses the most CPU or memory; click twice to end one. |  |  |
| Updates | `updates` | Waiting updates from your package manager and Flatpak. |  |  |

### Controls

| Widget | ID | What it does | Sizes | Needs |
| --- | --- | --- | --- | --- |
| Quick Settings | `quick-settings` | Eight switches: Wi-Fi, Bluetooth, sound, dark mode and more. |  |  |
| Volume | `volume` | Speaker and microphone sliders. |  | wpctl |
| Audio Devices | `audio-devices` | Switch speakers, headphones and microphones. |  | pactl |
| Privacy | `privacy` | Which apps use the microphone or camera right now. |  | pactl |
| Brightness | `brightness` | Screen brightness slider and presets. |  |  |
| Night Light | `night-light` | Warm colors in the evening, always or never. |  |  |
| Wi-Fi | `wifi` | Networks nearby; click to connect. |  | NetworkManager |
| Bluetooth | `bluetooth` | Paired devices; click to connect. |  | bluetoothctl |
| VPN | `vpn` | Switches for VPN, WireGuard and Tailscale. |  | NetworkManager or Tailscale |
| Power Profile | `power-profile` | Saver, balanced or performance. |  |  |
| Do Not Disturb | `do-not-disturb` | Silence notifications, for a while or until you turn it off. |  |  |
| Keep Awake | `keep-awake` | Stop the screen from locking or turning off. |  |  |
| Keyboard Layout | `keyboard-layout` | Current layout, and switch to the next. |  |  |
| Session | `session` | Lock, sleep, log out, restart or shut down, with a second click to confirm. |  |  |

### Desktop

| Widget | ID | What it does | Sizes | Needs |
| --- | --- | --- | --- | --- |
| Apps | `launcher` | Icons for your favorite apps. |  |  |
| Workspaces | `workspaces` | Workspaces with the apps on them; click to switch. |  | Umbriel, niri or Hyprland |
| Windows | `windows` | Open windows; click to focus. |  | Umbriel, niri or Hyprland |
| Active Window | `active-window` | The window you are working in. |  | Umbriel, niri or Hyprland |
| Tray | `tray` | Apps running in the background. |  |  |
| Notifications | `notifications` | Recent notifications. Kept in memory only. |  |  |
| Wallpaper | `wallpaper` | Preview, shuffle and step through wallpapers. |  |  |
| Theme | `theme` | Dark mode, palettes and color swatches to copy. |  |  |

### Media

| Widget | ID | What it does | Sizes | Needs |
| --- | --- | --- | --- | --- |
| Now Playing | `now-playing` | Album art, controls and a seek bar. | S M L |  |
| Visualizer | `visualizer` | Bars that move with the sound. |  | parec, python3 |
| Lyrics | `lyrics` | Lyrics that follow the song. |  | LRCLIB |
| Photo Frame | `photo-frame` | Slideshow of a folder. | S M L XL |  |
| Radio | `radio` | SomaFM stations and your own streams. |  | mpv, SomaFM |

### Productivity

| Widget | ID | What it does | Sizes | Needs |
| --- | --- | --- | --- | --- |
| Calculator | `calculator` | Keypad and typed formulas, with history. | L XL |  |
| Converter | `converter` | Length, weight, temperature, volume, speed and data. |  |  |
| Currency | `currency` | Convert money with daily rates. |  | Frankfurter |
| Notes | `notes` | Colored sticky notes with Markdown. |  |  |
| To-do | `todo` | Task list. | S M L XL Free |  |
| Habits | `habits` | Daily habits and streaks. |  |  |
| Clipboard | `clipboard` | Recent copied text. Kept in memory only. |  |  |
| Dictionary | `dictionary` | Definitions, and a word of the day. |  | Free Dictionary API |
| Translate | `translator` | Translate text between 17 languages. |  | MyMemory |
| Mail | `mail` | Unread mail from an IMAP account. |  | python3, an IMAP account |
| Bookmarks | `bookmarks` | Sites one click away. |  |  |

### Utilities

| Widget | ID | What it does | Sizes | Needs |
| --- | --- | --- | --- | --- |
| Screenshot | `screenshot` | Region, window, screen or annotate. |  |  |
| Recorder | `recorder` | Record the screen. |  | gpu-screen-recorder, wf-recorder or wl-screenrec |
| Color Picker | `color-picker` | Pick a color from the screen; shades and history. |  |  |
| QR Code | `qr-code` | Codes for text, links and Wi-Fi, made on this computer. |  |  |
| Emoji | `emoji` | Search, click and paste. |  |  |
| Password | `password` | Strong random passwords. |  |  |
| File Search | `file-search` | Find files by name. |  |  |
| Keybinds | `keybinds` | Cheat sheet made from your compositor's config. |  | Umbriel, niri or Hyprland |

### Developer

| Widget | ID | What it does | Sizes | Needs |
| --- | --- | --- | --- | --- |
| GitHub | `github` | Unread notifications. |  | gh |
| Pull Requests | `pull-requests` | Your open pull requests, and those waiting for you. |  | gh |
| Contributions | `contributions` | GitHub activity heatmap. |  | gh |
| CI Status | `ci` | Latest workflow run of each repository. |  | gh |
| Containers | `containers` | Start, stop and restart containers. |  | Docker or Podman |
| Services | `services` | Failed systemd units, and the ones you watch. |  |  |
| SSH | `ssh` | Connect to hosts from ~/.ssh/config. |  |  |
| Ping | `ping` | Is it up, and how fast? |  |  |
| Ask AI | `ai-chat` | Ask a command-line AI and read the answer here. |  | claude, ollama or similar |
| AI Usage | `ai-usage` | Claude Code tokens per day, from local logs. |  | python3 |

### Home and Devices

| Widget | ID | What it does | Sizes | Needs |
| --- | --- | --- | --- | --- |
| Home Assistant | `home-assistant` | Switches and sensors from your smart home. |  | Home Assistant |
| Phone | `phone` | Battery, ring, ping and send the clipboard. |  | KDE Connect |
| Device Batteries | `device-batteries` | Mouse, keyboard, headset and controller. |  | upower |
| Printers | `printer` | Printer status and jobs. |  | CUPS |
| 3D Printer | `printer-3d` | Progress and temperatures. |  | Moonraker or OctoPrint |

### Fun

| Widget | ID | What it does | Sizes | Needs |
| --- | --- | --- | --- | --- |
| Pet | `pet` | A small friend that wants food, play and sleep. |  |  |
| Quote | `quote` | A quote every day. |  | ZenQuotes |
| Random Fact | `fact` | Useless knowledge. |  | Useless Facts |
| Dice | `dice` | Up to six dice, d4 to d20. |  |  |
| Coin Flip | `coin` | Heads or tails. |  |  |
| Magic 8 Ball | `magic-ball` | Ask it anything. |  |  |
| 2048 | `game-2048` | Slide and merge tiles. |  |  |
| Minesweeper | `minesweeper` | The first click is always safe. |  |  |
| Tic-Tac-Toe | `tic-tac-toe` | Play against the computer. |  |  |
| Memory | `memory-game` | Find the pairs. |  |  |
| Lights Out | `lights-out` | Turn off every light. |  |  |

## Settings

Every widget has `accent`, the color used for highlights (default `primary`). Widgets without fixed sizes also have
`show_title` (default `true`), which shows the icon and name at the top. The bar button has `glyph` (its icon) and
`label` (text next to it, hidden on vertical bars).

| Widget | Setting | Default | Description |
| --- | --- | --- | --- |
| Clock | `size` | `medium` | Small, Medium, Large |
| Clock | `style` | `stacked` | Style: Stacked, One line, Tiles |
| Clock | `show_seconds` | `false` | Show seconds. Not in the small size. |
| Clock | `show_date` | `true` | Show date |
| Analog Clock | `marks` | `bars` | Hour marks: Bars, Dots, Numbers, None |
| Analog Clock | `size` | `220` | Size. Diameter in pixels. |
| Analog Clock | `show_seconds` | `true` | Show second hand |
| Analog Clock | `show_date` | `true` | Show date |
| World Clock | `zones` | `America/Los_Angeles`, `Europe/London`, `Asia/Tokyo` | Timezones. Names such as Europe/Paris. Add =Label to rename one: Asia/Tokyo=Office. |
| Calendar | `size` | `large` | Small, Medium, Large, Extra large |
| Calendar | `week_start` | `sunday` | Week starts on: Sunday, Monday |
| Agenda | `count` | `6` | Events to show |
| Timer | `sound` | `true` | Play a sound |
| Alarms | `sound` | `true` | Play a sound |
| Pomodoro | `work` | `25` | Focus minutes |
| Pomodoro | `short_break` | `5` | Short break minutes |
| Pomodoro | `long_break` | `15` | Long break minutes |
| Pomodoro | `rounds` | `4` | Sessions before a long break |
| Pomodoro | `auto_start` | `true` | Start the next one automatically |
| Pomodoro | `sound` | `true` | Play a sound |
| Weather | `size` | `large` | Small, Medium, Large, Extra large |
| Weather | `show_place` | `true` | Show the place name |
| Weather | `units` | `auto` | Units: Same as Noctalia, Celsius, Fahrenheit |
| Moon Phase | `hemisphere` | `north` | Hemisphere: Northern, Southern |
| News | `feeds` | `https://feeds.bbci.co.uk/news/world/rss.xml`, `https://news.ycombinator.com/rss` | Feeds. Addresses of RSS or Atom feeds. |
| News | `count` | `5` | Headlines per page |
| Stocks | `symbols` | `^GSPC`, `AAPL`, `MSFT`, `NVDA` | Symbols. Yahoo Finance symbols. |
| Crypto | `coins` | `bitcoin`, `ethereum`, `solana` | Coins. CoinGecko ids, which are the last part of a coin's page address. |
| Crypto | `currency` | `usd` | Currency: USD, EUR, GBP, JPY, CAD, AUD, CHF, INR, MXN, BRL |
| Scores | `league` | `basketball/nba` | League: NBA, NFL, MLB, NHL, Premier League, La Liga, Bundesliga, Serie A, MLS, Champions League, College football, College basketball, WNBA |
| Scores | `team` | empty | Only this team. Part of a team's name. Empty shows every game. |
| Scores | `count` | `5` | Games to show |
| Departures | `stop` | empty | Stop. Stop name with its city. |
| Departures | `count` | `6` | Departures to show |
| Commute | `places` | none | Places. An address, or Label=address. |
| Commute | `mode` | `driving` | Travel by: Car, Bike, Foot |
| Commute | `units` | `metric` | Distance: Kilometers, Miles |
| System Overview | `size` | `medium` | Small, Medium, Large, Extra large |
| CPU | `show_cores` | `true` | Show cores |
| Temperatures | `unit` | `c` | Unit: Celsius, Fahrenheit |
| Temperatures | `count` | `8` | Sensors to show |
| Storage | `paths` | none | Only these folders. Mount points to show. Empty shows every disk. |
| Network Speed | `unit` | `bytes` | Unit: Bytes (MB/s), Bits (Mb/s) |
| Processes | `sort` | `cpu` | Sort by: CPU, Memory |
| Processes | `count` | `8` | Processes to show |
| Updates | `hours` | `3` | Check every (hours) |
| Apps | `apps` | none | Apps. Desktop entry names, such as firefox. Empty uses the apps pinned to the dock. |
| Apps | `columns` | `4` | Columns |
| Windows | `count` | `10` | Windows to show |
| Notifications | `count` | `5` | Notifications to show |
| Wallpaper | `output` | empty | Screen. Connector such as DP-1. Empty follows the focused screen. |
| Now Playing | `size` | `medium` | Small, Medium, Large |
| Now Playing | `only_playing` | `false` | Only while playing. Hide the widget 10 seconds after the music stops or is paused. |
| Visualizer | `style` | `bars` | Style: Bars, Mirrored, Blocks |
| Visualizer | `bands` | `24` | Bars |
| Photo Frame | `size` | `large` | Small, Medium, Large, Extra large |
| Photo Frame | `folder` | `~/Pictures` | Folder |
| Photo Frame | `seconds` | `30` | Seconds per picture |
| Photo Frame | `shuffle` | `true` | Shuffle |
| Radio | `stations` | none | Your stations. Name=https://address-of-the-stream |
| Calculator | `size` | `large` | Large, Extra large |
| Currency | `base` | `USD` | Your currency |
| Currency | `currencies` | `EUR`, `GBP`, `JPY`, `CAD`, `MXN` | Convert to |
| Notes | `notebook` | `main` | Notebook. Widgets with the same name show the same notes. |
| To-do | `size` | `large` | Small, Medium, Large, Extra large, Free |
| To-do | `list` | `main` | List. Widgets with the same name show the same tasks. |
| Clipboard | `count` | `6` | Entries to show |
| Clipboard | `hide` | `false` | Hide text at first |
| Mail | `host` | empty | IMAP server. Such as imap.gmail.com. |
| Mail | `port` | `993` | Port |
| Mail | `user` | empty | User name |
| Mail | `password` | empty | App password. Use an app password, not your main one. Noctalia stores it in its settings file. |
| Mail | `minutes` | `5` | Check every (minutes) |
| Mail | `notify` | `true` | Notify about new mail |
| Mail | `webmail` | empty | Webmail address. Opened by the link button. |
| Recorder | `folder` | `~/Videos` | Save to |
| Recorder | `audio` | `true` | Record sound |
| QR Code | `text` | empty | Text. Shown when the widget loads. |
| File Search | `folder` | `~` | Search in |
| Keybinds | `count` | `12` | Rows |
| GitHub | `count` | `6` | Notifications to show |
| Contributions | `weeks` | `26` | Weeks |
| Contributions | `user` | empty | User. Empty shows your own. |
| CI Status | `repos` | none | Repositories. owner/name. Empty uses the ones you pushed to last. |
| CI Status | `notify` | `true` | Notify when a run fails |
| Services | `units` | none | Always show. Unit names, such as sshd. Write user:name for your own services. |
| Ping | `hosts` | `1.1.1.1`, `github.com` | Hosts |
| Ping | `seconds` | `10` | Check every (seconds) |
| Ping | `notify` | `false` | Notify when one goes down |
| Ask AI | `command` | `claude`, `-p` | Command. Your question is added at the end. For Ollama: ollama, run, llama3. |
| Home Assistant | `url` | empty | Server address. Such as http://homeassistant.local:8123. |
| Home Assistant | `token` | empty | Access token. A long-lived access token from your Home Assistant profile. |
| Home Assistant | `entities` | none | Entities. Such as light.kitchen. |
| 3D Printer | `kind` | `moonraker` | Software: Klipper (Moonraker), OctoPrint |
| 3D Printer | `url` | empty | Address |
| 3D Printer | `key` | empty | API key. Needed for OctoPrint. |
| Minesweeper | `level` | `easy` | Size: Small, Medium, Large |
| Tic-Tac-Toe | `level` | `normal` | Opponent: Makes mistakes, Perfect |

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
