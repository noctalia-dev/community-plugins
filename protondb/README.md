# ProtonDB

Search the Steam store and check how a game runs on Linux without leaving
Noctalia. Pick a game to read its ProtonDB compatibility rating and community
reports, sorted by platform.

## Screenshots

| Rating summary | Community reports |
| --- | --- |
| ![ProtonDB rating summary for Elden Ring](screenshots/panel-summary.png) | ![Community reports for Elden Ring](screenshots/panel-reports.png) |

## Plugin

- **Id:** `foxtr0/protondb`
- **Entries:** Bar widget: `widget`; panel: `panel`
- [x] New plugin
- [ ] Update to an existing plugin (version bumped in `plugin.toml`)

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
report count
and playtime, their verdict, Proton version, operating system, GPU and RAM, and
when they posted it, followed by any verdict notes, per-topic comments, launch
options or a tweak indicator. Reporter avatars are not shown or downloaded.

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

Ran `noctalia plugins lint` and the pinned community policy validator; both passed. The installed shell CLI reports Noctalia v5.8.0.

- [x] Tested on Niri
- [ ] Tested on Hyprland
- [ ] Tested on Sway
- [ ] Tested on another compositor:
- **Noctalia version tested against:** v5.8.0 (CLI/manifest lint only)
- **Plugin API level:** 61

## Checklist

Manifest descriptions and all README prose must be English; no translated sections or localized README copies.

- [x] The directory name matches the part of `id` after the `/` in `plugin.toml` exactly.
- [x] It ships `plugin.toml`, `README.md`, `thumbnail.webp`, and `translations/en.json`.
- [x] `README.md` follows the [README template](https://github.com/noctalia-dev/community-plugins/blob/main/README_TEMPLATE.md), documents every entry id and dependency, and includes exact panel IPC commands and launcher prefixes where applicable.
- [x] `thumbnail.webp` is present and relevant; for a new plugin I created it with the [thumbnail generator](https://assets.noctalia.dev/plugins/thumbnail-generator.html), and for an update I regenerated it with the generator if the visual identity or user-facing appearance changed.
- [x] `version` follows semver and is bumped in this PR; `plugin_api` is the oldest API level this plugin requires.
- [x] Every non-English translation in this PR uses a locale supported by Noctalia core, and I can read, write, and understand that language well enough to review and maintain it (no unreviewed machine/LLM translations).
- [x] I did not edit `catalog.toml`; CI generates it.
- [x] This PR touches exactly one plugin directory.
