# Claude Code Usage

Watch your Claude Code subscription burn down without leaving the bar: rate-limit
windows, token consumption, estimated cost, daily activity and a per-model breakdown,
refreshed in the background and mirrored into a bar pill, a click panel and a desktop
tile. Ported from the original [Dank Material Shell plugin](https://github.com/titeya/dms-claudecode)
by Nicolas Bellamy.

It reads the usage Anthropic already reports for your own account, using the credentials
Claude Code holds, so it covers the real subscription rate windows — the 5-hour
session, the plan-wide week, and the model-scoped week a plan carries when it has one
— rather than counting local tokens and guessing. There is no companion CLI to install and
no second config file to keep in sync: enable the plugin and the numbers are there.

Past the quota percentage it carries what a percentage alone leaves out — token counts
for today, this week and this month, their estimated cost in USD or EUR at live model
prices, a Monday-to-Sunday activity chart, a per-model breakdown for the week, all-time
session and message totals, and a selector for switching between profiles. The bar
pill, the panel and the desktop tile all read one shared fetch, so putting up all three
costs one process.

## Plugin

| Field | Value |
| --- | --- |
| ID | `jrohland/claudecode` |
| Entries | Bar widget: `pill`; panel: `popout`; desktop widget: `panel`; service: `service` |

The `service` entry is headless and owns the single fetch loop; `pill`, `popout` and
`panel` are thin clients that watch the state it publishes. Entry ids are unique across
entry types, which is why the click panel is `popout` while the desktop tile keeps the
older id `panel`.

## Requirements

- A Noctalia build at plugin API level 43 or newer.
- A Claude Code subscription sign-in in the directory for each account.
- `jq` and `curl` on `PATH`. The service checks for both and reports a status instead of
  running when either is missing.
- `bash`, plus the usual base userland that `get-claude-usage` calls: `awk`, `grep`,
  `date`, `cut`, `tr`, `wc`, `cat`, `head`, `find`, `xargs`, `basename`, `mktemp`,
  `mkdir`, `mv`, `rm`, `seq`, `sort`, `dirname`, `realpath`, `sha256sum` and `chmod`.
  These ship with coreutils, findutils and gawk on every supported distribution.

## Usage

Add the **Claude Code Usage** widget to a bar from the Add-widget picker. The pill shows
the chosen rate window as `NN%`, colored by pacing: neutral when you are on or under
pace, warning when over pace, error when over quota, with an `↑` cue when you are off
track. Hover it for a summary: the plan, then one row per rate window with how much is
gone, how long is left and the clock time it comes back, then today's and this week's
tokens with their cost.

- **Left-click** the pill opens the usage panel.
- **Right-click** forces a refresh.

Choose **Quota track** to show allowance remaining on a horizontal track, or
**Quota ring** to show it in a circle. The fill falls from 100% to 0%
as you use your allowance. A marker on the track or a thin bar under the ring
shows the fraction of the window still left before reset. Amber marks
ahead-of-pace usage or a high warning from Claude. Red marks an exhausted allowance
or a critical warning from Claude, even with percentages hidden. Hover to see the
countdown and reset time.

With the **Both** metric, the track stacks the 5-hour window above the weekly
window. The ring draws the 5-hour window and can show both percentages beside it.
With **7-day window** or **Both** selected, enter a **Weekly model** name as shown
in the panel (for example, `Fable`) to use that weekly limit. Leave it blank for the
plan-wide limit. The bar shows at most two windows and goes unavailable if Claude
stops reporting the selected model limit. The click panel still lists all windows.

Turn off **Show profile name**, **Show percentages**, **Show time left**, and
**Show pace** for a graphics-only pill.
Keep the profile name visible to tell pinned accounts apart on the bar.

Choose **Usage ring** for a ring that fills as you use the allowance. Saved
**Ring + percentage** widgets use this style with percentages shown by default.
Saved **Ring only** widgets keep their original display. Noctalia may show the
saved style as unknown in the settings editor. Select **Usage ring** and turn off
**Show percentages** to keep the ring-only look with the current settings.

Ring size and thickness appear for both ring styles. The fallback color
controls appear for **Usage ring**.
Noctalia's **Show glyph** control under **Content** can hide the icon in the
**Glyph** style for a text-only pill.

**Show time left** adds the reset countdown (for example, `3h 20m`). **Show pace**
adds the difference in percentage points (`↓16` is sixteen points under pace and
`↑16` is sixteen over). Both switches follow the selected window. With the **Both**
metric, they follow the 5-hour window when available and the weekly window
otherwise. With pace showing, the glyph and ring styles use the number in place
of the usual `↑` warning cue.

If you set **Bar extras** in an older version, turn on the corresponding switches
once per widget. In TOML, replace `pill_extras = "countdown"` with
`show_time_left = true`, `pill_extras = "pace"` with `show_pace = true`, and
`pill_extras = "both"` with both settings. Both switches default to off.

You can rebind either button in the bar's gesture settings. The built-in left-click
handler opens the panel for the profile pinned to that pill.

If an upgraded widget opens the **All** view, check its left-click action.
A saved `panel-toggle jrohland/claudecode:popout` action opens the general panel.
Remove that action or set `left = "none"` under `[widget.<name>.actions]` to let
the widget's built-in handler open its pinned profile.

The panel header names the plan the account is on in words — "Claude Team 5x", rebuilt
from the machine tokens the credentials file actually stores (`team`,
`default_claude_max_5x`). The same name heads the tooltip. Consumer Max plans use their
current names: a `max` account on the `_5x` tier reads "Claude Max" and on the `_20x`
tier "Claude Ultra", even though the credentials file still stores the old tokens.

The panel opens attached under the pill. It shows a card for every rate window the
plan reports, each with the countdown and local reset time. Open it from
**Quota track** or **Quota ring** and every card shows the allowance remaining in
that style. A marker on the track or a thin bar beside the ring shows time until
reset. Older Noctalia versions without the native ring use quota tracks in the
panel. The panel also shows token consumption and estimated cost for today,
this week and this month, a daily activity chart with totals on hover,
a weekly per-model breakdown, and all-time
session and message stats. The profile selector includes configured profiles and
CCS instances found in `~/.ccs/instances/*`. A panel opened from a pinned widget
stays on that widget's account. Refresh, settings and close buttons sit in its
header.

Open or close the original usage view from a terminal with:

```sh
noctalia msg panel-toggle jrohland/claudecode:popout
```

Force a refresh without touching the bar:

```sh
noctalia msg plugin jrohland/claudecode:service all refresh
```

For an always-visible copy, add the desktop widget from the desktop-widget editor
(`noctalia msg desktop-widgets-edit`). It lays out the same panel; being a desktop
surface it takes no hover, so the daily chart has no per-bar detail and the profile
selector is a cycle button rather than a dropdown.

### Two accounts on one bar

1. Sign in to each account with Claude Code. For a second account in
   `~/.claude-tersel`, run `CLAUDE_CONFIG_DIR="$HOME/.claude-tersel" claude auth login`.
   Keep both sign-ins in their own directories.
2. Under **Settings → Plugins → Claude Code Usage**, add `tersel` with value
   `~/.claude-tersel` to **Profile directories**.
3. Add two **Claude Code Usage** widgets to the same bar. Set **Profile** to `default`
   on the first widget and `tersel` on the second. Hover a widget to see which profile
   it is showing.

In `config.toml`, define two named widget instances and add their names to the section
of your bar where you want them.

```toml
[bar.main]
center = ["claude-personal", "claude-tersel"]

[plugin_settings."jrohland/claudecode".profile_dirs]
tersel = "~/.claude-tersel"

[widget.claude-personal]
type = "jrohland/claudecode:pill"
profile = "default"

[widget.claude-tersel]
type = "jrohland/claudecode:pill"
profile = "tersel"
```

Profile names are case-sensitive and start with a letter or digit. They can also contain
`-`, `_` and `.`. Use an absolute directory path or one starting with `~/`. The names
`default` and `all` are reserved. A configured name takes precedence over a CCS instance
with the same name. To pin a CCS account to the bar, add its config directory to
**Profile directories** as well.

An empty **Profile** keeps the original bar view, with the default account's quota and
aggregate token statistics. A named profile shows its own quota and token statistics.
On refresh, a missing directory, missing sign-in or failed quota lookup shows
**Unavailable** for that profile. Both widgets share the same service and refresh interval.

## Settings

Plugin-wide settings live under Settings → Plugins; the rest are per-entry and appear
with the widget.

| Setting | Type | Default | Description |
| --- | --- | --- | --- |
| `refresh_interval` | `int` | `2` | Minutes between background fetches (2–15). |
| `currency` | `select` | `auto` | Cost display: `auto` follows the locale, or force `usd` / `eur`. |
| `profile_dirs` | `string_map` | Empty | Map profile names to Claude Code config directories. |
| `profile` | `string` | Empty | Bar widget profile. Use a name from `profile_dirs` or `default`. |
| `pill_metric` | `select` | `five_hour` | Which window the pill reports: `five_hour`, `seven_day`, or `both`. On an account with no 5-hour window (verified Ultra), `five_hour` and `both` show the weekly window instead. |
| `pill_weekly_model` | `string` | Empty | Model name for the weekly slot in `seven_day` or `both`. Leave empty for the plan-wide week. |
| `pill_style` | `select` | `glyph_text` | Glyph (`glyph_text`), Usage ring (`ring_text`), Quota track (`quota_track`) or Quota ring (`remaining_ring`). |
| `show_percentage` | `bool` | `true` | Show percentages on the pill. |
| `show_profile_name` | `bool` | `false` | Show the profile name on the pill. |
| `show_time_left` | `bool` | `false` | Show the reset countdown on the pill. |
| `show_pace` | `bool` | `false` | Show the difference in percentage points against pace. |
| `ring_size` | `int` | `16` | Ring diameter in pixels (10–28). Keep it under the bar height or it clips. |
| `ring_thickness` | `int` | `3` | Ring stroke width in pixels (1–6). |
| `ring_color` | `color` | `#89B4FA` | Ring progress color, used only when a palette role does not resolve. |
| `ring_track_color` | `color` | `#585B70` | Ring background color, same fallback. |
| `accent` | `color` | `primary` | Desktop widget accent. |

### Rate windows

The windows come from the API's own list rather than a fixed pair, so a plan gets
exactly the cards it is actually metered on: `Session (5h)`, `Weekly (7d)`, and on plans
that scope a week to one model, that model's own row — `Fable (7d)`. A window Anthropic
adds later appears on its own with no change here.

The bar and panel combine the local pace estimate with the `severity` field that
Claude sometimes reports on a rate window. A `high` or `critical` warning can raise
the color even when local pace is under the limit. The percentage still comes from
reported usage.

## How it differs from the DMS version

- Quota ring uses Noctalia's native ring and a separate reset bar. The bar falls
  back to an SVG with a reset marker on versions without the native ring.
- An SVG needs literal hex, so `ring.luau` resolves each palette role with
  `noctalia.getColor` against the active theme, whatever its source.
- The desktop widget uses linear progress bars (`ui.progress`).
- The panel is a fixed 380×640 and scrolls; the DMS popout auto-sizes.

## Token counting

Token counts and costs come from the session transcripts in each profile's `projects` directory, over
files modified in the last 31 days. Claude Code writes one API response as several
transcript lines sharing a message id; each is counted once. Before 1.1.0 every line was
summed, so week and month totals and costs read about twice as high as they were.

## Architecture

- `get-claude-usage` — the data engine, a Bash script. The plugin runs it with `--json`;
  its default command-line output uses `KEY=value`.
- `service.luau` — headless service: runs the script on the configured interval and
  publishes the parsed result as `usage` and `status`.
- `shared.luau` — formatters, countdown math, pacing model and profile projection,
  required by the three UI entries so they cannot drift on how a number reads.
- `widget.luau` — the bar pill.
- `ring.luau` — the pill's circular-progress SVG.
- `panel.luau` — the click panel.
- `desktop.luau` — the desktop tile.

## Notes

What this plugin touches, so nothing is a surprise:

- **Reads** `.credentials.json` in the default, CCS and configured directories for the
  OAuth token that authorizes the usage query. The token is sent only to Anthropic.
- **Network**: the Anthropic usage API for your account's rate windows; LiteLLM's public
  model-price table to cost the tokens; Frankfurter (ECB rates) for USD to EUR. All over
  HTTPS, on the refresh interval.
- **Spawns** `get-claude-usage` through `bash`.
- **Writes** the ring styles' small SVG images in the plugin data directory. Each
  account and window has its own image path.
- **Writes** small caches next to Claude Code's own files: `~/.claude/pricing-cache.json`
  (refreshed daily), `~/.claude/usage-cache*.json` (the last usage response), and
  `~/.claude/usage-cache*-refresh.json` (a remembered refresh failure). When the access
  token has expired it also updates the profile's own `.credentials.json` in place.
  Configured profiles' usage responses and refresh backoff live under
  `${XDG_CACHE_HOME:-~/.cache}/noctalia-claudecode/usage/`, keyed by directory.
- **Caches** the rows it extracts from each profile's `projects/**/*.jsonl` under
  `${XDG_CACHE_HOME:-~/.cache}/noctalia-claudecode/`, so a refresh re-reads only the
  session files that changed. Deleting that directory is safe; the next run rebuilds it.

Localized in English. Translations for other locales are welcome through
[Noctalia Translate](https://i18n.noctalia.dev).

## Development

Point a `path` source at a checkout; Luau edits hot-reload on save, manifest changes need
a config reload.

```sh
git clone https://github.com/noctalia-dev/community-plugins ~/dev/community-plugins
noctalia msg plugins source add claudecode-dev path ~/dev/community-plugins
noctalia msg plugins enable jrohland/claudecode
```

Run the data-engine tests with `bash tests/test-get-claude-usage.sh`. They mock `curl`,
so they need no network and no credentials.
Run `bash tests/test-widget.sh` with the Luau CLI installed to test the widget's
model selection, warnings, and sign-out transition with a mocked Noctalia runtime.

## AI assistance

This plugin was built with AI assistance, and not in a small way: the port from Dank
Material Shell and everything since — the rate-window handling, the generated bar ring,
the two panels, the Bash data engine — were written with Claude Code. The author
directed the work and verified it by running it: every surface exercised on a live
shell, every setting toggled, the data engine's suite run. The author has not read all
~3,400 lines line by line, and would rather say so than imply an audit that did not
happen.

It is written to be read. Plain Luau and Bash, nothing minified, obfuscated or
machine-emitted; a comment on every non-obvious decision saying why it is that way
rather than what it does; and a mocked suite over the data engine's parsing that
needs no network and no credentials to run. If a reviewer finds a line whose purpose is
not clear from the code and its comment, that is worth an issue.

## License

[MIT](LICENSE)
