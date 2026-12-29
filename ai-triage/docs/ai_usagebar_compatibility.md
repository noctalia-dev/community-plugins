# ai-usagebar compatibility audit

AI Triage **1.6.3** introduced the compatibility corrections documented below.
Version **1.7.0** added failure diagnostics; **1.7.1** adds the weekly renewal
observations and confirmation behavior described below.
Version **1.7.2** adds a visible 24-hour notice and permanent event archives.
Version **1.7.3** adds half-hour availability budgets and credit-expiry scoring
separate from ordinary weekly urgency, with deadline/capacity regression coverage.
Version **1.7.4** suppresses false early-renewal notices when rolling 7-day windows
(such as OpenAI Codex) clear usage or wake up idle at 0% with unanchored `now + 7d` deadlines.
Version **1.8.4** adds persistent report caching (`last-report.json`) and progressive retry backoff
(8s–60s) for cold-boot resilience during early desktop startup before network/DNS readiness.
Version **1.8.5** adds isolated headless command execution shields (`bin/headless/`) and
browser suppression wrappers, preventing background CLI queries from spawning interactive
browser OAuth windows during cold startup or network dropouts.
Version **1.9.0** identifies model-specific reset offers without adding type labels
to general resets or repeating the model throughout a credit card.
Version **1.10.0** adds optional Fable readings beside Claude, distinguishing
the shared session from the model's weekly limit.
Version **1.11.0** prevents redundant panel renders/calendar calculations after
the November 10 CPU-budget incident and detects panel stalls independently of polling.

