"""The list of widgets and their settings. tools/build.py turns this into the manifest."""
META = {
    "id": "jgarza/ultimate-widgets", "name": "Ultimate Widgets", "version": "1.2.1", "plugin_api": 55,
    "author": "jgarza", "license": "MIT", "icon": "layout-dashboard",
    "description": "A big set of desktop widgets in one style, with a searchable gallery to add them.",
    "dependencies": [], "tags": ["desktop", "bar", "panel", "clock", "system", "productivity", "media", "fun"],
}
# Every program a widget may start, and who uses it. Becomes `dependencies` and the README's table.
PROGRAMS = [
    (["xdg-open"], "Links, files and folders you click"),
    (["sh", "awk", "cat", "chmod", "cut", "grep", "head", "nproc", "od", "ps", "rm", "sed", "sort", "tr"], "Small shell steps in several widgets"),
    (["python3"], "AI Usage, Mail, Radio volume, Visualizer"),
    (["busctl"], "Notifications, Now Playing (seeking), Power Profile, Tray"),
    (["pactl", "parec", "wpctl"], "Audio Devices, Privacy, Quick Settings, Visualizer, Volume"),
    (["nmcli", "tailscale"], "Wi-Fi, VPN"),
    (["bluetoothctl"], "Bluetooth"),
    (["ping"], "Ping"),
    (["upower"], "Device Batteries"),
    (["top", "kill"], "Processes"),
    (["lspci"], "GPU (its name)"),
    (["systemctl", "journalctl"], "Services"),
    (["checkupdates", "paru", "yay", "dnf", "apt", "zypper", "flatpak", "sudo"], "Updates, whichever you have"),
    (["umbriel", "niri", "hyprctl"], "Workspaces, Windows, Active Window, Keybinds, for the compositor you run"),
    (["mpv", "pkill"], "Radio, Dictionary (recordings)"),
    (["gpu-screen-recorder", "wf-recorder", "wl-screenrec"], "Recorder, whichever you have"),
    (["fd", "fdfind", "find"], "File Search, whichever you have"),
    (["gtk-launch"], "Apps"),
    (["gh"], "GitHub widgets"),
    (["docker", "podman"], "Containers"),
    (["ssh"], "SSH"),
    (["kdeconnect-cli"], "Phone"),
    (["lpstat", "cancel"], "Printers"),
]
META["dependencies"] = [p for names, _ in PROGRAMS for p in names]
CATEGORIES = {
    "time": ("Time and Planning", "clock"), "info": ("Info and Feeds", "news"), "system": ("System", "cpu"),
    "controls": ("Controls", "adjustments"), "desktop": ("Desktop", "app-window"), "media": ("Media", "music"),
    "work": ("Productivity", "checklist"), "tools": ("Utilities", "tool"), "dev": ("Developer", "code"),
    "home": ("Home and Devices", "home"), "fun": ("Fun", "device-gamepad-2"),
}
def b(key, label, default, desc=None): return dict(key=key, type="bool", label=label, default=default, desc=desc)
def i(key, label, default, lo, hi, desc=None, step=1): return dict(key=key, type="int", label=label, default=default, min=lo, max=hi, step=step, desc=desc)
def s(key, label, default, desc=None): return dict(key=key, type="string", label=label, default=default, desc=desc)
def secret(key, label, desc=None): return dict(key=key, type="string", label=label, default="", desc=desc, secret=True)
def l(key, label, default, desc=None): return dict(key=key, type="string_list", label=label, default=default, desc=desc)
def sel(key, label, default, options, desc=None): return dict(key=key, type="select", label=label, default=default, options=options, desc=desc)
def folder(key, label, default, desc=None): return dict(key=key, type="folder", label=label, default=default, desc=desc)
SOUND = b("sound", "Play a sound", True)
SIZES = {"small": "Small", "medium": "Medium", "large": "Large", "xlarge": "Extra large", "free": "Free"}
# sizes: the fixed sizes the widget has a layout for, as "small medium*"; * marks the default.
# A widget without sizes still uses the older layout that follows its content.
def w(id, name, cat, glyph, desc, settings=(), needs="", sizes=""):
    names = sizes.replace("*", "").split()
    assert all(z in SIZES for z in names) and (not names or sizes.count("*") == 1), id
    return dict(id=id, name=name, cat=cat, glyph=glyph, desc=desc, settings=list(settings), needs=needs, sizes=names,
                default=next((z[:-1] for z in sizes.split() if z.endswith("*")), None))

