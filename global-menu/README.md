# Global Menu

A macOS-style menu bar for Noctalia Shell. The focused application's menus
move into the top bar: the app name plus one label per top-level menu, with a
popup that renders the full menu tree — checkmarks, accelerators, submenus and
keyboard navigation — and activates items in the real application. Clicking
the app name opens a macOS-style application menu (About, Minimize, Maximize,
Fullscreen, Resize and Quit), and menu labels that do not fit the bar move
under a » button instead of being cut off.

## Plugin

| Field | Value |
| --- | --- |
| ID | `amancode22/global-menu` |
| Version | `2.0.0` (plugin API `42`) |
| Entries | Bar widget: `menubar`; panel: `menu`; launcher providers: `hud`, `menu-hud`; layer: `shield`; service: `service` |
| Launcher Prefix | `/hud`, `/menuhud` |
| Translations | English (`en`), Turkish (`tr`) |

## Requirements

- Noctalia with plugin API level 42 or newer. This version uses content-sized
  panels (API 42) and keyboard scroll-to-selection (API 33), as well as the
  shell's corner-radius setting (API 26).
- `python3` (**Python 3.10+** on Linux 5.3+ for `os.pidfd_open`; CI tests
  Python 3.10–3.14) with `python3-dbus` and `python3-gi` on `PATH` (the
  manifest declares exactly these). The plugin spawns its Python companion
  daemon automatically; you never run it by hand.
- `wtype` on `PATH` if you want **shortcut menus**: item clicks either
  activate a GTK action on the application's own action bus (GIMP-style
  mappings) or synthesize real keystrokes into the focused window.
- Window tracking is **protocol-first**, binding the standard Wayland
  protocols where advertised: `zwlr_foreign_toplevel_manager_v1` (window
  tracking and management), `ext_workspace_manager_v1` (workspace topology
  and occupancy), and `ext_foreign_toplevel_list_v1` (toplevel enumeration).
  Optional compositor adapters supplement process-identity proof and
  workspace occupancy without claiming identical capabilities on every
  desktop: **niri** (`niri` IPC), **Hyprland** (`hyprctl`), **Sway**
  (`swaymsg`), and **Umbriel** (window-geometry actions and occupancy).
  In production today, command authorization combines the protocol-first
  snapshot (`_authorize_reconciled()`) with live compositor `_guard()`
  focus/PID/lifetime checks; cross-protocol exact identifier joins
  (`reconciled_view()`, `reconcile_all`) are scaffolded and test-covered
  as follow-up work rather than on the live dispatch path.
  The daemon reports an honest **Capability Level (A–D)** at runtime:
  - **Level A:** Verified focus identity + process PID + workspace placement
    (full automatic discovery, Discovery Shield, native matching, mappings,
    and window controls).
  - **Level B:** Foreign-toplevel tracking and window management without
    verified compositor PID identity (native exports via manual selection,
    mappings, and window controls; PID-scoped AT-SPI discovery stays off).
  - **Level C:** Manual native exporter selection (`com.canonical.dbusmenu`
    or app-scoped `org.gtk.Menus` / `org.gtk.Actions`) bound strictly to a
    live D-Bus sender and process lifetime, working even without compositor
    IPC.
  - **Level D:** No verified window tracking or live exporter selected
    (Finder desktop menu, manual exporter discovery, and safe degradation).
