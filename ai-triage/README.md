# AI Triage

[Noctalia 5.4 integration and limits](docs/noctalia-5.4.md).

AI Triage is an intelligent AI quota monitoring, smart routing, and rolling session triage plugin for the Noctalia Wayland shell.

Using [ai-usagebar](https://github.com/akitaonrails/ai-usagebar) by default, AI Triage elevates quota numbers into actionable routing decisions, real-time pace analysis, and automated session priming. An optional [Shuvquota](https://github.com/shuv1337/shuvquota) backend reads the shared local collector API.

**Version 1.14.1 supports the 39-provider ai-usagebar 1.62 catalogue.**
BF16 and OpenKodo are now selectable with translated labels, glyphs, dashboard
links, and API-key diagnostics. BF16 displays its available USD balance in the
bar and tooltip, while OpenKodo feeds its 5-hour and weekly plan windows into
the standard quota layout.
[Compatibility notes](docs/ai_usagebar_compatibility.md#ai-usagebar-162-bf16-and-openkodo).

**Version 1.14.0 supports the 37-provider ai-usagebar 1.59 catalogue.**
Use **Hide Antigravity third-party models** to hide the shared non-Gemini quota
from the bar, panel, and reset schedule. Existing preferences and pinned
third-party widgets follow the renamed quota. Venice is now selectable and
shows its USD balance in the bar and tooltip.
[Compatibility notes](docs/ai_usagebar_compatibility.md#ai-usagebar-159-and-antigravity).

**Version 1.13.1 recovers Antigravity quota when ai-usagebar cannot read it.**
The default account can use recent Herdr telemetry or structured output from the
local Antigravity CLI, including during ai-usagebar's cooldown after a failed read.
See the [incident and recovery checks](docs/ai_usagebar_compatibility.md#antigravity-quota-recovery-in-1131).

**Version 1.13.0 fixes Start 5h for Antigravity.**
The helper looks up the current `agy` model catalog at click time and selects an
available model from the quota group for the Gemini or Claude & GPT OSS button.

**Version 1.12.1 fixes Claude's bar reading when Fable is exhausted.**
The capsule, automatic provider selection and weekly gauge use Claude's shared
quotas. A full Fable limit remains in the optional Fable detail and no longer
replaces the main reading with 100%. Overall weekly selection also stays correct
when collectors reorder metrics; missing overall usage remains unreported.
See the [cause, fix and regression coverage](docs/ai_usagebar_compatibility.md#claude-account-quota-selection-in-1121).

**Version 1.12.0 adds an experimental Shuvquota backend.**
Select **Quota source → Shuvquota (experimental)** and set the local collector
URL, normally `http://127.0.0.1:4789`. Codex, Claude/Fable, and Antigravity's
Gemini/Claude-GPT pools are normalized into the existing triage engine. The
default remains AIUsageBar. Reports, reset histories and calibration are isolated
by collector; failed reads never switch sources automatically. Fractional quota
readings retain their precision in calculations and display rounded percentages.
See [setup, supported data, limitations and checks](docs/shuvquota.md).

**Version 1.11.0 fixes panels frozen after exceeding Noctalia's CPU budget.**
Closed panels no longer rebuild on data notifications. While open, changes are
coalesced until the next tick; unchanged countdowns refresh every 30 seconds.
Routing scores are computed once per item, and date/availability calculations
are shared within each render. Reopening reads the latest shared report.
Ordinary rendering failures retain the previous view and retry on the next tick.
An independent heartbeat check logs a stalled open panel and adds a warning to
the bar tooltip, even if quota polling is still healthy.
See the [incident, recovery and regression evidence](docs/ai_usagebar_compatibility.md#panel-cpu-budget-freeze-and-recovery-in-1110).

**Version 1.10.0 adds optional Fable consumption details.**
Enable **Show Fable usage** in plugin settings to add a Fable row immediately
after Claude in both panel columns, plus its readings in Claude's bar tooltip.
The five-hour reading is marked **Shared 5h / Shared with Claude** when the CLI
only reports an account-wide session. The weekly card shows the reported Fable
limit, which still draws from Claude's overall weekly allowance. The option is
off by default and adds no independent provider ranking, calibration, kickstart
action or reset-credit recommendation. Missing Fable data is not invented.

**Version 1.9.0 makes reset-credit scope visible.**
Reset cards identify model-specific offers such as **Fable reset**, with
`Weekly: this model only · 5h: all models` for Claude accounts with a session limit.
The card names the model once; its description and advice avoid repeating it.
General resets have no additional type labels; complete source titles remain in
tooltips, including unrecognized offers. Fast-track and claim badges also name
the model. Scope is inferred from explicit reset/model wording in the CLI's title, including legacy reports and
model names supplied by quota metrics. Pacing and refill estimates still use the
overall weekly quota, and model-specific advice explicitly identifies that limit.
This release changes presentation, not the credit valuation or claim threshold.
See the [scope behavior, limits and validation](docs/ai_usagebar_compatibility.md#model-specific-reset-labels-in-190).
See [Claude's reset documentation](https://support.claude.com/en/articles/17007452-what-is-a-limit-reset)
for the distinction between restoring Fable usage and restoring all weekly usage.

**Version 1.8.5 adds Headless Browser Shielding and Graduated 72h Harvesting.**
- **Headless background query isolation**: Runs `ai-usagebar usage --json` and local `agy` quota queries with browser launch interceptors in `bin/headless/`. This prevents background queries from opening an interactive OAuth sign-in window.
- **Two-stage weekly sprint with gearing-aware harvesting (up to 72h)**: Replaces the binary 24h sprint with a continuous two-stage urgency curve. High-gearing models (e.g. Gemini with $K_m = 8$) begin graduating harvest urgency up to 72 hours (3 days) before weekly reset with relaxed pace smoothing (up to 12% over-pace tolerance), preventing cognitive and token bottlenecks. Low-gearing models ($K_m \le 3.5$) maintain protected 48h windows to safeguard early-week capacity.
- **Cold boot settling grace period**: Introduces a 20-second startup grace period after desktop login before background CLI queries are dispatched, giving NetworkManager, Wi-Fi, and Secret Service/keyrings ample time to initialize while serving immediate UI metrics from the persistent disk cache.
See the [compatibility audit](docs/ai_usagebar_compatibility.md#headless-background-query-isolation-and-browser-suppression-in-185) and [mathematical model](docs/mathematical_model.md#124-dynamic-urgency-additives).

**Version 1.8.4 adds Fast Boot resilience and persistent report caching.**
- **Instant startup via cached report**: Persists the last authoritative report in `last-report.json`, allowing the dashboard panel and bar capsules to populate immediately upon system startup without waiting for cold CLI network queries.
- **Fast Boot retry progression**: Automatically retries failed initial queries progressively (8s, 16s... up to 60s) when the desktop shell starts in parallel before network/DNS connectivity is established, avoiding multi-minute delays until the next periodic refresh.
- **Loading state**: Displays an informative loading indicator when polling without candidates instead of "No providers configured or reachable."
See the [Fast Boot audit](docs/ai_usagebar_compatibility.md#fast-boot-resilience-and-persistent-report-caching-in-184) and [Noctalia 5.4 integration](docs/noctalia-5.4.md#fast-boot-and-cold-start-report-persistence-in-184).

**Version 1.8.3 adds DeepRelay and validates ai-usagebar 1.47 compatibility.**
All 32 ai-usagebar 1.47 providers have translated selector labels, glyphs and
dashboard links. DeepRelay uses the existing quota-report contract; panel geometry
is unchanged. See the [compatibility audit](docs/ai_usagebar_compatibility.md#deeprelay-and-the-147-catalog-in-183).

**Version 1.8.2 auto-resolves bundled session priming via `noctalia.pluginDir()`.**
The rolling window kickstart feature (`[⚡ Start 5h]`) automatically executes the bundled
`bin/ai-kickstart` helper directly from the plugin's install directory, with fallback to
`~/.local/bin/ai-kickstart` or `PATH`. Fixes background IPC notification delivery across CLI targets.

**Version 1.8.1 adds Factory Droid to the provider selector.**
All 31 ai-usagebar 1.44 providers have translated selector labels, glyphs and
dashboard links. Droid uses the existing quota-report contract; panel geometry
is unchanged. See the [compatibility audit](docs/ai_usagebar_compatibility.md#factory-droid-and-the-144-catalog-in-181).

**Version 1.8.0 adapts to Noctalia 5.4 with calibrated panel geometry and Material 3 palettes.**
The triage panel adopts `height = "content"` with a calibrated 675px maximum height,
eliminating vertical empty space for typical 1–4 provider configurations while preserving
independent per-column scrolling for extended lists, alongside updated `surface_container`
and `outline_variant` token roles.

**Version 1.7.4 suppresses false early-renewal notices on idle rolling windows.**
Rolling 7-day quotas (such as OpenAI Codex) that wake up at 0% usage with an unanchored
deadline (`now + 7d`) are correctly identified as floating idle windows rather than
unexpected early renewals, preventing daily false-positive alert banners and tooltip
notices when starting fresh sessions without spent reset credits.

**Version 1.7.3 uses real credit deadlines and configurable daily availability.**
Reset-credit priority follows the actual expiry, remaining work to reach 95% and
estimated refill value, with a one-hour availability margin. The weekly reset
keeps its own horizon. Fast-track tooltips show needed and available time.
Sleep boundaries accept half-hour steps such as `8.5` for 08:30. Additional daily
unavailable time is spread across waking hours without inventing meal or break
times. Weekly forecasts and sustainable pacing use the configured availability;
exceptional use during off-hours still receives a limited two-hour awake burst.
See the [availability and credit-deadline audit](docs/ai_usagebar_compatibility.md#availability-and-reset-credit-deadlines-in-173)
for behavior, limits and regression coverage.

**Version 1.7.2 adds visible reset-change notices and permanent event logs.**
Unexpected weekly changes show their previous and current announced dates at the
bottom of Resets & Credits for 24 hours after detection. Each event is archived for later analysis, including
the existing saved history. Old countdowns show `~`; expired or missing dates show
`Check` / `Pending confirmation` until the provider confirms a new schedule.
The poller checks at the announced deadline. No extra settings are added.
See the [renewal behavior, limits and regression coverage](docs/ai_usagebar_compatibility.md#weekly-renewal-observations-and-change-notices-in-172).

Version 1.7.0 added actionable failure diagnostics. Provider cards and bar
tooltips explain failed reads and recommend the next action, including a copyable
Claude sign-in command. See the [diagnostic behavior and validation](docs/ai_usagebar_compatibility.md#failure-diagnostics-in-170).

## Plugin

| Field | Value |
| --- | --- |
| ID | `miguelfm/ai-triage` |
| Entries | Bar widget: `bar`; panel: `panel`; service: `poller` |

## Requirements

For the default backend, install `ai-usagebar` on `PATH`. The plugin runs it by name and has no separate
path setting. It ships as `ai-usagebar-bin` on the AUR, and as release
tarballs on the project's GitHub Releases page. Configure your providers once in
`~/.config/ai-usagebar/config.toml`; the CLI manages credentials and provider
connections.

Compatibility checked against **ai-usagebar 1.47.0**, using its version 1 JSON
contract. All 32 built-in providers are available in the capsule selector.
Factory Droid requires an existing official Droid CLI login on Linux and
`[droid] enabled = true` in the ai-usagebar config. Selecting its capsule does
not enable the provider or create a login.
The poller also requires coreutils `timeout`: quota reads may take up to three
minutes by default, allowing Antigravity's 90-second cold startup. Increase the
advanced query timeout for many accounts. See the [compatibility audit](docs/ai_usagebar_compatibility.md)
for coverage, limitations and repeatable checks.

Alternatively, configure the Shuvquota service and select it in plugin settings.
That mode uses Noctalia's native HTTP client and does not require `ai-usagebar`.
Collector-specific dependencies are checked at runtime; the manifest declares
only shared shell helpers. See the [Shuvquota guide](docs/shuvquota.md).

When the CLI is missing or provider dashboards are clicked, the panel opens URLs
with `xdg-open`. Install `xdg-open` alongside `ai-usagebar`.

> [!NOTE]
> With ai-usagebar selected, AI Triage can recover a failed or stale Antigravity
> reading for the default account. It checks recent Herdr status-line telemetry
> and can query `agy usage --json` (`agy -p /quota --output-format json` on older
> CLIs). The recovered report uses the local reading's timestamp and includes
> only available windows. Named accounts keep their collector readings.

The plugin requires Noctalia 5.4 or newer (plugin API 43) for the current color
roles and content-sized panel. The panel adapts its height automatically to content
up to 675 logical pixels, fitting standard multi-model setups without vertical scrollbars
or dead space; longer columns scroll independently if exceeding this ceiling.

For the interactive rolling session kickstart feature (`[⚡ Start 5h]`), the plugin bundles
`bin/ai-kickstart` and resolves it automatically via `noctalia.pluginDir()`, with fallback to
`~/.local/bin/ai-kickstart` or `PATH`. The helper triggers rolling sessions via provider-specific CLI tools:
- `claude` (Anthropic Claude Code CLI) for Claude
- `codex` (OpenAI Codex CLI) for Codex
- `agy` (Antigravity CLI) for Gemini and Claude & GPT OSS
Install the respective CLI on `PATH` for any backend provider you wish to prime.

## Features

- **Schedule-Aware Human Activity Model**: Optimizes quota pacing against real working hours ($H_{\text{active}}$) rather than calendar time. Automatically discounts sleep hours, weekend rest patterns, and meal pauses. Dynamically adapts when coding late-night or out-of-schedule with an active awake burst window ($T_{\text{burst}} = 2.0\text{h}$). Quotas expiring in off-hours or before morning wake-up receive critical urgency bonuses to prevent perishable token loss.
- **Model Quota Gearing Ratios ($K_m$)**: Couples weekly quotas with 5h session limits based on how many full sessions fit in a weekly quota ($K_m = L_{\text{weekly}} / L_{\text{session}}$). Differentiates low-gearing models (e.g. Claude & GPT OSS, $K \approx 2.5$, where 1 session burns ~40% of the week) which require strict weekly conservation early in the cycle, from moderate-gearing models (e.g. Codex, $K \approx 6.3$, where 1 full session burns ~15.9%) that need pacing across both session and weekly quotas.
- **Rounded Session Estimates**: The panel displays estimated sessions as whole numbers for every provider. Calculations and automatic calibration retain the underlying decimal precision.
- **Multi-Provider & Antigravity Model Separation**: Full independent tracking for all supported providers, including dedicated cards and individual triage scoring for Antigravity's **Gemini** (Gemini 2.5 Pro / Flash) and **Claude & GPT OSS** (Claude 3.7 Sonnet, GPT-OSS) tiers.
- **Antigravity Cloud Code reconciliation**: The poller checks local quota when the collector's Google API fallback omits Gemini's 5h window or reports an idle window. Active local readings can supply the actual utilization and reset time.
- **Mathematical Triage & Prioritization Engine**: Dynamically ranks providers using a continuous optimization model that balances 5-hour rolling session exhaustion against 7-day weekly pace. Implements a Graduated Multi-Stage Weekly Sprint (gearing-aware harvesting opening up to 72h / 3 days for high-throughput models like Gemini to eliminate human cognitive bottlenecks, with relaxed pace tolerance during pre-sprint, followed by critical sprint in the last 24 hours), couples 5h session rush urgency with weekly remaining horizon and quota headroom (damping session panic when an entire week remains with low consumption, while accelerating burn when weekly reset approaches or session slots are scarce), and enforces hard lockouts for exhausted quotas.
- **Interactive Session Priming (`ai-kickstart`)**: Providers with rolling windows (Claude, Codex, Antigravity) start their countdown when the first prompt is sent. The panel displays a `[⚡ Start 5h]` button to prime sessions at the start of your workday with a single click. Priming automatically persists in Noctalia state, immediately unlocks the active expiration clock (rather than an unstarted `--:--` placeholder), and is automatically suppressed for providers whose weekly quotas are already depleted.
- **Robust Rolling Window Detection**: Real-time detection of active rolling session clocks across all supported providers, ensuring countdowns and needle markers begin immediately upon usage.
- **Temporal Distribution & Anti-Burst Smoothing**: Prevents rapid quota concentration followed by availability droughts ("baleiros") by monitoring deviation from nominal weekly burn pace ($\Delta_{\text{pace}}$). Smoothly modulates priority early and mid-cycle to maintain continuous multi-service availability throughout the working week, relaxes pace tolerance ($\text{paceTol} \le 12\%$) across the 48–72h harvesting window, and releases all damping for the critical final sprint in the last 24 hours.
- **Parallel Coordinated Session & Weekly Ranking**: Keeps Column 1 (5h Session) and Column 2 (7d Weekly) strictly synchronized row-by-row for unified per-service routing decisions based on comprehensive 5h, 7d, gearing, and reset credit factors.
- **Weekly Cycles Schedule & Imminent Renewal Alerts (Column 3)**: Disambiguates automatic 7-day natural renewal cycles from promotional on-demand reset credits. Column 3 features a dedicated schedule card with strictly aligned tabular layout: countdowns display days and hours (`Xd Yh`) with matching vertical alignment for both `d` and `h` units, followed by the exact reset day and clock time (`HH:MM`) with vertically aligned `:` separators across all rows. High-visibility alert cards appear whenever a weekly quota is expiring within $\le 48\text{h}$ with unused headroom.
- **Dynamic Upstream Weekly Horizon Alignment**: Accurately tracks rolling and anchor-based 7-day rate limit schedules across manual quota resets and promotional reset credits (e.g. Codex/OpenAI Banked Resets and Instant Resets). When an extra reset pulls the weekly allocation forward, the engine immediately synchronizes to the authentic upstream 7-day horizon, eliminating false sprint panics and ensuring mathematically optimal triage pacing and reliable countdowns.
- **Weekly Reset Change Notices & Logs**: Unexpected changes show a compact before/after notice for 24 hours at the bottom of Resets & Credits, below urgent alerts, the schedule and reset credits. Date-only changes explicitly leave renewal unconfirmed; scheduled renewals and drifting idle timers do not trigger notices. The last 32 events and per-account/window baselines remain in `weekly-resets.json`; permanent `weekly-reset-event-*.json` files preserve both readings, source, usage and reset-credit counts when available. Archive writes are atomic and failures are queued for retry. Existing saved events are archived on upgrade. Dates always come from the provider; unscheduled renewals cannot be predicted.
- **Reset Credit Collision & Staggering Engine**: Detects concurrent on-demand reset credit expirations across providers and keeps last-chance credits active. A separate, value-weighted incentive uses the real expiry and work remaining to reach 95%, reserving one available hour for claiming and at least one session to use the refill before natural renewal. Current session capacity is respected; exhausted providers stay blocked. Tooltips show needed/available time and identify potentially unreachable targets. Recommends claiming a reset (`⭐ Claim Reset`) once the week is spent ($\ge 95\%$) or when nearing expiration peril, with one-click dashboard access.
- **Streamlined Triage Panel**: An aligned, three-column ranking view displaying provider identity, dynamic urgency score, real-time status badges, weekly renewal timeline, and credit staggering strategy. The top row is always your optimal routing choice.
- **Service & Model Visibility Filtering**: Hide Antigravity's shared third-party quota with `hide_claude_oss` or hide individual models and providers with `hidden_services`. The bar and panel exclude hidden quotas from blocking warnings and reset schedules. A capsule pinned to a hidden quota or service collapses.
- **Provider Identity & Outage Resilience**: Transient outages (such as upstream HTTP 429 Rate Limits or connectivity interruptions) preserve the provider's recognizable icon and identity in error tint rather than falling back to an ambiguous scale icon, presenting actionable diagnostic tooltips on the bar and maintaining dedicated diagnostic cards within the triage panel.
- **Actionable Failure Diagnostics**: Failed providers stay visible in the panel with the cause, recommended action and original CLI detail. Missing or rejected Claude credentials show `claude auth login` and a copy button; rate limits, server outages, permissions, network failures and response format errors have separate guidance. Automatic bar tooltips retain these diagnostics alongside working providers, and successful refreshes clear them.
- **Adaptive Geometry & Native Scrolling**: Content-sized panel with a calibrated 675px maximum and per-column native scrolling (`ui.scroll`) for model cards, renewal timelines, and reset credits across typography presets (including Huge / 130%), fitting without scrollbars or vertical empty space under typical configurations.

## Usage

Add `miguelfm/ai-triage:bar` to a bar in Settings, Bar. The capsule shows
one provider's headline reading beside its icon. Readings use the bar's text
color, the theme's `secondary` color for high usage, and `error` for critical
usage. Icons keep their normal color unless a read fails.

- **Left click**: Opens the AI Triage panel for the provider that capsule tracks.
- **Right click**: Requests an immediate quota refresh via background poller.
- **Middle click**: Opens widget settings.

To toggle or open the panel from a terminal or keybinding:

```sh
noctalia msg panel-toggle miguelfm/ai-triage:panel
```

Keyboard shortcuts inside the panel:
- `Escape`: Close panel.
- `r`: Force quota refresh.
- `Left` / `Right`: Navigate provider tabs.

## Settings

Plugin-level settings (shared across poller, capsules, and panel):

| Setting | Type | Default | Description |
| --- | --- | --- | --- |
| `quota_backend` | `select` | `ai-usagebar` | Quota source: `ai-usagebar` or experimental `shuvquota`. |
| `shuvquota_url` | `string` | `http://127.0.0.1:4789` | Shuvquota HTTP base URL on loopback; visible when Shuvquota is selected. |
| `refresh_minutes` | `int` | `5` | Minutes between collector reads (1 to 120). Countdowns tick locally in between. |
| `query_timeout_seconds` | `int` | `180` | *(Advanced)* AIUsageBar report timeout (30 to 600 seconds). Shuvquota HTTP reads have a 30-second deadline. |
| `font_scale` | `select` | `"normal"` | Typographic scale preset across panel and bar (`compact` 85%, `normal` 100%, `large` 115%, `huge` 130%). |
| `schedule_aware_triage` | `bool` | `true` | Pace quota consumption against active working hours (discounting sleep and meals). |
| `sleep_start_hour` | `double` | `0` | Weekday off-hours start (0 to 23.5, half-hour steps). Visible when schedule-aware triage is enabled. |
| `sleep_end_hour` | `double` | `8` | Weekday active hours resume (0 to 23.5; `8.5` = 08:30). Visible when schedule-aware triage is enabled. |
| `weekend_sleep_start_hour` | `double` | `1` | Weekend off-hours start (0 to 23.5, half-hour steps). Visible when schedule-aware triage is enabled. |
| `weekend_sleep_end_hour` | `double` | `9` | Weekend active hours resume (0 to 23.5; `8.5` = 08:30). Visible when schedule-aware triage is enabled. |
| `meal_pause_hours` | `double` | `1` | Other daily unavailable hours for meals, breaks or tasks (0 to 24, half-hour steps), spread proportionally across waking hours without fixed break times. Visible when schedule-aware triage is enabled. |
| `hide_claude_oss` | `bool` | `false` | **Hide Antigravity third-party models** hides the shared quota in the bar and panel and keeps Gemini visible. Noctalia keeps the setting under its original key. |
| `show_claude_fable` | `bool` | `false` | Adds Fable panel cards and readings in Claude's tooltip when reported. Clearly identifies the shared five-hour session and the Fable weekly limit. |
| `hidden_services` | `string` | `""` | *(Advanced)* Comma-separated list of provider or model IDs to hide from both bar and panel (e.g. `claude-oss, moonshot`). |
| `gearing_claude_oss` | `double` | `2.5` | *(Advanced)* Sessions per week for Antigravity's third-party pool (1 session burns ~40% weekly quota). Calibrated dynamically by telemetry. |
| `gearing_gemini` | `double` | `8.0` | *(Advanced)* Sessions per week for Gemini (1 session burns ~12.5% weekly quota). Calibrated dynamically by telemetry. |
| `gearing_anthropic` | `double` | `7.0` | *(Advanced)* Sessions per week for Claude Pro (1 session burns ~14.3% weekly quota). Calibrated dynamically by telemetry. |
| `gearing_openai` | `double` | `6.3` | *(Advanced)* Sessions per week for Codex / OpenAI (1 session burns ~15.9%; estimated from usage telemetry). |
| `gearing_default` | `double` | `10.0` | *(Advanced)* Default sessions per week for unlisted models. |

Per-widget settings (configurable for each bar capsule):

| Setting | Type | Default | Description |
| --- | --- | --- | --- |
| `vendor` | `select` | `auto` | Tracked provider (`auto`, `anthropic`, `openai`, `gemini`, `claude-oss`, `antigravity`, etc.). `auto` tracks the busiest plan. |
| `provider_limit` | `int` | `1` | Providers carried in one capsule (1 to 4). Visible only when provider is `auto`. |
| `account` | `string` | empty | *(Advanced)* Optional named account label from CLI config (`<provider>@<label>`). |
| `visualization` | `select` | `gauge` | Visual indicator style: `gauge` or `none`. |
| `color_by_usage` | `bool` | `true` | Color readings according to quota severity. |
| `show_value` | `bool` | `true` | Show percentage text. |
| `show_name` | `bool` | `false` | Show provider name beside reading. |
| `show_glyph` | `bool` | `true` | Show provider icon. |
| `glyph_position` | `select` | `before` | Icon position: `before` or `after`. Visible only when icon is enabled. |
| `extras` | `select` | `countdown` | Auxiliary info beside percentage: `countdown`, `pace`, `both`, or `none`. |
| `bar_font_scale` | `select` | `inherit` | Typographic preset for this capsule (`inherit`, `compact`, `normal`, `large`, `huge`). |

## IPC

Force an immediate quota check without waiting for the polling interval:

```sh
noctalia msg plugin miguelfm/ai-triage:poller all refresh
```

Point the panel at a specific provider:

```sh
noctalia msg plugin miguelfm/ai-triage:poller all select anthropic
```

## Notes

- **Processes and Session Priming**: The panel provides an interactive `[⚡ Start 5h]` button to prime rolling quota windows using the bundled `bin/ai-kickstart` helper. When clicked by the user, it sends a minimal 1-token prompt via the user's local `claude`, `codex`, or `agy` CLI to start the 5-hour rolling session window. It does not download or execute remote or unreviewed code.
- **Files and State**: The plugin persists rolling session initiation timestamps in `noctalia.state` (`kickstarted_at`) and logs weekly renewal schedule changes in `~/.local/state/noctalia/ai-triage/weekly-resets.json`.

## Documentation

For a comprehensive deep dive into the mathematical triage model, circadian active-hours pacing, model quota gearing ($K_m$), and reset credit collision desynchronization, see the [Internal Technical & Mathematical Specification](docs/mathematical_model.md).

## Development checks

Run the regression suites and the installed CLI's catalog/contract checks from
the repository root (Lua and Python 3.11+ required):

```sh
for test in tests/*_test.lua; do
  TZ=America/New_York lua "$test" || exit
done
python tests/check_ai_usagebar.py
python tests/check_shuvquota.py
noctalia plugins lint .
```

Add `--live` to the Python command to query configured providers and exercise
their real reports through the poller and bar/panel test hosts. The
[compatibility audit](docs/ai_usagebar_compatibility.md) records the tested
versions, corrections and coverage limits.
`python tests/check_shuvquota.py --live` additionally checks the running local
collector through the actual adapter, poller, bar and panel in mocked hosts.

## License

MIT © [miguelfm](https://github.com/miguelfm)
