# KineticWE Keyboard Layouts

A bar widget that shows the current keyboard layout under
[KineticWE](https://github.com/notethene/KineticWE) and cycles layouts on
click. It replaces the built-in `keyboard_layout` widget on KineticWE: the
built-in widget has no KWin backend (it only supports Hyprland, Niri, Sway,
Mango and Umbriel), so its click action failed silently with "this
compositor has no keyboard layout backend". This plugin talks to
KineticWE's own `/Layouts` DBus interface instead, so the indicator stays in
sync with layout keybinds and with the layouts configured in kineticwe.kwe.

## Plugin

| Field | Value |
| --- | --- |
| ID | `nicoleo13/kineticwe-keyboard-layouts` |
| Entries | Bar widget: `widget`; service: `bridge` |

## Requirements

- **KineticWE** (KWin-based) exposing the `/Layouts` DBus interface
  (`org.kde.KeyboardLayouts`). Without it the widget shows an error tooltip
  and KineticWE must be rebuilt.
- **`qdbus-qt6`** (falls back to `qdbus6` / `qdbus`) on `PATH` — used to
  query the layout list and current index, and to switch layouts.
- **`dbus-monitor`** on `PATH` — used to subscribe to layout-change signals.

## Usage

Add the widget from **Settings → Bar**, choose a section, and pick
**KineticWE Keyboard Layouts** from the widget list. Remove the built-in
`keyboard_layout` widget if you had it, since it cannot cycle layouts on
KineticWE.

The bar shows the keyboard glyph and the active layout's short code (for
example `US` or `LAT`, honoring KineticWE's `[Layout] DisplayNames`):

- **Left-click** — switch to the next keyboard layout.
- **Right-click** — switch to the previous keyboard layout.

The label follows the active layout immediately, including when you cycle
with the compositor keybind (Meta+Alt+K by default) instead of clicking.

## Settings

| Setting | Type | Default | Description |
| --- | --- | --- | --- |
| `show_glyph` | `bool` | `true` | Show the keyboard glyph next to the layout label. |
| `glyph` | `glyph` | `"keyboard"` | Bar glyph shown next to the layout label. |
| `show_label` | `bool` | `true` | Show the layout text label next to the glyph. |
| `display` | `select` | `"short"` | `"short"` shows the compact layout code; `"full"` shows the full layout name. |
| `hide_when_single_layout` | `bool` | `false` | Hide the widget unless more than one keyboard layout is configured. |

## IPC

```sh
noctalia msg plugin nicoleo13/kineticwe-keyboard-layouts:widget all cycle
noctalia msg plugin nicoleo13/kineticwe-keyboard-layouts:widget all previous
```

`cycle` switches to the next layout and `previous` to the previous one,
exactly like left-click and right-click on the widget.

## Notes

**Processes.** The plugin shells out to two KDE tools, nothing else:

- `qdbus-qt6 org.kde.KWin /Layouts org.kde.KeyboardLayouts.getLayout` — on
  load and whenever a signal fires, plus a 5-second self-heal poll.
- `qdbus-qt6 --literal org.kde.KWin /Layouts org.kde.KeyboardLayouts.getLayoutsList`
  — on the same cadence; `--literal` is required to print the `a(sss)` reply.
- `qdbus-qt6 org.kde.KWin /Layouts org.kde.KeyboardLayouts.switchToNextLayout`
  / `switchToPreviousLayout` — only when the widget is clicked or the IPC
  action above is invoked.
- `dbus-monitor --session "type='signal',interface='org.kde.KeyboardLayouts'"`
  — a single long-lived stream (`layoutChanged` / `layoutListChanged`) that
  triggers the re-queries above; updates feel instant while the 5-second
  poll doubles as a self-heal if the stream dies.

**No network access. No filesystem reads or writes.** All state lives in
the plugin's in-memory state channel (`noctalia.state`) and is re-queried
from the compositor; nothing is written to disk.

**Compositor support.** KWin / KineticWE only — the `/Layouts` DBus
interface is KWin-specific, so the widget shows a placeholder under any
other compositor. The built-in widget's `peek`, `glyph_position` and
`custom_image` options are not replicated: the plugin API renders the bar
row as glyph-then-label, which matches the built-in defaults.

**Why not fix the built-in widget?** That is the right long-term place —
the shell needs a KWin keyboard backend alongside its Hyprland, Niri,
Sway, Mango and Umbriel ones. This plugin exists so KineticWE users have a
working widget today.
