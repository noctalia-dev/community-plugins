# Browser Tabs

![Browser Tabs thumbnail](thumbnail.webp)

Got twenty tabs open across Chromium and Firefox and can't find the one you
need? Open the Noctalia launcher, type a few letters of its title or URL, and
jump straight to it — no more clicking through windows or Alt-Tabbing blind.
Searches every running browser at once (Chromium, Firefox, Brave, Zen, and
others), so it doesn't matter which one the tab is actually in. A second
provider searches your Chromium bookmarks the same way and opens a match in a
new tab.

## Plugin

| Field | Value |
| --- | --- |
| ID | `fennstef/browser-tabs` |
| Entries | Launcher providers: `browser-tabs`, `browser-bookmarks` |
| Launcher Prefixes | `/bt` (tabs), `/bb` (bookmarks) |

## Requirements

Install [`tabctl`](https://github.com/slastra/tabctl) and its mediator
(`tabctl-mediator`), and the tabctl browser extension in each browser you want
to search. After installing, run `tabctl install` once to register the native
messaging manifests, then confirm each browser is connected with
`tabctl status`. `/bb` has no extra requirements beyond `tabctl` (used only to
open a bookmark in a new tab, not to discover bookmarks).

## Usage

Open the Noctalia launcher and type `/bt <query>` to search open tabs by title
and URL across every running, tabctl-connected browser. Selecting a result
activates that tab in its browser and, on niri, Hyprland, or sway, switches to
the workspace containing that browser's window.

Type `/bb <query>` to search your Chromium bookmarks by title and URL.
Selecting a result opens it in a new tab via `tabctl open` — it never reuses
an already-open tab, even if that URL is currently open elsewhere.

## Notes

- Tab data comes from `tabctl list --format json`, re-run on every keystroke
  (debounced 150ms); activating a result runs `tabctl activate <id>`.
- Bookmark data is read directly from Chromium's
  `~/.config/chromium/Default/Bookmarks` file (JSON) — no `tabctl` round trip
  needed for discovery, since `tabctl` has no bookmark support. Only
  Chromium's default profile is read; other profiles or Chromium-based
  browsers (Brave, Vivaldi, Edge, ...) with a different profile path aren't
  searched. Firefox bookmarks aren't read either (different storage format).
- Result favicons are fetched from Google's public favicon service
  (`https://www.google.com/s2/favicons`) by domain and cached in the plugin's
  data directory (shared between both providers); browsers without a matching
  cached favicon fall back to a generic glyph.
- Workspace-follow on tab activation is best-effort: it currently only runs on
  niri, Hyprland, and sway (detected via `NIRI_SOCKET`,
  `HYPRLAND_INSTANCE_SIGNATURE`, `SWAYSOCK`). On other compositors, the tab
  still activates inside its browser via tabctl, but the workspace does not
  switch automatically. Bookmark activation always opens a new tab, so this
  doesn't apply to `/bb`.