WIDGETS = [
    w("clock", "Clock", "time", "clock", "Big digital clock in three styles.", [
        sel("style", "Style", "stacked", [("stacked", "Stacked"), ("inline", "One line"), ("tiles", "Tiles")]),
        b("show_seconds", "Show seconds", False, "Not in the small size."), b("show_date", "Show date", True)], sizes="small medium* large"),
    w("analog-clock", "Analog Clock", "time", "clock-hour-4", "Clock face with hands.", [
        sel("marks", "Hour marks", "bars", [("bars", "Bars"), ("dots", "Dots"), ("numbers", "Numbers"), ("none", "None")]),
        i("size", "Size", 220, 100, 600, "Diameter in pixels.", 10), b("show_seconds", "Show second hand", True), b("show_date", "Show date", True)]),
    w("world-clock", "World Clock", "time", "world", "The time in other cities, with day or night.", [
        l("zones", "Timezones", ["America/Los_Angeles", "Europe/London", "Asia/Tokyo"], "Names such as Europe/Paris. Add =Label to rename one: Asia/Tokyo=Office.")]),
    w("calendar", "Calendar", "time", "calendar-month", "Month view with your events.", [
        sel("week_start", "Week starts on", "sunday", [("sunday", "Sunday"), ("monday", "Monday")])], sizes="small medium large* xlarge"),
    w("agenda", "Agenda", "time", "calendar-event", "Upcoming events from Noctalia's calendar, with join buttons.", [i("count", "Events to show", 6, 1, 15)], "A calendar connected in Noctalia"),
    w("countdown", "Countdown", "time", "calendar-time", "Days until the dates you care about."),
    w("timer", "Timer", "time", "hourglass", "Countdown timer with presets.", [SOUND]),
    w("stopwatch", "Stopwatch", "time", "stopwatch", "Stopwatch with laps; marks the fastest and slowest."),
    w("alarm", "Alarms", "time", "alarm", "Alarms for every day, weekdays, weekends or once.", [SOUND]),
    w("pomodoro", "Pomodoro", "time", "brain", "Focus sessions and breaks.", [
        i("work", "Focus minutes", 25, 1, 180), i("short_break", "Short break minutes", 5, 1, 60), i("long_break", "Long break minutes", 15, 1, 120),
        i("rounds", "Sessions before a long break", 4, 1, 10), b("auto_start", "Start the next one automatically", True), SOUND]),
    w("progress", "Time Progress", "time", "hourglass-high", "How much of the day, week, month and year has passed."),

    w("weather", "Weather", "info", "cloud", "Now, the next hours and the coming days.", [
        b("show_place", "Show the place name", True),
        sel("units", "Units", "auto", [("auto", "Same as Noctalia"), ("metric", "Celsius"), ("imperial", "Fahrenheit")])], "Weather turned on in Noctalia", "small medium large* xlarge"),
    w("sun", "Sunrise and Sunset", "info", "sunrise", "Where the sun is on its arc today.", needs="Weather turned on in Noctalia"),
    w("moon", "Moon Phase", "info", "moon", "Tonight's moon and the next full moon.", [sel("hemisphere", "Hemisphere", "north", [("north", "Northern"), ("south", "Southern")])]),
    w("air-quality", "Air Quality", "info", "lungs", "Air quality index and pollutants where you are.", needs="Open-Meteo"),
    w("news", "News", "info", "news", "Headlines from any RSS or Atom feed.", [
        l("feeds", "Feeds", ["https://feeds.bbci.co.uk/news/world/rss.xml", "https://news.ycombinator.com/rss"], "Addresses of RSS or Atom feeds."), i("count", "Headlines per page", 5, 1, 12)], "The feeds you add"),
    w("stocks", "Stocks", "info", "chart-line", "Prices with today's chart.", [l("symbols", "Symbols", ["^GSPC", "AAPL", "MSFT", "NVDA"], "Yahoo Finance symbols.")], "Yahoo Finance"),
    w("crypto", "Crypto", "info", "currency-bitcoin", "Coin prices with a 7-day chart.", [
        l("coins", "Coins", ["bitcoin", "ethereum", "solana"], "CoinGecko ids, which are the last part of a coin's page address."),
        sel("currency", "Currency", "usd", [(c, c.upper()) for c in ("usd", "eur", "gbp", "jpy", "cad", "aud", "chf", "inr", "mxn", "brl")])], "CoinGecko"),
    w("sports", "Scores", "info", "trophy", "Live scores and upcoming games.", [
        sel("league", "League", "basketball/nba", [("basketball/nba", "NBA"), ("football/nfl", "NFL"), ("baseball/mlb", "MLB"), ("hockey/nhl", "NHL"), ("soccer/eng.1", "Premier League"),
            ("soccer/esp.1", "La Liga"), ("soccer/ger.1", "Bundesliga"), ("soccer/ita.1", "Serie A"), ("soccer/usa.1", "MLS"), ("soccer/uefa.champions", "Champions League"),
            ("football/college-football", "College football"), ("basketball/mens-college-basketball", "College basketball"), ("basketball/wnba", "WNBA")]),
        s("team", "Only this team", "", "Part of a team's name. Empty shows every game."), i("count", "Games to show", 5, 1, 12)], "ESPN"),
    w("packages", "Packages", "info", "package", "Your tracking numbers, one click from the carrier's page."),
    w("transit", "Departures", "info", "bus-stop", "Next buses and trains at a stop.", [s("stop", "Stop", "", "Stop name with its city."), i("count", "Departures to show", 6, 1, 12)], "Transitous"),
    w("commute", "Commute", "info", "route", "Travel time from your location to places you add.", [
        l("places", "Places", [], "An address, or Label=address."), sel("mode", "Travel by", "driving", [("driving", "Car"), ("cycling", "Bike"), ("walking", "Foot")]),
        sel("units", "Distance", "metric", [("metric", "Kilometers"), ("imperial", "Miles")])], "OpenStreetMap"),

    w("system", "System Overview", "system", "dashboard", "CPU, memory, temperature and disk in four rings.", sizes="small medium* large xlarge"),
    w("cpu", "CPU", "system", "cpu", "Usage, temperature, speed and every core.", [b("show_cores", "Show cores", True)]),
    w("memory", "Memory", "system", "device-sd-card", "RAM and swap."),
    w("gpu", "GPU", "system", "device-desktop-analytics", "Usage, temperature and VRAM, if the driver reports them."),
    w("temperatures", "Temperatures", "system", "temperature", "Every temperature sensor, hottest first.", [sel("unit", "Unit", "c", [("c", "Celsius"), ("f", "Fahrenheit")]), i("count", "Sensors to show", 8, 1, 20)]),
    w("fans", "Fans", "system", "propeller", "Fan speeds that spin."),
    w("disk", "Storage", "system", "database", "Free space on each disk.", [l("paths", "Only these folders", [], "Mount points to show. Empty shows every disk.")]),
    w("network-speed", "Network Speed", "system", "network", "Live download and upload.", [sel("unit", "Unit", "bytes", [("bytes", "Bytes (MB/s)"), ("bits", "Bits (Mb/s)")])]),
    w("battery", "Battery", "system", "battery-3", "Charge, power draw, time left and health."),
    w("uptime", "Uptime", "system", "arrow-big-up-lines", "How long the computer has been on, and what it runs."),
    w("processes", "Processes", "system", "list-details", "What uses the most CPU or memory; click twice to end one.", [sel("sort", "Sort by", "cpu", [("cpu", "CPU"), ("mem", "Memory")]), i("count", "Processes to show", 8, 3, 20)]),
    w("updates", "Updates", "system", "refresh-dot", "Waiting updates from your package manager and Flatpak.", [i("hours", "Check every (hours)", 3, 1, 48)]),

    w("quick-settings", "Quick Settings", "controls", "adjustments", "Eight switches: Wi-Fi, Bluetooth, sound, dark mode and more."),
    w("volume", "Volume", "controls", "volume", "Speaker and microphone sliders.", needs="wpctl"),
    w("audio-devices", "Audio Devices", "controls", "headphones", "Switch speakers, headphones and microphones.", needs="pactl"),
    w("privacy", "Privacy", "controls", "shield-check", "Which apps use the microphone or camera right now.", needs="pactl"),
    w("brightness", "Brightness", "controls", "sun", "Screen brightness slider and presets."),
    w("night-light", "Night Light", "controls", "moon-stars", "Warm colors in the evening, always or never."),
    w("wifi", "Wi-Fi", "controls", "wifi", "Networks nearby; click to connect.", needs="NetworkManager"),
    w("bluetooth", "Bluetooth", "controls", "bluetooth", "Paired devices; click to connect.", needs="bluetoothctl"),
    w("vpn", "VPN", "controls", "shield-lock", "Switches for VPN, WireGuard and Tailscale.", needs="NetworkManager or Tailscale"),
    w("power-profile", "Power Profile", "controls", "bolt", "Saver, balanced or performance."),
    w("do-not-disturb", "Do Not Disturb", "controls", "bell-off", "Silence notifications, for a while or until you turn it off."),
    w("keep-awake", "Keep Awake", "controls", "coffee", "Stop the screen from locking or turning off."),
    w("keyboard-layout", "Keyboard Layout", "controls", "keyboard", "Current layout, and switch to the next."),
    w("session", "Session", "controls", "power", "Lock, sleep, log out, restart or shut down, with a second click to confirm."),

    w("launcher", "Apps", "desktop", "rocket", "Icons for your favorite apps.", [l("apps", "Apps", [], "Desktop entry names, such as firefox. Empty uses the apps pinned to the dock."), i("columns", "Columns", 4, 1, 12)]),
    w("workspaces", "Workspaces", "desktop", "layout-grid", "Workspaces with the apps on them; click to switch.", needs="Umbriel, niri or Hyprland"),
    w("windows", "Windows", "desktop", "app-window", "Open windows; click to focus.", [i("count", "Windows to show", 10, 1, 30)], "Umbriel, niri or Hyprland"),
    w("active-window", "Active Window", "desktop", "focus-2", "The window you are working in.", needs="Umbriel, niri or Hyprland"),
    w("tray", "Tray", "desktop", "apps", "Apps running in the background."),
    w("notifications", "Notifications", "desktop", "bell", "Recent notifications. Kept in memory only.", [i("count", "Notifications to show", 5, 1, 12)]),
    w("wallpaper", "Wallpaper", "desktop", "photo", "Preview, shuffle and step through wallpapers.", [s("output", "Screen", "", "Connector such as DP-1. Empty follows the focused screen.")]),
    w("theme", "Theme", "desktop", "palette", "Dark mode, palettes and color swatches to copy."),

    w("now-playing", "Now Playing", "media", "music", "Album art, controls and a seek bar.", [
        b("only_playing", "Only while playing", False, "Hide the widget 10 seconds after the music stops or is paused.")], sizes="small medium* large"),
    w("visualizer", "Visualizer", "media", "wave-sine", "Bars that move with the sound.", [sel("style", "Style", "bars", [("bars", "Bars"), ("mirror", "Mirrored"), ("blocks", "Blocks")]), i("bands", "Bars", 24, 6, 48)], "parec, python3"),
    w("lyrics", "Lyrics", "media", "microphone-2", "Lyrics that follow the song.", needs="LRCLIB"),
    w("photo-frame", "Photo Frame", "media", "photo", "Slideshow of a folder.", [folder("folder", "Folder", "~/Pictures"), i("seconds", "Seconds per picture", 30, 3, 3600), b("shuffle", "Shuffle", True)], sizes="small medium large* xlarge"),
    w("radio", "Radio", "media", "radio", "SomaFM stations and your own streams.", [l("stations", "Your stations", [], "Name=https://address-of-the-stream")], "mpv, SomaFM"),

    w("calculator", "Calculator", "work", "calculator", "Keypad and typed formulas, with history.", sizes="large* xlarge"),
    w("converter", "Converter", "work", "transform", "Length, weight, temperature, volume, speed and data."),
    w("currency", "Currency", "work", "coins", "Convert money with daily rates.", [s("base", "Your currency", "USD"), l("currencies", "Convert to", ["EUR", "GBP", "JPY", "CAD", "MXN"])], "Frankfurter"),
    w("notes", "Notes", "work", "note", "Colored sticky notes with Markdown.", [s("notebook", "Notebook", "main", "Widgets with the same name show the same notes.")]),
    w("todo", "To-do", "work", "checklist", "Task list.", [s("list", "List", "main", "Widgets with the same name show the same tasks.")], sizes="small medium large* xlarge free"),
    w("habits", "Habits", "work", "target", "Daily habits and streaks."),
    w("clipboard", "Clipboard", "work", "clipboard", "Recent copied text. Kept in memory only.", [i("count", "Entries to show", 6, 1, 15), b("hide", "Hide text at first", False)]),
    w("dictionary", "Dictionary", "work", "book-2", "Definitions, and a word of the day.", needs="Free Dictionary API"),
    w("translator", "Translate", "work", "language", "Translate text between 17 languages.", needs="MyMemory"),
    w("mail", "Mail", "work", "mail", "Unread mail from an IMAP account.", [s("host", "IMAP server", "", "Such as imap.gmail.com."), i("port", "Port", 993, 1, 65535), s("user", "User name", ""), secret("password", "App password", "Use an app password, not your main one. Noctalia stores it in its settings file."),
        i("minutes", "Check every (minutes)", 5, 1, 120), b("notify", "Notify about new mail", True), s("webmail", "Webmail address", "", "Opened by the link button.")], "python3, an IMAP account"),
    w("bookmarks", "Bookmarks", "work", "bookmark", "Sites one click away."),

    w("screenshot", "Screenshot", "tools", "camera", "Region, window, screen or annotate."),
    w("recorder", "Recorder", "tools", "video", "Record the screen.", [folder("folder", "Save to", "~/Videos"), b("audio", "Record sound", True)], "gpu-screen-recorder, wf-recorder or wl-screenrec"),
    w("color-picker", "Color Picker", "tools", "color-picker", "Pick a color from the screen; shades and history."),
    w("qr-code", "QR Code", "tools", "qrcode", "Codes for text, links and Wi-Fi, made on this computer.", [s("text", "Text", "", "Shown when the widget loads.")]),
    w("emoji", "Emoji", "tools", "mood-smile", "Search, click and paste."),
    w("password", "Password", "tools", "password", "Strong random passwords."),
    w("file-search", "File Search", "tools", "file-search", "Find files by name.", [folder("folder", "Search in", "~")]),
    w("keybinds", "Keybinds", "tools", "command", "Cheat sheet made from your compositor's config.", [i("count", "Rows", 12, 4, 40)], "Umbriel, niri or Hyprland"),

    w("github", "GitHub", "dev", "brand-github", "Unread notifications.", [i("count", "Notifications to show", 6, 1, 15)], "gh"),
    w("pull-requests", "Pull Requests", "dev", "git-pull-request", "Your open pull requests, and those waiting for you.", needs="gh"),
    w("contributions", "Contributions", "dev", "brand-github", "GitHub activity heatmap.", [i("weeks", "Weeks", 26, 8, 53), s("user", "User", "", "Empty shows your own.")], "gh"),
    w("ci", "CI Status", "dev", "circle-check", "Latest workflow run of each repository.", [l("repos", "Repositories", [], "owner/name. Empty uses the ones you pushed to last."), b("notify", "Notify when a run fails", True)], "gh"),
    w("containers", "Containers", "dev", "brand-docker", "Start, stop and restart containers.", needs="Docker or Podman"),
    w("services", "Services", "dev", "server-cog", "Failed systemd units, and the ones you watch.", [l("units", "Always show", [], "Unit names, such as sshd. Write user:name for your own services.")]),
    w("ssh", "SSH", "dev", "terminal-2", "Connect to hosts from ~/.ssh/config."),
    w("ping", "Ping", "dev", "access-point", "Is it up, and how fast?", [l("hosts", "Hosts", ["1.1.1.1", "github.com"]), i("seconds", "Check every (seconds)", 10, 2, 600), b("notify", "Notify when one goes down", False)]),
    w("ai-chat", "Ask AI", "dev", "sparkles", "Ask a command-line AI and read the answer here.", [l("command", "Command", ["claude", "-p"], "Your question is added at the end. For Ollama: ollama, run, llama3.")], "claude, ollama or similar"),
    w("ai-usage", "AI Usage", "dev", "robot", "Claude Code tokens per day, from local logs.", needs="python3"),

    w("home-assistant", "Home Assistant", "home", "home", "Switches and sensors from your smart home.", [s("url", "Server address", "", "Such as http://homeassistant.local:8123."), secret("token", "Access token", "A long-lived access token from your Home Assistant profile."), l("entities", "Entities", [], "Such as light.kitchen.")], "Home Assistant"),
    w("phone", "Phone", "home", "device-mobile", "Battery, ring, ping and send the clipboard.", needs="KDE Connect"),
    w("device-batteries", "Device Batteries", "home", "battery-3", "Mouse, keyboard, headset and controller.", needs="upower"),
    w("printer", "Printers", "home", "printer", "Printer status and jobs.", needs="CUPS"),
    w("printer-3d", "3D Printer", "home", "cube-3d-sphere", "Progress and temperatures.", [sel("kind", "Software", "moonraker", [("moonraker", "Klipper (Moonraker)"), ("octoprint", "OctoPrint")]), s("url", "Address", ""), secret("key", "API key", "Needed for OctoPrint.")], "Moonraker or OctoPrint"),

    w("pet", "Pet", "fun", "paw", "A small friend that wants food, play and sleep."),
    w("quote", "Quote", "fun", "quote", "A quote every day.", needs="ZenQuotes"),
    w("fact", "Random Fact", "fun", "bulb", "Useless knowledge.", needs="Useless Facts"),
    w("dice", "Dice", "fun", "dice-5", "Up to six dice, d4 to d20."),
    w("coin", "Coin Flip", "fun", "coin", "Heads or tails."),
    w("magic-ball", "Magic 8 Ball", "fun", "crystal-ball", "Ask it anything."),
    w("game-2048", "2048", "fun", "grid-4x4", "Slide and merge tiles."),
    w("minesweeper", "Minesweeper", "fun", "bomb", "The first click is always safe.", [sel("level", "Size", "easy", [("easy", "Small"), ("medium", "Medium"), ("hard", "Large")])]),
    w("tic-tac-toe", "Tic-Tac-Toe", "fun", "tic-tac", "Play against the computer.", [sel("level", "Opponent", "normal", [("normal", "Makes mistakes"), ("hard", "Perfect")])]),
    w("memory-game", "Memory", "fun", "cards", "Find the pairs."),
    w("lights-out", "Lights Out", "fun", "bulb", "Turn off every light."),
]