The original audit was checked on 2026-10-23 against the then-current release,
[v1.43.0](https://github.com/akitaonrails/ai-usagebar/releases/tag/v1.43.0),
commit `d1af986`. Installed shell: Noctalia v5.3.0.

The integration consumes `ai-usagebar usage --json`, schema version 1. The CLI
continues to own authentication, provider requests, caching, token renewal and
rate-limit backoff. The plugin consumes the report without modifying credentials.
See upstream's [report projection](https://github.com/akitaonrails/ai-usagebar/blob/v1.43.0/src/report.rs)
and [Antigravity CLI deadlines](https://github.com/akitaonrails/ai-usagebar/blob/v1.43.0/src/antigravity/agy.rs).

## ai-usagebar 1.62, BF16 and OpenKodo

Reviewed 2026-12-23 with installed ai-usagebar 1.62.0 and Noctalia 5.8.0.

ai-usagebar 1.60 through 1.62 expand the built-in catalogue from 37 to 39
providers by adding **OpenKodo** (`openkodo`, v1.60.0) and **BF16** (`bf16`,
v1.62.0). Both are opt-in API-key providers (`OPENKODO_API_KEY` and
`BF16_API_KEY`). AI Triage 1.14.1 adds selector options, shipped translations,
glyphs (`code` and `wallet`), dashboard links (`https://openkodo.ai/` and
`https://bf16.ai/`), and `API_KEY_PROVIDERS` classification (also covering the
1.58 API-key providers `explabs`, `fireworks`, `martllm`, and `mistral`).

BF16 exposes no percentage quota metrics; its `Available balance` text section
maps through `shared.balanceText()` in the bar and tooltip. OpenKodo emits
`Session (5h)`, `Weekly (7d)`, and unwindowed `Monthly` metrics plus estimated
5-hour per-model text rows; `dualMetrics()` selects the 5h and weekly windows.
The optional `brand_color` field added in 1.61.0 and Codex Business
`Individual limit` metrics added in 1.62.0 fit the schema v1 adapter: an
individual spending limit renders cleanly when OpenAI omits 5h/weekly windows,
and does not displace them when present.

The new `tests/fixtures/ai_usagebar_1_62_catalog.json` fixture records all 39
providers while retaining the historical 1.43, 1.44, 1.47, and 1.58 fixtures.
The strict catalog mismatch check remains enabled. BF16 and OpenKodo are
unconfigured on this machine, so their coverage is contract/fixture-based rather
than authenticated live endpoints.

[ai-usagebar 1.60 release notes](https://github.com/akitaonrails/ai-usagebar/releases/tag/v1.60.0),
[1.61 release notes](https://github.com/akitaonrails/ai-usagebar/releases/tag/v1.61.0),
and [1.62 release notes](https://github.com/akitaonrails/ai-usagebar/releases/tag/v1.62.0).

## ai-usagebar 1.59 and Antigravity

ai-usagebar 1.59 renamed Antigravity's shared non-Gemini quota to **Third-party
models**. AI Triage matches the current and historical names during local quota
recovery and retains the `hide_claude_oss` preference, the `claude-oss` widget
ID, gearing, per-account telemetry, and weekly reset baseline for the shared
pool.

The 1.59 catalogue adds Venice as its 37th provider. Its USD balance feeds the
existing balance display in the bar and tooltip. Codex tooltip changes,
Kimi's paced fixed windows, DeepSeek currency selection, custom value scaling,
and collector retries fit the existing schema v1 adapter. AI Triage requests
the plain report, so ai-usagebar's opt-in trend history stays with the collector.
The installed `agy usage --json` on 1.5.30 still exposes the same four quota
bucket IDs. ai-usagebar handles the newer Antigravity credential names.

[ai-usagebar 1.59 release notes](https://github.com/akitaonrails/ai-usagebar/releases/tag/v1.59.0)
and [Antigravity CLI 1.5.30 release notes](https://github.com/google-antigravity/antigravity-cli/releases/tag/1.5.30).

## Antigravity quota recovery in 1.13.1

Investigated on 2026-12-07 with ai-usagebar 1.57.2, Antigravity CLI 1.5.22 and
Noctalia 5.6.0 on Hyprland. The collector exited successfully and returned a
valid report whose Antigravity entry reported `agy did not return a quota reading`
without metrics. AI Triage rendered that entry as **Usage unavailable**.

An isolated cache with the collector's failure marker reproduced the error.
Removing the marker from that copy allowed the same query to return both Gemini
windows. Direct `agy usage --json` also returned both windows. ai-usagebar 1.57.2
waits ten minutes before retrying its CLI quota read after any failure. The
collector does not expose the original reason for that failed attempt.
[ai-usagebar cooldown and CLI result handling](https://github.com/akitaonrails/ai-usagebar/blob/v1.57.2/src/antigravity/agy.rs#L116-L125)

The poller can recover failed or stale entries for the default Antigravity
account using Herdr's status-line observation or the local Antigravity CLI.
A usable Herdr observation is at most five minutes old. When an observation is
missing or incomplete, the poller can run the official `agy usage --json`
command, with the older JSON print command available for CLIs lacking that
subcommand. Local CLI queries have a 45-second deadline and run at most once
per minute. Successful CLI readings can be reused for two minutes with their
original timestamp. The recovered entry includes the valid, unexpired windows
that were actually present.
[Antigravity CLI 1.5.22 release](https://github.com/google-antigravity/antigravity-cli/releases/tag/1.5.22)

Fresh collector readings take precedence, with the existing reconciliation for
idle or missing Gemini session readings from the optional Google API fallback.
Authentication and rate-limit errors remain visible. Named accounts keep their
collector readings. When a report contains named accounts, the poller uses the
default CLI login for recovery because the Herdr observation is shared.

Regression coverage in `antigravity_enrich_test.lua`, `refresh_test.lua` and
`diagnostics_test.lua` covers partial and expired windows, account isolation,
timeouts and retention of the original observation timestamp. An isolated
cooldown test recovered both Gemini windows through the installed `agy` and the
poller's headless command. Noctalia hot-reloaded the local plugin, and the next
refresh showed both Gemini windows. Plugin lint passed. The full suite passed
14 of 15 suites. The existing catalog check still detects differences between
the installed ai-usagebar 1.57.2 provider list and the recorded 1.47 catalog.

## Claude account quota selection in 1.12.1

Investigated 2026-11-12 on Noctalia 5.4.1 with both collector report formats.
The saved AIUsageBar report contained 55% session, 97% overall weekly and 100%
Fable weekly usage; the saved Shuvquota report contained 39%, 80% and 100%.
Both sources represented `Fable (7d)` as an ungrouped metric. The headline
selector treated any full ungrouped quota as account exhaustion, so Fable's 100%
replaced the usable Claude reading and inflated its automatic bar ranking.
Selecting the first weekly metric also allowed Fable to replace the overall
weekly window if the collector reordered the metrics.

`shared.providerMetrics(entry)` now selects Claude's account-wide quota metrics
without the Fable-specific rows, including for named `anthropic@account` entries.
The headline, dual bar gauges, main tooltip, panel/routing/calibration items and
reset-credit estimates all use this selection. The normal primary-window
behavior remains: the capsule follows the collector's primary shared window,
and an exhausted shared session or overall week still takes precedence.
Fable-only or partial reports cannot supply an absent overall weekly window.

The raw report and optional Fable detail retain the actual model limit and its
exhaustion. This correction applies with **Show Fable usage** both off and on;
it requires no change to the selected collector or authentication.

Regression coverage in `bar_test.lua`, `shared_test.lua` and `shuvquota_test.lua`
reproduces exhausted Fable with usable shared quota, metric reordering, named
accounts, optional detail, horizontal/vertical capsules, automatic ranking,
real overall exhaustion and missing shared windows. Each of these three suites
fails against the previous implementation. All 13 Lua suites pass after the fix;
plugin lint reports zero errors/warnings and `noctalia config validate` passes.
`python tests/check_shuvquota.py --live` also passes the running collector's
Codex, Claude and Antigravity reports through the adapter, poller and bar/panel
hosts; all three accounts report healthy readings.
The aggregate runner reports 13/14 passing because the installed ai-usagebar
1.50.0 catalog differs from the recorded 1.47 catalog, the pre-existing mismatch
already recorded in the 1.10.0 audit. This patch does not update that catalog.

## Panel CPU-budget freeze and recovery in 1.11.0

Investigated 2026-11-11 on Noctalia 5.4.1, ai-usagebar 1.50.0 and Hyprland.

### Observed incident

The panel showed `Updated 22:23` and the previous evening's percentages while
`last-report.json` already contained fresh November 11 06:11 CET provider
readings. Noctalia's journal recorded `state watch callback` CPU-budget errors
at November 10 21:08:33, then `update` CPU-budget errors at 22:23:26 and 22:23:30.
Closing and reopening the panel still showed the old frame. Polling and the bar
continued working, isolating the failure to the panel runtime rather than the
CLI or its credentials. Disabling and re-enabling just AI Triage recovered the
panel immediately, including the latest 100% Fable weekly reading; the shell
itself was not restarted.

Previously, every report/error/polling/queue state notification rebuilt the
complete panel, including while it was closed. Open-panel second ticks also
rebuilt the entire tree and recomputed forecasts. The sort comparator repeatedly
calculated routing scores; each score/advice/card could reconstruct identical
local calendar days and availability windows. This unnecessary work exhausted
the host callback budget and left its last successful frame on screen.

### Prevention and independent detection

Version 1.11.0 makes state watches lightweight: they store values and mark the
view dirty. Closed panels do no rendering. Open panels coalesce changes until
the next host tick, and unchanged countdowns redraw every 30 seconds rather than
every second. Opening always reads the current shared report, so notifications
received while closed cannot leave the panel's local copy behind.

Each render computes one score per routing item before sorting. A temporary
calculation frame shares parsed dates, schedule settings, compiled local-day
spans and exact availability-window results. It is discarded after each render,
including ordinary errors, so it cannot retain old data, stale configuration or
cross-render time calculations. Existing sleep, DST, awake-burst and 0.25-hour
numerical-floor semantics are preserved. An ordinary rendering error is logged;
the last good frame remains and the next tick retries. This is not a promise to
catch every fatal host VM interruption.

A successful render publishes `panel_health`; closing publishes `open = false`.
The poller checks this heartbeat on its next tick and when the heartbeat changes.
An open panel with no successful render for over 90 seconds sets `panel_stalled`
and emits a single transition log; the bar's tooltip explains how to reload the
plugin. Closing or a fresh heartbeat clears the diagnostic. Detection is bounded
by the poller's tick interval and does not disable/re-enable the plugin
automatically or mark fresh provider readings as stale. The marker is runtime
state, not another persistent report cache.

### Verification and recovery commands

The deterministic six-account replay compared v1.10.0 with this fix: opening
went from two frames, 24 score evaluations and 2,928 calendar conversions to one
frame, six evaluations and 28 conversions. Twenty report notifications while
closed previously caused 20 rebuilds and 58,560 calendar conversions; now they
cause zero renders and zero conversions. These are mocked-host workload counts,
not a claimed measurement of Noctalia's CPU deadline.

Regressions cover closed-panel updates, a one-hour time jump, latest-state
reopening, state-event coalescing, 30-second redraws, one score per item,
ordinary-render failure recovery/cache cleanup, independent stall detection and
the bar warning. Cached/uncached availability is checked across different
schedules, awake flags, the numerical floor and DST transitions in Brussels and
New York. All twelve Lua suites, the Brussels deadline replay and plugin lint
pass. The previously documented Python catalog mismatch for Mistral remains.
After loading 1.11.0, live health checks at 06:22:09 and 06:22:42 CET showed the
open panel's last successful render ages of one and 24 seconds respectively.
A requested refresh saved a new report at 06:22:17, and the journal contained no
new CPU-budget or render errors during that check.

For a panel runtime already frozen before upgrading, reload only this plugin:

```sh
noctalia msg plugins disable miguelfm/ai-triage
noctalia msg plugins enable miguelfm/ai-triage
```

The commands preserve plugin settings and the disk report/history cache.
For later diagnosis without reloading, run
`noctalia msg plugin miguelfm/ai-triage:poller all health` and inspect
`journalctl --user -u noctalia.service`. It logs only polling/queue/open/stall
flags and the age of the last successful panel render, not provider contents or
credentials.
[Noctalia's lifecycle documentation](https://docs.noctalia.dev/noctalia/v5.4.1/plugins/development/entries/)
and [runtime API](https://docs.noctalia.dev/noctalia/v5.4.1/plugins/development/runtime-api/)
describe panel callbacks, shared state and update intervals.

## Optional Fable consumption details in 1.10.0

Reviewed 2026-11-10 with ai-usagebar 1.50.0 and Noctalia 5.4.0 on Hyprland.

The plugin-level `show_claude_fable` boolean is off by default. When enabled,
reported Fable metrics add one informational row immediately after Claude in the
panel's session and weekly columns. Claude's bar tooltip gains a Fable reading;
the capsule itself retains the ordinary Claude display. This works for named
Claude accounts and respects the hidden-services filter. An unavailable source
or a report without any Fable metric adds no invented model readings.

The usual source has an account-wide `Session (5h)`, overall `Weekly (7d)` and
model-specific `Fable (7d)`. The detail uses the same session metric and reset
timestamp as Claude, labeled `Shared 5h` and `Shared with Claude`, while displaying
the distinct reported weekly metric. A genuinely reported Fable session takes
precedence over this shared fallback. A missing window displays `Not reported`.
The setting does not reconstruct five-hour usage attributable only to Fable.

Fable remains part of the shared Claude allowance. Its detail does not become
an independent routing provider, feed gearing calibration, add another kickstart
button, duplicate renewal/claim cards or change the reset-credit strategy. The
detail flags exhaustion when its own limit or the overall weekly limit is spent.
Unknown weekly dates retain the existing `Check` state. The weekly card explains
that its usage is within Claude's overall quota, rather than an additional pool.

Validation covers default/off and enabled rendering, distinct overall/model
weekly readings, shared metric identity, named accounts, dedicated-session
precedence, missing Fable data, unchanged routing item count and the extra bar
tooltip row. All twelve Lua suites and the Brussels deadline replay pass, as
does plugin lint. The real panel was inspected at Huge scale with the setting
enabled. The pre-existing ai-usagebar 1.50.0 / recorded 1.47 catalog mismatch
described below remains outside this feature.

## Model-specific reset labels in 1.9.0

Reviewed 2026-11-10 with installed ai-usagebar 1.50.0 and Noctalia 5.4.0.

The Claude report exposes both `Weekly (7d)` and `Fable (7d)` metrics. Its reset
inventory describes the launch offer as a Fable reset, but does not supply a
structured scope field. AI Triage recognizes explicit reset/model wording in the
offer title, including versioned model names, legacy text-only inventories and
model labels supplied by quota metrics. A model mentioned only as launch context
does not establish a restricted reset. Unknown titles remain in tooltips.

The credit card shows **Fable reset** once, followed by
`Weekly: this model only · 5h: all models` when the account reports a session
limit. Other model-specific offers get a model label and a short scope
description. General resets get no extra type label or coverage line. All cards
retain their complete upstream title in the header tooltip. Weekly routing
badges identify the model as `Fast-track · Fable` or `Claim Fable Reset`;
standalone advice and tooltips also retain the model context.

[Claude's reset documentation](https://support.claude.com/en/articles/17007452-what-is-a-limit-reset)
states that this offer restores weekly usage spent on Fable while preserving
usage spent on other models. It also refills the complete five-hour session,
when present, and keeps the ordinary weekly renewal date.
[The launch offer](https://support.claude.com/en/articles/17506494-claude-fable-5-2-launch-offers)
illustrates an 80% week consisting of 50% Fable and 30% other-model usage dropping
to 30% after redemption. Fable usage still draws from the shared weekly quota;
its additional limit is not an independent weekly allowance.

The real November 10 report announced ordinary renewal on November 17 at 02:00
CET and credit expiry at 08:59 CET that morning. Existing last-chance logic
recognizes that the credit cannot usefully wait for that next cycle. This
release preserves that logic, quota valuation, scoring and the 95% claim
threshold. Estimates still use the overall weekly metric, not attributed Fable
usage; model-specific advice explicitly says `Estimate uses total weekly quota`.
These estimates do not promise that a Fable reset restores all weekly usage.

Validation: all twelve Lua suites, the Brussels credit-deadline replay and
`noctalia plugins lint .` pass. Scope regressions cover the actual launch title,
missing model metrics, custom metric names, legacy inventories, mixed accounts,
general/unknown offers and the rendered badges/tooltips. The real Hyprland panel
was inspected at the configured Huge scale. The strict Python catalog check
still fails on unchanged pre-release code: installed ai-usagebar 1.50.0 adds
`mistral` beyond the recorded 1.47 catalog. This release does not claim that
provider's selector support. The community snapshot ships regular copies of the
headless interceptor scripts to satisfy its no-symlink packaging rule.

## Headless background query isolation and browser suppression in 1.8.5

Reviewed 2026-11-08 with installed ai-usagebar 1.48.2 and Noctalia 5.4.0.

In desktop sessions where Noctalia and AI Triage start quickly (or during transient network / DNS drops), upstream tools attempting to query or refresh provider tokens can behave unexpectedly:
1. **Background `agy -p /quota` subshell invocation**: Both `ai-usagebar`'s internal Antigravity telemetry provider (`src/antigravity/agy.rs`) and AI Triage's local session telemetry fallback query the Antigravity CLI via `agy -p /quota`.
2. **Headless OAuth popup pitfall**: When `agy` encounters a network outage, cold-boot unreadiness (e.g. Wi-Fi DHCP pending), or an unvalidated token, its internal Go authentication routine (`server_oauth.go` / `authhandler`) treats the condition as an unauthenticated session and executes `xdg-open` with the Google OAuth consent URL, inadvertently launching a full browser window/tab (`app-com.google.Chrome.scope`) on the user's desktop from an automated background check.

Version 1.8.5 implements comprehensive multi-layer isolation:
- **Universal headless environment wrapper (`buildHeadlessCommand`)**: Every background command spawned by the service (`ai-usagebar usage --json` and `agy -p /quota`) executes with an isolated `PATH` containing `bin/headless` as its first entry, plus `export BROWSER=: BROWSER_NO_OPEN=1`.
- **Headless interceptor scripts (`bin/headless/`)**: Dummy executable shims for `xdg-open`, `gio`, `x-www-browser`, `www-browser`, and `default-browser` immediately terminate with exit code 1 when invoked in headless mode, safely neutralizing unwanted browser launches.
- **Safe `agy` wrapper (`bin/headless/agy`)**: Ensures that any nested execution of `agy` (such as those dispatched internally by `ai-usagebar`) inherits the headless shield and suppresses child browser processes.
- **Settling grace period**: In addition to serving cached metrics immediately from `last-report.json`, background CLI executions are suppressed for the first 20 seconds of desktop startup, allowing NetworkManager, wireless association, and system secret storage (GNOME Keyring / Secret Service) to settle.

## Fast Boot resilience and persistent report caching in 1.8.4

Reviewed 2026-11-05 with ai-usagebar 1.48.1 and Noctalia 5.4.0.

In desktop environments with fast parallel session startup (such as UWSM with `-g -1`), the graphical shell and AI Triage start before the host network interface and DNS resolver finish establishing connectivity.

When `ai-usagebar usage --json` returns a non-zero exit code due to DNS or network unavailability (e.g. `Could not resolve host`), the service previously scheduled the next attempt using the regular polling interval (3 to 5 minutes), leaving the panel without data.

Version 1.8.4 implements:
1. **Persistent disk cache**: Successful reports are written atomically to `last-report.json` in the plugin data directory. On startup, the cached report is decoded and loaded into `noctalia.state.get("report")` synchronously (0 ms), ensuring bar capsules and panels show valid telemetry immediately.
2. **Progressive network failure retry**: When a refresh fails without an imminent expired credit deadline, the refresh interval switches to progressive retry (`math.min(RETRY_MAX_MS, RETRY_BASE_MS * retryCount)`, 8s, 16s... up to 60s). Successful refreshes, configuration changes, and manual IPC commands reset `retryCount` to 0.
3. **Panel fast rendering**: `onOpen()` reads cached state and calls `render()` immediately before triggering a refresh request, eliminating startup latency and flickering.
4. **Loading state**: While polling with zero candidates, the panel displays an informative loading indicator instead of misleadingly claiming no providers are configured.

## DeepRelay and the 1.47 catalog in 1.8.3

Reviewed 2026-10-31 with installed ai-usagebar 1.47.0 and Noctalia 5.4.0.
DeepRelay (`deeprelay`) is the sole added provider relative to the recorded 1.44 catalog.
The selector and all three shipped translations now include it, with a `route`
glyph, an API key classification in `API_KEY_PROVIDERS`, and a [DeepRelay Dashboard](https://deeprelay.ai/cloud/api-keys)
link. The 1.47 fixture records the 32 built-in IDs/names; the strict mismatch check remains
in place for future additions/removals. The 1.43 and 1.44 fixtures stay as historical evidence.

The CLI continues to own DeepRelay authentication (`DEEPRELAY_API_KEY` or config file) and data access.
Choosing a capsule does not enable it. Upstream's optional `--priorities` flag in 1.47.0 does not affect
standard `usage --json` output.

## Factory Droid and the 1.44 catalog in 1.8.1

Reviewed 2026-10-27 with installed ai-usagebar 1.44.0 and Noctalia 5.4.0.
Droid (`droid`) is the sole added provider relative to the recorded 1.43 catalog.
The selector and all three shipped translations now include it, with a robot
glyph and a [Factory App](https://app.factory.ai/) dashboard link. The 1.44 fixture
records the 31 built-in IDs/names; the strict mismatch check remains in place
for future additions/removals. The 1.43 fixture stays as historical evidence.

The CLI continues to own Droid authentication and data access. It is opt-in:
use an existing official `droid` login on Linux and `[droid] enabled = true` in
the ai-usagebar configuration. Choosing a capsule does not enable it. No plugin
credentials, additional requests, kickstart command or account changes were added.

Tests exercise pinning Droid rather than a preceding Codex entry, glyph and
Factory link resolution, Standard 5-hour/weekly percentages, supplementary
monthly/Core sections, and successful report publication through the actual
poller and mocked bar/panel hosts. The twelve existing Lua suites, both extra
Brussels timezone checks, strict installed catalog/translations/process checks,
plugin lint and Noctalia config validation pass. Droid is unconfigured on this
machine, so this is source/contract and synthetic-rendering coverage, not a
claim of an authenticated Factory response or complete monthly/Core feature parity.

Sources: [1.44 release](https://github.com/akitaonrails/ai-usagebar/releases/tag/v1.44.0),
[provider metadata](https://github.com/akitaonrails/ai-usagebar/blob/v1.44.0/src/vendor.rs),
[Droid projection](https://github.com/akitaonrails/ai-usagebar/blob/v1.44.0/src/tui/panels.rs),
[Factory usage documentation](https://docs.factory.ai/pricing/individuals).

## Findings and corrections

| Area | Verified behavior |
| --- | --- |
| Commands and exit codes | `usage --json` remains valid. Complete reports are accepted with individual provider errors; a timed-out process never publishes its partial stdout. Missing commands and refused spawns clear the busy state. |
| Long queries | Upstream permits 90 seconds for a cold `agy` quota read. Noctalia caps `runAsync` at 60 seconds, so the poller now uses `runStream` with coreutils `timeout`, a completion marker and a configurable 180-second overall deadline. Deadlines terminate the CLI process group. |
| Provider catalog | All 31 IDs from `ai-usagebar vendors --json` are selectable and have glyphs, links and labels in all shipped locales. `gemini` and `claude-oss` remain plugin aliases for Antigravity model groups. |
| Grouped metrics | Claude's `group: Sessions` context windows and other grouped breakdowns do not exhaust an account's quota or fill an absent weekly window. |
| Partial quotas | A weekly-only response stays weekly-only; two session metrics do not fabricate a weekly quota. Missing windows render as `Not reported`, and weekly-only tooltips contain no `nil` prefix. |
| Amounts and balances | `headline: value` is honored by the capsule and tooltip. Existing balance-only providers remain supported. |
| Model pools | Exhausted `model_pool` rows do not override shared provider capacity; Gemini Argon keeps its model identity instead of becoming Claude/GPT OSS. |
| Accounts | Antigravity model selectors honor account suffixes. Local default-login observations do not overwrite named-account reports. Reset inventories, advice, calibration and schedule rows retain separate account identities. A named account never receives a kickstart button that would silently use the CLI's default login. |
| Reset inventory | Structured `reset_credits` is authoritative, including `available: 0`. Count-only inventories remain visible without invented expiration dates; absent weekly quota or unknown expiration produces no automatic claim recommendation. Legacy text-only inventories remain supported. |
| Failures and stale data | HTTP diagnostics remain visible in pinned tooltips; stale HTTP-error readings are not treated as live quota. Successful reads replace failures. Existing redaction tests continue to pass. |
| Antigravity reconciliation | The plugin preserves fresh local collector readings and reconciles idle or missing Gemini session readings from the Cloud Code fallback (`Source: Google API`). Version 1.13.1 also recovers failed or stale default-account readings from local Antigravity telemetry. |
| Weekly renewal observations | Provider dates remain authoritative. A bounded local history explains early renewals and date-only changes without inventing another renewal calendar. Old or expired schedules cannot trigger weekly sprint or reset-credit recommendations. |

## Availability and reset-credit deadlines in 1.7.3

Sleep boundaries accept half-hour steps. Other daily unavailable hours are
distributed proportionally across waking time, with no fixed meal window.
Weekday/weekend and DST boundaries apply throughout the weekly forecast;
the former fixed availability approximation beyond 48 hours has been removed.
For example, 22:00–08:30 off-hours plus 5 other unavailable hours yields
8.5 available hours/day and a 59.5-hour nominal week. Exceptional activity
starting during off-hours receives a limited two-hour awake burst.

Reset-credit priority uses a separate, bounded bonus based on actual expiry,
estimated additional quota and work remaining to the 95% claim threshold.
The budget reserves one available hour to claim and at least one session to
use the refill before natural renewal, subtracting unavailable capacity in
the current session. Weekly pacing retains the provider's real renewal horizon.
Fast-track tooltips show the deadline and required/available time, and flag
targets that may be unreachable. Credits are still claimed manually through
the provider dashboard.

`tests/schedule_test.lua` covers half-hour boundaries, daily/weekly budgets,
nighttime exceptions, DST and calendar-time fallback. `tests/credit_deadline_test.lua`
replays the October 29 credit / November 1 renewal with this availability profile
and covers expiry pressure, bounded refill value, current session limits,
missing/stale/expired data, named accounts, multiple credits and collisions.
Existing claim/hold guards, weekly/session lockouts and the v1.7.2 event archive
remain covered by the full suite. Panel tests verify real-deadline tooltips and
potentially unreachable targets.

The October 25 regression audit also compared 2,000 ordinary scores and 2,271
provider-credit decisions against the previous credit logic with the same
availability calculation. Scores without a credit incentive were identical;
claim/advance/hold, valuation, collision and deferral decisions were preserved.
Live ai-usagebar reads returned ready, non-stale entries for Claude, Codex and
Antigravity. All twelve Lua suites, both timezone-specific availability/deadline
checks, plugin lint and configuration validation passed.

These forecasts assume the model's nominal session consumption pace. They are
capacity estimates, not guaranteed throughput, and do not predict provider
schedule changes. See the [mathematical model](mathematical_model.md#22-value-of-a-claim)
for the credit bonus formula and limits.

## Rolling window wake-up and floating resets in 1.7.4

Rolling 7-day providers (e.g. OpenAI Codex, Antigravity) that reset to `now + window`
when idle previously triggered an `early_renewal` notice if usage transitioned from
active (>0%) to 0% (such as overnight or after an idle period), because the `floating`
suppression rule previously required both `percent == 0` and `previous.percent == 0`.
Version 1.7.4 recognizes any 0% reading where the reset deadline aligns with the full
window (`math.abs(reset - at - window) <= 60`) without spent reset credits as a floating
idle reset. This prevents daily false-positive alert banners and tooltip change notes
on startup while preserving genuine credit redemptions and scheduled renewals.

## Weekly renewal observations and change notices in 1.7.2

The poller stores its last valid observation per provider/account, metric label
and window plus the 32 latest changes in `weekly-resets.json` in the plugin data
directory. Baselines expire after 30 days. Credentials and full reports are not
stored in this history; failed, cached and out-of-order reads cannot replace a
valid baseline. A missing or corrupt history file starts a new history without
interrupting quota reads.

A usage drop of at least 5 percentage points and a later reset timestamp (beyond
60 seconds of drift) indicates a renewal. A renewal observed before the previous
deadline is recorded as early. Date-only shifts of at least one hour and changes
across different sources remain schedule changes, without claiming a renewal or
manual credit redemption. A smaller credit inventory is recorded as supporting
evidence only. The plugin never replaces the provider's `reset_at`.

The existing weekly clock and schedule tooltips show source, reading time and
changes detected within the last 24 hours. Resets & Credits also shows one compact
**Weekly reset changed** card at the bottom of the column, below urgent alerts,
the schedule and reset credits. It lists each affected model/account with its
previous and current announced date (including the local timezone); the tooltip
and archive also retain the new date observed at detection. It disappears exactly 24
hours after detection, including while the panel stays open. Early renewals are
identified as observations; date-only changes say **Renewal not confirmed**.
Scheduled renewals, date-only seven-day rollovers around the old deadline, and
zero-usage timers whose now+7d deadlines float with each reading do not create
unexpected-change notices. No desktop notifications or new settings are added.
Readings older than the greater of 15 minutes and twice the polling interval
show `~` in the schedule. Missing or expired dates show `Check` / `Pending
confirmation`, rather than a fabricated seven-day countdown. Old/unconfirmed
schedules do not generate weekly sprint or reset-credit advice; reported quota
exhaustion still blocks routing.

The 32-event working history is separate from the permanent archive. Each event
is saved as `weekly-reset-event-<UTC timestamp>-<sequence>.json` in the same plugin
data directory, with no automatic deletion. The schema is `version: 1`,
`archive_id`, `provider`, `window` and `change`. New changes preserve both reading
times, detection time, both announced reset dates (Unix seconds plus original
timestamp strings), source labels, usage percentages, available reset-credit
counts and the classification/expected/floating flags. Numeric timestamps are
UTC Unix seconds, so DST cannot make two observations ambiguous. Credit counts
do not prove redemption, and a source that is not identified more precisely by
the report remains `ai-usagebar`.

Saved v1 events are imported once on upgrade, without inventing fields absent
from the old history. The archive is never trimmed with the recent-event list.
Files and working state use temporary writes followed by rename. An archive
failure stays in a persistent outbox for retry; write failures are also reported
in Noctalia's logs, and successful archives emit a structured log entry. Cached,
failed, out-of-order or old readings cannot create new events or restart the
24-hour notice. Sub-hour date-only drift remains below the event threshold.

Polling is brought forward to the announced deadline. Expired dates are checked
again at the smaller of one minute and the configured interval, including after
failed queries. History starts with the first valid observation and cannot
reconstruct older renewals or predict an unannounced provider reset.

`tests/weekly_resets_test.lua` replays the October 22–23 Codex transition and
covers scheduled renewals, timestamp drift, source changes, credit inventory
evidence, old/failed reads, account/model isolation and bounded history.
`tests/refresh_test.lua` verifies deadline polling, retry intervals, persistence,
restart recovery, archive migration, deduplication and write/finalization retries.
`tests/panel_test.lua` checks 24-hour notices, before/after dates, unconfirmed
renewals and suppression of scheduled/floating changes. Unconfirmed schedules
do not create false countdowns or urgent alerts. On the installed shell, version
1.7.2 was loaded, the saved events were archived, and the live notice was checked
visually with the October 25 Codex and Gemini changes.

## Failure diagnostics in 1.7.0

Failed providers remain visible in the panel, including HTTP 401/403 responses
that previously removed their cards. Each failure shows a classified cause, a
recommended action and the CLI's original diagnostic. Explicitly hidden providers
remain hidden. The automatic bar continues to meter working providers while its
tooltip retains failed providers and their recovery guidance.

| Cause | Recommended action |
| --- | --- |
| Missing or rejected default Claude login | Run `claude auth login`, then refresh. The panel offers a command copy button. |
| Named account login failure | Reconnect that named account in ai-usagebar, then refresh. |
| Missing or rejected API key | Check the provider's API key configuration, then refresh. |
| HTTP 403 without a specific authentication rejection | Check account permissions and subscription. |
| HTTP 429 | Wait for the retry window and the next automatic refresh. |
| HTTP 5xx | Wait for the provider to recover. |
| Connection or timeout | Check network/VPN/proxy or increase the query timeout when appropriate. |
| Unexpected response format | Update ai-usagebar; report persistent schema errors. |
| Missing local Antigravity session | Open Antigravity or an `agy` session, sign in if needed, then refresh. |
| Credential file problem | Check saved credentials and file permissions. |

Rate-limit and server failures take precedence over authentication words in the
same error, so they never recommend logging in again. Unknown failures preserve
the original detail with a general refresh/status recommendation. A failed
overall quota refresh also remains visible when an older report is available.
Successful reads remove the old diagnosis. Failed quota snapshots do not enter
calibration, reset-credit recommendations or renewal schedules.

The failure cards were also checked visually in an isolated temporary Noctalia
preview with simulated sign-in, API-key and rate-limit errors. The preview was
removed after verification; the live provider logins were unchanged.

These messages depend on the diagnostic ai-usagebar reports: an upstream error
that withholds its cause cannot be made more specific reliably. The panel's
sign-in command is copied only when its button is clicked, for manual execution.

## Verification

From the repository root:

```sh
for test in tests/*_test.lua; do
  TZ=America/New_York lua "$test" || exit
done
TZ=Europe/Brussels lua tests/schedule_test.lua
TZ=Europe/Brussels lua tests/credit_deadline_test.lua
python tests/check_ai_usagebar.py --live
noctalia plugins lint .
noctalia config validate
```

The twelve Lua suites pass, including real credit deadlines, availability budgets,
weekly renewal observations, 22 diagnostic
classification cases, visible recovery guidance, clipboard actions, automatic-bar failures and recovery after
a successful read. The Python check compares the installed provider
catalog with the recorded 1.44.0 catalog and the manifest/translations. It also
executes the poller's actual shell command with isolated fake CLI processes to
check success, failure and timeout markers. With `--live`, it queries configured
providers and feeds their actual JSON document through the poller and mocked
bar/panel hosts. Without `--live`, it makes no quota requests.

Live authenticated checks on this machine returned `ready`, `stale: false` for
Claude, Codex and Antigravity. The v1.7.2 panel was visually checked in Noctalia:
Claude/Codex quotas, locally reconciled Gemini quota and reset-change notices
appeared correctly. The v1.7.3 deadline and feasibility tooltips are covered by
the panel host tests. Native lint reports zero errors and zero warnings; the
active shell configuration validates.

## Scope and limits

Compatibility with the JSON contract does not mean feature parity with every
ai-usagebar frontend. This panel focuses on short/weekly quota triage and reset
credits. Supplementary context/activity rows, Cursor's text-based on-demand cap,
and additional monthly/provider-specific breakdowns are not all rendered as
dedicated cards. Grouped context data is deliberately excluded from quota ranking.
Custom providers can appear in Automatic mode with generic presentation; the
fixed selector lists built-in providers and the two Antigravity aliases.

Only the three configured providers above were tested against live authenticated
endpoints. Other providers and account shapes were checked through the common
contract, catalog, synthetic regression cases and source review; their individual
accounts/endpoints cannot be certified without configuring them. Future upstream
releases need the checks repeated. The catalog check fails if the installed CLI
adds or removes a built-in provider.
