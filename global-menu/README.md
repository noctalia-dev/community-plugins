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
| Entries | Bar widget: `menubar`; panel: `menu`; launcher providers: `hud`, `menu-hud`; service: `service` |
| Launcher Prefix | `/hud`, `/menuhud` |

## Requirements

- Noctalia with plugin API level 42 or newer. This version uses content-sized
  panels (API 42) and keyboard scroll-to-selection (API 33), as well as the
  shell's corner-radius setting (API 26).
- `python3` with `python3-dbus` and `python3-gi` on `PATH` (the manifest
  declares exactly these). The plugin spawns its Python companion daemon
  automatically; you never run it by hand.
- `wtype` on `PATH` if you want **shortcut menus**: item clicks either
  activate a GTK action on the application's own action bus (GIMP-style
  mappings) or synthesize real keystrokes into the focused window.
- Window tracking uses the standard `wlr_foreign_toplevel_management_unstable_v1`
  Wayland protocol, so any compositor that speaks it works identically —
  Hyprland, niri, sway, river, Wayfire, labwc, KWin, MangoWC and others.
  No compositor-specific IPC (`hyprctl`, `niri msg`, `swaymsg`, ...) is used.
- For native menus, the application must either register with the AppMenu
  registrar (most Qt, Electron, Chromium and Firefox apps) or export a
  GTK menubar (GTK 3/4 apps). Qt applications that export a menubar but
  never register it (common on compositors without KDE's appmenu protocol)
  are found on their own D-Bus connection. Applications that do none of
  this fall back to curated shortcut menus or window/session actions.

## Usage

Once enabled, open Noctalia's settings and add the **Global Menu** (`menubar`)
widget to your bar. The widget appears only when a window is focused.

- Click a menu label in the bar to open the popup on that menu; click the
  same label again (or re-click the app name) to close it. Switching labels
  while the popup is open closes and reopens it, so it re-anchors under the
  freshly clicked label like on macOS.
- Click the **application name** to open the app menu: *About \<app\>* (opens
  an info view with the app id, menu source and window state), *Minimize*,
  *Maximize*, *Fullscreen* (with live checkmarks), a *Resize* group
  (*Restore Size*, *Maximize*, *Fullscreen*) and *Quit \<app\>* — which
  activates the application's own Quit item when it exports one, and
  otherwise closes every window of the app.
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
toggles that are on. Every word you type must appear in the label or the
path. Activating a result runs the item in the application, exactly like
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
plugin row); the two widget settings are edited where the widget is added.

| Setting | Type | Default | Description |
| --- | --- | --- | --- |
| `show_app_name` | `bool` | `true` | Show the focused app's name in front of its menus. |
| `hover_navigation` | `bool` | `true` | Switch top-level menus and select rows by hovering; submenus still require click or `Right`. |
| `shortcut_menus` | `bool` | `true` | Curated menus for apps that export none; clicks activate GTK actions or send keystrokes (`wtype`). |
| `fallback_menus` | `bool` | `true` | Window and session actions for apps with no menu at all. |
| `highlight_color` | `select` | `primary` | Theme color for the open menu's label and the hovered or selected row: `primary`, `secondary` or `tertiary`. |
| `highlight_style` | `select` | `tint` | `tint` shades the highlight faintly; `solid` fills it with the color and switches the text on it to the matching `on_` color. |
| `max_menus` | `int` (widget) | `0` | Hard cap on top-level menu labels in the bar; `0` shows every menu. |
| `bar_max_width` | `int` (widget) | `0` | Max width in px for the app name and menu labels before the rest moves under »; `0` fits to half of the screen width. |

Corner radii of the menu labels and rows follow the shell's roundness setting
(`shell.corner_radius_scale`), so a square shell gets square menus.

## IPC

The service entry accepts two events (services have no output, so target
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

1. `com.canonical.dbusmenu` via the AppMenu registrar
2. `org.gtk.Menus`
3. Curated shortcut mappings (bundled in `daemon/shortcuts/apps.zip`)
4. Fallback window and session actions

The bar widget renders the focused app's name and its top-level menu labels
and hides itself entirely when there is nothing to show. Because the shell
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
this project would not exist without it.

## License

GPL-3.0-or-later; see `LICENSE`.
