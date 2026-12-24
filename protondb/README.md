# ProtonDB

Search the Steam store and check how a game runs on Linux without leaving
Noctalia. Pick a game to read its ProtonDB compatibility rating and community
reports, sorted by platform.

## Screenshots

| Search results | Rating summary | Community reports |
| --- | --- | --- |
| ![Steam search results in ProtonDB](screenshots/search-results.png) | ![ProtonDB rating summary for Elden Ring](screenshots/panel-summary.png) | ![Community reports for Elden Ring](screenshots/panel-reports.png) |

## Plugin

- **Id:** `foxtr0/protondb`
- **Entries:** Bar widget: `widget`; panel: `panel`
- **Type:** New plugin

## Requirements

- Network access to `store.steampowered.com` and `www.protondb.com` (no account
  or API key is needed).
- No extra packages or external commands are required.

## Usage

Add the **ProtonDB** bar widget to a bar in Settings → Bar and click its gamepad
icon to open or close the panel (tooltip: "Open ProtonDB"). You can also toggle
the panel from the shell or a keybinding:

```sh
noctalia msg panel-toggle foxtr0/protondb:panel
```

The panel can open with a starting search or straight to a Steam App ID:

```sh
noctalia msg panel-open foxtr0/protondb:panel "elden ring"
noctalia msg panel-open foxtr0/protondb:panel 1245620
```

### Search

Type at least two characters of a game name. Steam store matches appear as you
type, each with its thumbnail, title and Steam App ID. Searching waits about
260 ms after the last keystroke; press Enter or the search button to search
immediately.
The number of matches is set by `max_results`. If a thumbnail cannot be
downloaded, the row shows a gamepad icon instead. Click a result to open it.

### Rating and reports

Selecting a game loads its ProtonDB summary: the tier ring and compatibility
score (0–100%), best reported tier, trending tier, number of reports and
confidence. The panel scrolls to the community reports section; scroll up to see
the full tier ring. In the header:

- **Back** returns to the search results.
- **Refresh** requests the rating and reports again from ProtonDB.
- **Copy App ID** copies the game's Steam App ID to the clipboard.
- **Close** (or Escape) dismisses the panel.

Below the summary, **Community reports** has four tabs: **ALL**, **PC**,
**STEAM DECK** and **CHROMEOS**. Each card shows the reporter's Steam name,
report count and playtime, their verdict, Proton version, operating system, GPU
and RAM, and when they posted it, followed by any verdict notes, per-topic
comments, launch options or a tweak indicator. Reporter avatars are not shown or
downloaded.

Reports appear ten at a time with a `Reports 1–10 of …` counter. **Show more
reports** reveals the next ten and, when needed, fetches the next page from
ProtonDB. Loaded tab pages are kept in memory until you open another game, press
**Refresh**, or reload the plugin. Switching tabs keeps what is already loaded,
and a platform with no reports shows a "No reports here yet" message.

When opened with an App ID instead of a search, the panel opens that game
directly. Its title reads `Steam App <id>` because only the ProtonDB rating is
requested, not the Steam store entry.

## Settings

| Setting | Type | Default | Description |
| --- | --- | --- | --- |
| `max_results` | `int` | `12` | Maximum number of Steam search matches to list per search (5–25). Higher values show more rows and download more thumbnails. |

## Testing

Verified on Niri with Noctalia v5.8.0 (plugin API 61):

- Searched the Steam store, opened a result and checked the rating summary and
  community reports across all four tabs.
- Loaded more reports, switched tabs, refreshed, went back to the results, and
  tested opening the panel by App ID.
- Ran `noctalia plugins lint` on the plugin and the pinned community policy
  validator; both passed with no errors or warnings.