- For native menus, the application must either register with the AppMenu
  registrar (most Qt, Electron, Chromium and Firefox apps) or export a
  GTK menubar (GTK 3/4 apps). Qt applications that export a menubar but
  never register it (common on compositors without KDE's appmenu protocol)
  are found on their own D-Bus connection. Applications that do none of
  this fall back to curated shortcut menus or window/session actions.
- When compositor-specific IPC cannot independently prove the focused
  process, native exporters are not assigned to a window by app ID, title or
  enumeration order. Use the app-name menu's **Find native menu exporters**
  action to inspect verified D-BusMenu/GTK exports and explicitly select the
  exact sender and object path. Duplicate exports remain separate choices.

## Desktop troubleshooting

See [Fedora and niri regression checks](https://github.com/AmanCode22/global-menu/blob/main/docs/reports/DESKTOP_REGRESSIONS.md) for safe
updates, debug-on and debug-off IPC, overflow, GTK module inspection and
optional original menu hiding. Leave the original menu visible until you
have verified native command activation.

## Usage

Once enabled, open Noctalia's settings and add the **Global Menu** (`menubar`)
widget to your bar. On a known empty workspace (with no focused window), the
bar shows the configurable **Finder** menu (*New Finder Window*,
*File Manager Preferences...*, *Global Menu Settings...*, XDG *Home /
Documents / Downloads / Desktop / Trash* with an optional *Go* menu, and
manual native exporter selection when available); when a
window is focused, it shows that application's indicator and menus. When the
application indicator is set to `hidden`, the application menu (About,
Compatibility Setup, native exporter selection, recovery controls, and Quit)
stays reachable under the `»` overflow button.

- Click a menu label in the bar to open the popup on that menu; click the
  same label again (or re-click the app name) to close it. Switching labels
  while the popup is open closes and reopens it, so it re-anchors under the
  freshly clicked label like on macOS.
- Click the **application name** to open the app menu: *About \<app\>* (opens
  an info view with the app id, menu source and window state), *Minimize*,
  *Maximize*, *Fullscreen* (with live checkmarks), a *Resize* group
  (*Restore Size*, *Maximize*, *Fullscreen*) and *Quit \<app\>* — which
  activates the application's own Quit item when it exports one, and
  otherwise offers a single-window Close Window action.
- Plugin-generated **Window** and **Session** menus are hidden by default; native application menus remain visible. Enable either generated menu or compact Maximize/Restore and Close Window buttons in settings. The controls use compositor capability and focused-window authorization checks.
- Inside the popup: `Up`/`Down` move the selection and keep it visible,
  `Right` enters a submenu, `Left` or `Backspace` goes back, and `Return`
  activates. The About view's back row and the same keys return to the app menu.
  Clicks work too; hovering a submenu highlights it but does not open it. Click
  the submenu or press `Right` to enter. Hovering another bar label while the popup
  is open switches to that menu, matching KDE's appmenu behavior. A back row
  with breadcrumbs appears inside submenus. The bar widget's mouse wheel also
  moves the selection through the currently open menu.
- **Hover menu navigation** in Settings → Plugins controls switching
  top-level menus and selecting rows on hover; submenus still require click or
  `Right`.
- The popup grows to fit its contents and is capped at 720 logical px; larger
  menus scroll with the mouse wheel, while arrow-key navigation reveals the
  selected row. Failed menu-service requests or rejected actions are logged
  and shown as an error notification.
- Noctalia's plugin API does not expose a press-and-release pointer grab across
  the bar and panel, so the exact macOS click-on-menu-button/release-on-action
  gesture cannot be implemented in this plugin alone.
- Menu labels that do not fit the bar's width budget stay reachable under the
  » button, which opens the popup with the overflowed menus listed.
  Automatic fitting estimates the section from logical output dimensions,
  bar margins, neighboring widgets and content scales. Noctalia does not
  report the final clipped slot or text measurements to bar plugins. Dynamic
  or unusually wide neighbors can still need a smaller explicit width.
  Without matching placement data the fallback uses one third of the
  logical width or half the height for a vertical bar.
- When the focused window changes or disappears, the old popup closes and the
  menu selection resets to the application menu.
- Open or close the popup from a terminal:

```sh
noctalia msg panel-toggle amancode22/global-menu:menu
```

### Menu search (HUD)

Search every item of the focused application's menus by typing, like the
Unity HUD: type `/hud` in the launcher followed by a few letters of the
item ("export png", "new tab", "zoom"). Each result shows the item's label,
its menu path (e.g. *File › Export*) and its accelerator; a checkmark marks
toggles that are on. Exact labels and label prefixes rank above ordinary
word matches, menu-path matches and bounded fuzzy matches. Try `sve` for
Save, `nt` or `nwtb` for New Tab, `file save` to disambiguate a path, or
`Ctrl+S` to find an exported keyboard shortcut. Initials and abbreviated
words are matched against command labels, not menu paths. Exact initials rank
above incidental internal substrings (but below literal labels and prefixes);
shorter labels break initial and fuzzy ties. A complete menu-path word followed
by a command prefix outranks incidental substrings in another command. Equivalent Unicode
spellings and whitespace match, and explicit shortcut searches accept modifier
reordering, `Control` as `Ctrl`, and the literal plus key (`Ctrl++`). Disabled
commands remain excluded unless explicitly deferred for verification on use. The HUD is available through the launcher even without the
bar widget, provided the plugin service is running. Activating a result runs the item in the application, exactly like
clicking it in the popup.

It works without the bar widget, so it is also handy on bars with no room
for a menu strip. Bind it to a key in your compositor to open it directly:

```sh
noctalia msg panel-toggle launcher /hud
```

To browse the menus instead, type `/menuhud`. With nothing typed it lists
the top-level menus (*File ›*, *Edit ›*, ...); choosing one (Enter or click)
opens it, and *‹ Back* goes up a level. Typing searches like `/hud`: at the
top level across every menu, inside a menu only within that menu.

```sh
noctalia msg panel-toggle launcher /menuhud
```

### Custom shortcut menus

Your own per-app mappings override the shipped ones. Drop JSON files with
the same format as the bundled mappings in `daemon/shortcuts/apps.zip` into:

```
~/.config/noctalia/global-menu/shortcuts/apps
```

To have them picked up, toggle any plugin setting (which triggers a config
push) or reload the plugin. Changing the *Shortcut menus* setting instantly
enables or disables this whole source in the daemon.

## Settings

Plugin-level settings are edited under Settings → Plugins (the gear on the
plugin row); widget settings are edited where the widget is added. Every key
below matches `plugin.toml` directly (`plugin_api = 42`).

| Setting | Scope | Type | Default | Description |
| --- | --- | --- | --- | --- |
| `show_app_name` | plugin | `bool` | `true` | Master visibility switch for the focused application indicator. |
| `app_indicator` | plugin | `select` | `"icon"` | `"icon"`, `"name"`, `"both"`, or `"hidden"`. When hidden, the application menu (About, compatibility setup, native exporters, Quit) stays reachable under `»`. |
| `app_indicator_tooltip` | plugin | `bool` | `true` | Show the application or window title when hovering over the indicator. |
| `app_icon_size` | plugin | `int` | `16` | Application icon size in logical px (`12`–`32`). |
| `show_fallback_window` | plugin | `bool` | `false` | Show plugin-generated window controls; native application `Window` menus are always preserved. |
| `show_fallback_session` | plugin | `bool` | `false` | Show the generated `Session` menu when the application has no native menu. |
| `show_window_buttons` | plugin | `bool` | `false` | Show compact window control buttons for the focused window when supported. |
| `window_button_maximize` | plugin | `bool` | `true` | Include Maximize / Restore in the window controls. |
| `window_button_close` | plugin | `bool` | `true` | Include Close Window in the window controls. |
| `window_buttons_position` | plugin | `select` | `"after"` | Place window controls `"before"` or `"after"` menu labels. |
| `hover_navigation` | plugin | `bool` | `true` | Switch top-level menus by hovering over their labels; submenu rows highlight but open only on click or `Right`. |
| `shortcut_menus` | plugin | `bool` | `true` | Show curated menus for applications that export none; clicks activate GTK actions or send keystrokes (`wtype`). |
| `accessible_menus` | plugin | `bool` | `false` | Experimental opt-in AT-SPI discovery and mapped AccessKit commands (requires verified PID provider and an enabled accessibility bus). |
| `fallback_menus` | plugin | `bool` | `true` | Show window and session actions when the application exports no menu at all. |
| `available_menus_only` | plugin | `bool` | `false` | Hide menu items that cannot be used right now, and menus with none left. |
| `highlight_color` | plugin | `select` | `"primary"` | Theme color for the open menu's label and the hovered or selected row (`"primary"`, `"secondary"`, or `"tertiary"`). |
| `highlight_style` | plugin | `select` | `"tint"` | `"tint"` shades the highlight faintly; `"solid"` fills it completely and switches text to the contrasting `on_` color. |
| `desktop_name` | plugin | `string` | `"Finder"` | Name displayed on an empty workspace. |
| `show_finder_go` | plugin | `bool` | `true` | Show the Finder Go menu (Home, Documents, Downloads, Desktop, and Trash). |
| `desktop_customization` | plugin | `string` | `""` | Optional validated JSON for custom top-level menus, system tools, visibility, and Finder overrides. |
| `show_menu_icons` | plugin | `bool` | `true` | Show menu item and custom menu icons while keeping checkmarks visible. |
| `system_file_manager` | plugin | `bool` | `false` | Show a File Manager launcher in the system menu. |
| `show_recent_items` | plugin | `bool` | `false` | Opt in to lazy, bounded reading of local freedesktop recent documents when opening Recent Items. |
| `recent_items_limit` | plugin | `int` | `10` | Maximum recent documents displayed (`1`–`30`). |
| `logo_icon` | widget | `glyph` | `"brand-apple-filled"` | Icon glyph name for the left-side system logo; empty uses a neutral menu glyph so recovery stays reachable. |
| `logo_image` | widget | `file` | `""` | Custom image path (`.png`, `.jpg`, `.jpeg`, `.webp`, `.svg`); leave empty to use `logo_icon`. |
| `icon_scale` | widget | `double` | `1.0` | Scale of the logo glyph or custom image (`0.1`–`2.0`, step `0.1`). |
| `max_menus` | widget | `int` | `0` | Maximum visible top-level labels (`0`–`60`); remaining menus stay under `»`. `0` uses the size budget alone. |
| `bar_max_width` | widget | `int` | `0` | Maximum width in logical px (`0`–`4000`) for the app name and menu labels; `0` estimates space from the bar layout. |
| `menu_spacing` | widget | `int` | `8` | Space in px (`0`–`40`) between the app name and each menu label. |

Corner radii of the menu labels and rows follow the shell's roundness setting
(`shell.corner_radius_scale`), so a square shell gets square menus.


## Desktop integration and customization

The empty-workspace Finder menu uses local actions, never the last focused
application's activation keys. Set **Desktop display name** and **Finder Go
menu** in plugin settings. Home, Documents, Downloads and Desktop follow
GLib's XDG user-directory resolution; Trash uses `trash:///`. Unsupported
handlers or missing directories fail without invoking another application
menu. The default file manager may reuse a window. For a manager-specific
new-window or preferences action, explicitly supply an argument array.

**Desktop customization (JSON)** is an optional string setting. Paste a JSON
object like this (adapt application IDs and paths to your installation):

```json
{
  "menus": [
    {
      "name": "Developer",
      "icon": "code",
      "items": [
        {"label": "Open Terminal", "icon": "terminal", "action": {"type": "argv", "value": ["kgx"]}},
        {"label": "Open VS Code", "action": {"type": "application", "value": "code.desktop"}},
        {"separator": true},
        {"label": "Links", "items": [
          {"label": "My GitHub", "action": {"type": "url", "value": "https://github.com/"}},
          {"label": "Projects", "action": {"type": "directory", "value": "/home/you/Projects"}}
        ]}
      ]
    },
    {
      "name": "Editor tools",
      "apps": ["code"],
      "items": [{"label": "Editor", "action": {"type": "application", "value": "code.desktop"}}]
    }
  ],
  "systemTools": {
    "terminal": {"type": "argv", "value": ["kgx"]},
    "monitor": {"type": "application", "value": "org.gnome.SystemMonitor.desktop"}
  },
  "system": [
    {"label": "Projects", "action": {"type": "directory", "value": "/home/you/Projects"}}
  ],
  "hidden": ["Help"],
  "placement": "after",
  "finderNewWindow": ["thunar", "--new-window"]
}
```

- `menus`: ordered array; reorder or edit the JSON to customize. Each menu
  may have a glyph `icon`, an exact compositor app-ID allowlist `apps`, or
  `enabled: false`. Items can also set `enabled: false`. Nested `items`
  and `separator: true` are supported.
- `action.type`: `application` (installed desktop-file ID), `directory`
  (absolute path), `url` (HTTP or HTTPS), or `argv` (explicit executable
  and argument array). There is no implicit shell parsing, variable
  expansion or command substitution. Only configure commands you trust.
- `systemTools`: optional entries `launcher`, `terminal`, `monitor`,
  and `softwareCenter`, each an action object. Unconfigured entries are
  omitted; use your installed applications and commands rather than distro
  presets. `system` adds a separate Custom Actions submenu. The optional
  File Manager switch opens the default file manager.
- `hidden`: exact top-level labels to hide. Native application identity
  menus and the system recovery entry stay accessible. `placement` is
  `before` or `after` the native menus. A custom name colliding with a
  native label is omitted rather than hijacking that label.
- `finderNewWindow` and `finderPreferences`: optional explicit argument
  arrays. Without a preferences command, the row remains disabled.
- Invalid JSON or invalid action types disable the custom configuration
  as a whole. Limits: 32 KiB input, 12 top-level custom menus, 192 total
  rows, 4 submenu levels, and 24 arguments per command.
- **Menu item icons** toggles glyphs without hiding active checkmarks.
  Custom menus use the same overflow budgeting and navigation as native
  menus. The existing logo glyph, custom image and scale controls remain.

**Recent documents** is disabled by default. Enabling it adds Recent Items
to the system menu, and reads only the user's freedesktop
`recently-used.xbel` on entry. The limit is configurable from 1 to 30.
Private entries, non-local URIs, symbolic links, missing files, and executable
files are excluded. Parsing is bounded at 1 MiB; no usage history is created,
and document labels and URIs are not written to plugin diagnostics.
Disabling the setting invalidates pending results and visible recent actions.
Recent applications are not inferred from XBEL application names because
those are not reliable desktop IDs.

Open Windows switching is intentionally deferred to a dedicated follow-up PR
built on top of `main`'s verified window activation and lifetime checks.
Global custom keyboard shortcuts are likewise not registered; configured
actions use normal menu keyboard navigation. Desktop customization and
recent-document flows are covered by the offline Python and Lua suites.

Feature inspiration: [ShiroOSL/global-menu-for-gnome](https://github.com/ShiroOSL/global-menu-for-gnome)
(GPL-3.0). The implementation is independent of GNOME Shell and does not
copy its code.

## IPC

The service entry accepts refresh, reload-shortcuts, debug-on and debug-off events (services have no output, so target
`all`):

```sh
noctalia msg plugin amancode22/global-menu:service all refresh
```

Re-requests the menu tree for the focused window.

```sh
noctalia msg plugin amancode22/global-menu:service all reload-shortcuts
```

Reloads custom shortcut mappings from
`~/.config/noctalia/global-menu/shortcuts/apps`.

## Notes

- **Spawned processes.** A `python3` companion daemon (`daemon/globalmenu_daemon.py`)
  is started with the plugin and owns all D-Bus and Wayland work; it is
  stopped when the plugin is disabled, reloaded or uninstalled. Shortcut
  activation may run `wtype`.
- **Network.** The Luau entries talk to the daemon over `127.0.0.1` only
  (loopback HTTP on an ephemeral port); no external hosts are contacted.
- **Files.** Runtime state (pid file, cached menu data) lives under the
  plugin's data directory; custom shortcut mappings are read from
  `~/.config/noctalia/global-menu/shortcuts/apps`.

### How it works

A service entry spawns the Python daemon and streams its JSON output. Menu
sources, in order of preference per focused application:

1. `com.canonical.dbusmenu` via the AppMenu registrar or a matched unregistered export
2. `org.gtk.Menus`
3. Curated shortcut mappings (bundled in `daemon/shortcuts/apps.zip`)
4. Opt-in accessibility cache or one-time discovery
5. Fallback window and session actions

The bar widget renders the focused app's name and its top-level menu labels
and retains a system-menu recovery entry even when app headings are hidden. Because the shell
gives a bar widget no width to read, the strip is budgeted from the bar's
output width (or the *Menu bar width budget* setting) using conservative text
estimates.

## Troubleshooting

- **Widget never appears.** Check that `python3`, `python3-dbus` and
  `python3-gi` are installed and visible to the `python3` on Noctalia's
  `PATH`. If the daemon cannot start three times in a row, the plugin stops
  retrying and raises a notification with the daemon's last error line (for
  example `ModuleNotFoundError: No module named 'dbus'`); reload the plugin
  after fixing it. Plugin log lines, including the daemon's error output,
  carry the `[global-menu]` prefix.
- **"No menu for this window" in the popup.** The focused app exposes neither
  a D-Bus menu nor a GTK menubar and shortcut/fallback menus are disabled (or
  the app has no curated mapping). Try enabling *Shortcut menus* and
  *Fallback menus*.
- **Shortcut menu clicks do nothing.** Install `wtype`; it is the only way to
  synthesize keystrokes into a Wayland window without compositor-specific
  calls.
- **Menus are stale after changing an app's own settings.** Toggle the popup
  closed and open, or reload the plugin, to force a fresh tree.

## Credits

This plugin is a port of [orbit-global-menu](https://github.com/Unmade760/orbit-global-menu/)
by [Unmade760](https://github.com/Unmade760), adapted to run as a Noctalia
Shell plugin. Special thanks to Unmade760 for making the original extension —
this project would not exist without it. Thanks also to
[@Eart123](https://github.com/Eart123) for contributing the Turkish settings
translation (`translations/tr.json`).

## License

GPL-3.0-or-later; see `LICENSE`.

## Wayland discovery and accessibility

The daemon probes registered D-BusMenu, unregistered Qt and GTK module
exports, then GTK menus. Mappings (including intentional blanks) precede
learned menus. A configured fallback or mapping can appear during probing.
Hover the app name for the source or open About. Native readers subscribe
to layout, property and action changes.

At Level C, choose **Find native menu exporters** from the app-name menu.
The list shows each export's D-Bus unique sender, interface family and object
path; selecting one binds the menu to that sender's live connection and
process lifetime. The selected D-BusMenu or GTK app-action reader remains
available without compositor-specific IPC, including while compositor focus
evidence is disconnected. Sender loss clears the selection, and the app-name
menu offers a control to clear it manually.
Explicit shortcut mappings, including intentional blanks, remain higher
priority and disable manual exporter selection for that window.
GTK window-scoped actions are not enabled without verified window ownership.
Without PID evidence, matching an exporter to a window automatically is
intentionally disabled; a manually chosen exporter is never inferred from
application names, titles, window counts or list order.

**Accessible menus** is experimental and off by default. Enable it in plugin
settings only if you want local AT-SPI discovery and mapped AccessKit commands.
PID-scoped AT-SPI discovery requires a verified compositor identity adapter
(**niri**, **Hyprland**, or **Sway**; cold Discovery Shield placement is
currently implemented for **niri** only); universal Level B/C sessions remain
limited to native exports, manual exporter selection, and explicit mappings.
Discovery may reveal menus and use `wtype` in the focused application. Leave
Show application name on (or use `»` overflow when hidden) for progress,
status, and controls. The plugin installs nothing and never hides an
application's own menu. It changes Flatpak permissions, writes a launcher, or
enables accessibility only after an explicit **Compatibility Setup** approval
(`--talk-name=org.a11y.Bus` only for Chromium/Electron Flatpaks, never
`--talk-name=*` or `--no-sandbox`, backed by `0600` SHA-256 recovery
journals); enabling accessibility applies to every application and, since
at-spi2-core 2.54 on GNOME, may also be saved in your desktop settings.
See [live checks](https://github.com/AmanCode22/global-menu/blob/main/LIVE_CHECKS.md).

Cold discovery requires the Discovery Shield. It covers the target output
with a translucent accent tint, keeps keyboard focus in the application
and offers Cancel. Noctalia 5.8.0 exposes no plugin layer blur control.
If the output cannot be verified or the layer cannot render, learning
does not start. The number in the description identifies the item under
inspection. The bar counts completed items. Cached reads do not show it.

Unknown apps get one attempt. The plugin writes an interruption record
before probing AT-SPI. Failures, cancellation, crashes and unreadable records
block automatic learning. Use app name → Retry / refresh accessible menu.
Clear accessible menu drops routes and retains a lock. Retry after changing
language, upgrading an app, fixing permissions or returning to a single
window. Native or mapped menus still take precedence. To reset everything,
disable the plugin and remove only the accessible subdirectory of its
Noctalia plugin data directory. This opts all apps back into discovery on
next enable. Keep the directory if failure locks must survive.

### Cache and live state

The daemon reads exposed roles, labels and state on focus and after
dispatch. Named commands in a closed cached popup show **Verify on use**.
Click directly to open and validate that route. Unknown state is distinct
from an observed disabled command, which stays disabled. For fingerprint-only
labels or to inspect current toggles before acting, choose the app name →
**Load live menu state**. This closes the panel and may reveal original
menus. Reopen the menu when complete. Loading checks existing routes. Retry replaces the record and runs discovery again. Check and radio
indicators show the last observed state. Dispatch requires another live
check. For live objects a separate process subscribes to the verified AT-SPI
owner and coalesces state changes for 200 ms. Structural changes can
schedule a passive refresh. A closed or hidden popup may expose no objects
to subscribe to. Use Load live menu state in that case.

Only descendants of a menu bar or a validated popup are candidates.
English standard labels may be saved verbatim. Other commands, including
translated labels, use salted fingerprints and must match the live label
before display. A fingerprint supports comparison and does not make
predictable text secret. Known dynamic groups and path-like labels are
filtered. Avoid using discovery in apps that mix private data with ordinary
commands under arbitrary headings. Dynamic menus, ambiguous popups and
unsupported labels may be omitted.

Schema 1 records include an app ID digest, status, roles, indices, shortcut
hints and navigation counts. Files are replaced atomically (0700 directory,
0600 files, 256 KiB limit). Live addresses, PIDs and checked or enabled
state stay in memory. Earlier draft caches without menu bar evidence need
a manual refresh. Schema 2 also stores up to 12 ribbon pages within the
same byte limit. Ready records can carry a deployment or executable digest.
A proven change invalidates that ready record. Legacy records and failure
locks remain readable. Up to eight window variants share a 256 KiB serialized
budget in memory and expire with the daemon. Dispatch checks the selected
page again. A successful request never proves a visible effect.

When there is no conventional accessible menu bar, the opt-in backend also
discovers visible named buttons and toggles directly inside an accessible
toolbar. Generic window-chrome panels can provide a View menu if they expose
a unique Zoom In / Zoom Out pair. It does not invoke controls during discovery,
open arbitrary tabs, scan document content as commands or persist unrecognized
labels in plaintext. Cached activation rechecks the parent route and named
action. Automatic discovery also recognizes groups nested in true toolbars,
checkboxes, radio controls, and conventionally named command panels with
multiple standard controls. A generic panel only exposes recognized standard
commands; a verified toolbar can expose unknown labels, fingerprinted at rest.
An accessible page-tab list is treated as a command ribbon only with
explicit ribbon evidence or standard headings alongside a sibling toolbar.
Selecting a recognized command tab in the global menu reads the newly visible
controls and updates the structural cache. Load live menu state explicitly
rediscovers the current surface. Setup never cycles through tabs or clicks
arbitrary buttons. Document tabs, dynamic containers and ambiguous groups are
refused. This remains framework-independent and intentionally incomplete:
a ribbon that exposes neither sufficient roles nor structural evidence may
require an explicit mapping. Retry discovery once for previously failed
applications. See [Phase 6 desktop results](https://github.com/AmanCode22/global-menu/blob/main/docs/reports/PHASE6_FINAL_REPORT.md) for earlier tested coverage, and [docs/reports/](https://github.com/AmanCode22/global-menu/tree/main/docs/reports) for archived Phase 6–9 reports.

For an optional WordCraft mapping in the existing user mapping directory,
use a JSON file such as wordcraft.json with both shortcut and accessible
menus enabled. The selector requires an exact application identifier and a
unique live button or toggle with a named action. Set role 43 (button) or 62
(toggle), an exact name and optionally action (click, press or activate,
default click). Optional parent specifies the exact immediate parent role
and name, for example `"parent":{"role":63,"name":"Toolbar"}`. Select only
commands you intend to invoke. There is no fallback after a dispatch. Test on an empty document. No mapping ships enabled for it.

```json
{"identifiers":["ai.storyteller.wordcraft"],"menus":[{"label":"View","items":[
  {"label":"Zoom In","accesskit":{"role":43,"name":"Zoom In"}}
]}]}
```

### Design notes and limits

The companion initializes D-Bus threading before starting other threads.
Within the daemon only the main connection attaches to GLib. The isolated
AT-SPI event listener owns its own process and GLib loop. The registrar starts after setup
and tracks the current owner using signals and asynchronous GetMenus calls.
Native and AT-SPI discovery run in disposable Python subprocesses with
synchronous private connections. A single supervisor passes JSON snapshots,
checks generation and focus, and reaps cancelled helpers. No live proxy,
service object or GLib connection crosses that boundary. This adds process
startup cost. Run `bash tests/stress.sh` for the
[isolated bus test and desktop checklist](https://github.com/AmanCode22/global-menu/blob/main/docs/reports/DESKTOP_REGRESSIONS.md). It adapts the PID and timeout
ideas of [Orbit #36](https://github.com/Unmade760/orbit-global-menu/commit/716011cd208014728d19df7751f5a574bae559a2)
and immediate fallback behavior of [Orbit #35](https://github.com/Unmade760/orbit-global-menu/commit/fc2150e6e4c3275dbcb05cab4a428566f4faf62e)
to the Python and Luau bridge. There is no GNOME extension dependency.
Readers and key dispatch still include synchronous calls in the companion.
The shell communicates by stream and authenticated loopback requests.
Stale revisions are dropped. Keyboard input has a residual focus race between
checking compositor state and wtype dispatch. Avoid switching during actions.

Accessibility requires niri, a unique focused process window and an
exact PID or a verified Flatpak proxy. For a proxy, the daemon checks
the app's Flatpak ID and instance, the proxy's listening socket FD and
the bind-mounted socket inode through both process roots. Inaccessible
procfs data, ambiguous owners and XWayland satellite PIDs fail closed.
Native menus can distinguish same-ID windows in separate processes.
For a shared PID, GTK app actions remain available. A GTK window action
requires a verified active action group. Ambiguous D-BusMenu exports
are refused. Other compositors retain wlr tracking.

Generic discovery needs an exposed menubar. Menu roles and popup states
support lazy opening. Only Notion gets automatic Alt reveal. Unnamed
actions stay restricted to known applications. Notion navigation checks
the selected command before Enter. Actual Size uses Ctrl+0 after verification. Zoom In
and Zoom Out use checked menu navigation. No bulk Cache.GetItems dependency
or automatic retry after uncertain dispatch.

See the [implementation and evidence matrix](https://github.com/AmanCode22/global-menu/blob/main/COMPATIBILITY.md).


## Wayland compositor compatibility

The window tracker uses standard Wayland protocols where advertised:
`zwlr_foreign_toplevel_manager_v1`, `ext_workspace_manager_v1`, and
`ext_foreign_toplevel_list_v1`. Native D-BusMenu/GTK exports and explicit
shortcut mappings are independent of compositor-specific PID APIs.
Accessibility discovery and PID-scoped activation require additional
window identity proof. Providers support **niri** (`niri` IPC), **Hyprland**
(`hyprctl`), and **Sway** (`swaymsg` tree IPC), including floating windows,
plus **Umbriel** for window geometry and occupancy.
The process start time must be readable and unchanged. Multiple windows
with the same PID remain ambiguous for window-specific commands.

On other compatible Wayland compositors (for example labwc, Wayfire,
river, or other wlroots-derived desktops), Level B native exports and mappings
can work through foreign-toplevel management, and Level C manual exporter
selection works even without compositor IPC. AT-SPI discovery is not enabled
without a verified PID provider. On compositors lacking foreign-toplevel
tracking, the plugin degrades honestly to Level C/D instead of fabricating
window or process associations. KDE/GNOME support requires suitable
compositor-side integration and is not claimed here.
Keyboard simulation requires compositor permission for the virtual
keyboard protocol; no privileged uinput fallback is installed.

When nested sessions expose multiple compositor socket variables, set
`GLOBAL_MENU_FOCUS_PROVIDER` to `niri`, `hyprland`, or `sway` in the daemon
environment to select the correct session. The corresponding socket
variable must be present. Missing IPC tools fall back to the active
foreign-toplevel handle; failed IPC reads do not switch to another
compositor. XWayland is not used as native PID proof by the new adapters.

IPC-less nested Niri (Level B → manual Level C D-BusMenu/GTK → Level B) is
verified live in [Phase 8C](https://github.com/AmanCode22/global-menu/blob/main/docs/reports/PHASE8C_REPORT.md). Hyprland and Sway
providers are covered by offline tests and have not yet been independently
verified in live Hyprland or Sway sessions.

## Historical reports

All phase reports, audits, acceptance records, and benchmark logs are archived
under [`docs/reports/`](https://github.com/AmanCode22/global-menu/tree/main/docs/reports), including
[Phase 8B.4](https://github.com/AmanCode22/global-menu/blob/main/docs/reports/PHASE8B4_REPORT.md),
[Phase 8B.5](https://github.com/AmanCode22/global-menu/blob/main/docs/reports/PHASE8B5_REPORT.md),
[Phase 8C](https://github.com/AmanCode22/global-menu/blob/main/docs/reports/PHASE8C_REPORT.md),
[PR #15 acceptance](https://github.com/AmanCode22/global-menu/blob/main/docs/reports/PR15_ACCEPTANCE_REPORT.md), and
[PR #16 acceptance](https://github.com/AmanCode22/global-menu/blob/main/docs/reports/PR16_ACCEPTANCE_REPORT.md).
