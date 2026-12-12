# Global Menu

A macOS-style menu bar for Noctalia Shell. The focused application's menus
move into the top bar: the app name plus one label per top-level menu, with a
popup that renders the full menu tree — checkmarks, icons, submenus and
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

- Noctalia with plugin API 42 or newer: the popup sizes itself to its rows
  (`height = "content"`, capped at 560 px, longer menus scroll), and corner
  radii follow the shell's roundness (API 26+).
- `python3` with `python3-dbus` and `python3-gi` on `PATH` (the manifest
  declares exactly these). The plugin spawns its Python companion daemon
  automatically; you never run it by hand.
- `wtype` on `PATH` if you want **shortcut menus**: item clicks either
  activate a GTK action on the application's own action bus (GIMP-style
  mappings) or synthesize real keystrokes into the focused window.
- Window tracking uses the standard `wlr_foreign_toplevel_management_unstable_v1`
  Wayland protocol, so any compositor that speaks it works identically —
  Hyprland, niri, sway, river, Wayfire, labwc, KWin, MangoWC and others.
  The one exception is Umbriel, which ignores the protocol's maximize and
  fullscreen requests: there those two run `umbriel msg window-toggle-*`.
- For native menus, the application must either register with the AppMenu
  registrar (most Qt, Electron, Chromium and Firefox apps) or export a
  GTK menubar (GTK 3/4 apps). Qt applications that export a menubar but
  never register it (common on compositors without KDE's appmenu protocol)
  are found on their own D-Bus connection. Applications that do none of
  this fall back to curated shortcut menus or window/session actions.

## Usage

Once enabled, open Noctalia's settings and add the **Global Menu** (`menubar`)
widget to your bar. With no focused window it shows a Finder-style menu.

- Click a menu label in the bar to open the popup on that menu; click the
  same label again (or re-click the app name) to close it. Switching labels
  while the popup is open closes and reopens it, so it re-anchors under the
  freshly clicked label like on macOS. The popup floats centered under the
  clicked label on Noctalia with plugin API 61 or newer (older shells center
  it on the pointer), sizes itself to its rows before it shows, and its
  contents pop in.
- Click the **logo** (default `brand-apple-filled`) for the system menu:
  *System Settings...*, *Sleep*, *Restart...*, *Shut Down...*, *Lock Screen* and
  *Log Out \<user\>...* run `noctalia msg settings-open` / `noctalia msg session
  ...` on a single click (no confirmation step). Its
  *About This PC*:
  `user@hostname`, OS, kernel, CPU, memory and uptime, read from `/proc` and
  `/etc/os-release`, plus the GPU from `lspci` (shows `-` without it).
- Click the **application name** to open the app menu: *About \<app\>* (opens
  an info view with the app id, menu source and window state) and
  *Quit \<app\>* — which
  activates the application's own Quit item when it exports one, and
  otherwise closes every window of the app. A menu the app names after
  itself (or a GTK app menu) is not repeated in the bar; its items appear
  in this menu under *About*.
- Every focused app gets a **Window** menu, like on macOS: *Minimize*,
  *Maximize* and *Fullscreen* (live checkmarks; choose a checked one again to
  restore the window) go on top of the app's own Window menu, or a new one
  is added before *Help*. The app's own copies in other menus are removed.
- On a workspace with no visible window (empty, or every window minimized)
  the name reads **Finder**. On Umbriel this is read from its workspace
  IPC, so opening a shell panel keeps the app behind it; elsewhere it
  follows window activation; its
  menu holds *New Finder Window* (`xdg-open ~`, the default file manager),
  *Preferences...* (`noctalia msg settings-open`) and *Empty Trash...*,
  which opens the Trash folder in the file manager to empty it there.
  Decorative *File*, *Edit*, *View*, *Window* and *Help* menus follow it;
  their items are shown disabled.
- Popup rows get an icon matched from their label's words (*New Tab*,
  *Save*, *Quit*, ...; table in `entries/icons.luau`); a checkmark takes its
  place when the item is toggled on.
- Inside the popup: `Up`/`Down` move the selection, `Right` enters a submenu,
  `Left` goes back, `Return` activates. Clicks work too; there is no back
  row, so leave a submenu with `Left` or by reopening the menu from the bar.
- Menu labels that do not fit the bar's width budget stay reachable under the
  » button, which opens the popup with the overflowed menus listed.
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
| `shortcut_menus` | `bool` | `true` | Curated menus for apps that export none; clicks activate GTK actions or send keystrokes (`wtype`). |
| `fallback_menus` | `bool` | `true` | Window and session actions for apps with no menu at all. |
| `available_menus_only` | `bool` | `false` | Hide items that are disabled right now, and menus left with none (e.g. a Help menu whose items are all unavailable). The empty-desktop Finder menus always show. |
| `highlight_color` | `select` | `primary` | Theme color for the app name in the bar and the popup's hovered or selected row: `primary`, `secondary` or `tertiary`. |
| `highlight_style` | `select` | `tint` | `tint` shades the popup's highlighted row faintly; `solid` fills it with the color and switches the text on it to the matching `on_` color. Bar pills tint on hover only. |
| `logo_icon` | `glyph` (widget) | `brand-apple-filled` | *Glyph*: icon before the app name that opens *About This PC*; empty (with no custom image) hides it. |
| `logo_image` | `file` (widget) | `""` | *Custom Image*: picture used instead of the glyph; empty uses the glyph. |
| `logo_image_colorize` | `bool` (widget) | `false` | *Colorize Custom Image*: tint the custom image with the foreground icon color so it follows the theme. |
| `icon_scale` | `double` (widget) | `1.0` | *Icon Scale*: logo glyph or custom image size relative to the default glyph size (0.1 to 2.0, step 0.1). |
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
  activation may run `wtype`; Maximize and Fullscreen run `umbriel msg` on
  Umbriel; fallback Session items run `noctalia msg session <action>`.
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
