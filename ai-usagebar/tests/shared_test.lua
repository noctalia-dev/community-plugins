-- Run with an explicit TZ, including America/New_York, to cover DST boundaries.

assert(os.getenv("TZ") ~= nil, "run with an explicit TZ, including America/New_York")

local function read(path)
    local file = assert(io.open(path, "r"))
    local source = file:read("*a")
    file:close()
    return source
end

local noctalia = {
    string = {
        trim = function(value) return tostring(value):match("^%s*(.-)%s*$") end,
    },
}
local dateConversions = 0
local clock = setmetatable({ time = function(date)
    if date ~= nil then dateConversions = dateConversions + 1; return os.time(date) end
    return 1792166400
end }, { __index = os })
local env = setmetatable({ noctalia = noctalia, os = clock }, { __index = _G })
local shared = assert(load(read("shared.luau"), "shared", "t", env))()

local cases = {
    { "winter", "2024-01-10T12:00:00Z", 1704888000 },
    { "summer", "2024-07-10T12:00:00Z", 1720612800 },
    { "before spring transition", "2024-03-10T06:30:00Z", 1710052200 },
    { "after spring transition", "2024-03-10T07:30:00Z", 1710055800 },
    { "nonexistent local wall time", "2024-03-10T02:30:00Z", 1710037800 },
    { "ambiguous local wall time", "2024-11-03T01:30:00Z", 1730597400 },
    { "fractional seconds", "2024-07-10T12:00:00.123456Z", 1720612800 },
}

for _, case in ipairs(cases) do
    local name, input, expected = case[1], case[2], case[3]
    local actual = shared.parseIso(input)
    assert(actual == expected,
        string.format("%s: expected %d for %s, got %s", name, expected, input, tostring(actual)))
end

assert(type(shared.terminalAuth) == "function", "terminal authentication classifier should exist")
assert(type(shared.transportError) == "function", "transport error classifier should exist")

local retired = {
    id = "anthropic",
    error = "",
    sections = {
        { type = "text", label = "HTTP 403", value = "authentication rejected" },
    },
}
assert(shared.terminalAuth(retired), "403 authentication rejection should be terminal")
assert(shared.terminalAuth({ error = "HTTP 401: authorization token expired" }),
       "401 expired authorization should be terminal")
assert(not shared.terminalAuth({ error = "HTTP 429 authentication rate limited" }),
       "rate limiting should stay transient")
assert(not shared.terminalAuth({ error = "HTTP 500 authentication service unavailable" }),
       "server errors should stay transient")
assert(not shared.terminalAuth({ error = "authentication rejected by local configuration" }),
       "authentication wording without HTTP 401 or 403 should stay visible")
assert(shared.transportError("HTTP 500: internal error"), "HTTP failures should be transport details")
assert(not shared.transportError("The weekly window resets soon"), "ordinary prose should remain content")

local filtered = shared.entries({ entries = {
    retired,
    { id = "openai", sections = {} },
} })
assert(#filtered == 1 and filtered[1].id == "openai",
       "terminal providers should be filtered from shared entries")

local function usageEntry(id, percent)
    return {
        id = id,
        status = "ready",
        stale = false,
        metrics = { { percent = percent } },
        sections = {},
    }
end

local parserFailure = { id = "openai", status = "error", metrics = {}, sections = {},
    error = "schema mismatch: openai usage response: invalid type: null, expected a sequence" }
assert(#shared.entries({ entries = { parserFailure } }) == 1,
       "a parser failure must remain visible because it does not prove the account is unavailable")
assert(shared.unavailable(parserFailure), "failed readings must not be drawn as live metrics")

local unavailable = usageEntry("anthropic", 0)
unavailable.stale = true
unavailable.sections = {
    { type = "text", label = "HTTP 429", value = "Rate limited" },
}
local ordered = shared.entries({ entries = {
    unavailable,
    usageEntry("openai", 32),
    usageEntry("antigravity", 99),
} })
assert(#ordered == 2, "providers with their own refresh failure should be removed")
assert(ordered[1].id == "antigravity" and ordered[2].id == "openai",
       "working providers should be ordered by highest usage")

local bottleneckEntry = {
    id = "openai",
    status = "ready",
    stale = false,
    metrics = {
        { label = "Codex 5h", percent = 0, severity = "low" },
        { label = "Codex weekly", percent = 100, severity = "critical" },
    },
    sections = {},
}
local headlineMetric = shared.headline(bottleneckEntry)
assert(headlineMetric ~= nil and headlineMetric.label == "Codex weekly" and headlineMetric.percent == 100,
       "headline should select the bottleneck/highest severity metric across windows")

local tieSeverityEntry = {
    id = "openai",
    status = "ready",
    stale = false,
    metrics = {
        { label = "Session", percent = 15, severity = "low" },
        { label = "Weekly", percent = 45, severity = "low" },
    },
    sections = {},
}
local tieMetric = shared.headline(tieSeverityEntry)
assert(tieMetric ~= nil and tieMetric.label == "Session" and tieMetric.percent == 15,
       "headline should prioritize active session when broader windows are not critical")

local reordered = shared.entries({ entries = {
    usageEntry("antigravity", 50),
    bottleneckEntry,
} })
assert(reordered[1].id == "openai" and reordered[2].id == "antigravity",
       "a provider with critical 100% weekly limit should rank above a 50% low severity provider")

local antigravityEntry = {
    id = "antigravity",
    status = "ready",
    stale = false,
    metrics = {
        { label = "Gemini", percent = 0, severity = "low" },
        { label = "Claude & GPT OSS", percent = 0, severity = "low" },
        { label = "Gemini", percent = 24, severity = "low" },
        { label = "Claude & GPT OSS", percent = 100, severity = "critical" },
    },
    sections = {},
}
assert(#shared.modelHeadlines(bottleneckEntry) == 0,
       "single-model providers should have no sub-model headlines")
local agyModels = shared.modelHeadlines(antigravityEntry)
assert(#agyModels == 2, "antigravity should extract both model headlines")
assert(agyModels[1].model == "Gemini" and agyModels[1].glyph == "brand-google" and agyModels[1].metric.percent == 0,
       "gemini should resolve to its active session")
assert(agyModels[2].model == "Claude & GPT OSS" and agyModels[2].glyph == "robot" and agyModels[2].displayName == "Claude & GPT OSS" and agyModels[2].metric.percent == 0 and agyModels[2].blockingMetric.percent == 100,
       "claude/oss should preserve its identity, session and exhausted quota")

local normalAgy = {
    id = "antigravity",
    status = "ready",
    stale = false,
    metrics = {
        { label = "Gemini", percent = 11, severity = "low" },
        { label = "Claude & GPT OSS", percent = 0, severity = "low" },
        { label = "Gemini", percent = 43, severity = "low" },
        { label = "Claude & GPT OSS", percent = 78, severity = "high" },
    },
    sections = {},
}
local normalHeadline = shared.headline(normalAgy)
assert(normalHeadline ~= nil and normalHeadline.percent == 11,
       "antigravity headline should pick highest active session (11%) when no metric is critical")

local session = { label = "Gemini", percent = 100, severity = "critical", reset_at = "2030-01-01T02:00:00Z" }
local weekly = { label = "Gemini", percent = 100, severity = "critical", reset_at = "2030-01-06T02:00:00Z" }
assert(shared.headline({ id = "openai", metrics = { session, weekly } }) == weekly,
       "two exhausted windows must use the latest reset")
weekly.percent = 90
local oneModel = { id = "antigravity", metrics = { session, weekly } }
assert(shared.headline(oneModel) == session, "critical but usable weekly quota must not block the session")
local oneHeadline = shared.modelHeadlines(oneModel)
assert(#oneHeadline == 1 and oneHeadline[1].blockingMetric == session,
       "a single model must retain its actual exhausted window")
session.percent, weekly.percent = 0, 100
assert(shared.headline(oneModel) == weekly, "one model must show its exhausted weekly quota")

assert(shared.providerDashboard("anthropic") == "https://claude.ai/settings/usage", "Claude plan usage URL")
assert(shared.providerDashboard("anthropic_api") == "https://console.anthropic.com/", "API usage stays in the console")
assert(shared.providerDashboard("openai@work") == "https://chatgpt.com/codex/settings/usage", "account suffix keeps Codex usage URL")
assert(shared.providerDashboard("antigravity") == "https://antigravity.google/", "Antigravity opens its own service")
assert(shared.providerDashboard("grok") == "https://console.x.ai/", "Grok API stays in the xAI console")
assert(shared.providerDashboard("supergrok") == "https://grok.com/", "SuperGrok opens the consumer service")
assert(shared.providerDashboard("unknown") == nil, "unknown provider returns nil dashboard")

local mShort, mWeekly = shared.dualMetrics({
    { label = "Weekly", percent = 90, window_secs = 604800 },
    { label = "Session", percent = 20, window_secs = 18000 },
})
assert(mShort.percent == 20 and mWeekly.percent == 90, "dualMetrics should sort 5h/session first regardless of input order")

local labelShort, labelWeekly = shared.dualMetrics({
    { label = "Codex weekly", percent = 80 },
    { label = "Codex 5h", percent = 15 },
})
assert(labelShort.percent == 15 and labelWeekly.percent == 80, "dualMetrics should detect 5h vs weekly from labels")

local singleWeeklyShort, singleWeeklyWeekly = shared.dualMetrics({
    { label = "Weekly only", percent = 70, window_secs = 604800 },
})
assert(singleWeeklyShort == nil and singleWeeklyWeekly.percent == 70, "dualMetrics should identify single weekly metric")

local singleSessionShort, singleSessionWeekly = shared.dualMetrics({
    { label = "5h only", percent = 30, window_secs = 18000 },
})
assert(singleSessionShort.percent == 30 and singleSessionWeekly == nil, "dualMetrics should identify single session metric")

local malformedShort, malformedWeekly = shared.dualMetrics({ 42, { label = "Weekly", percent = 90, window_secs = 604800 } })
assert(malformedShort == nil and malformedWeekly.percent == 90,
    "dualMetrics should discard malformed entries before choosing a window")
local onlyMalformedShort, onlyMalformedWeekly = shared.dualMetrics({ 42 })
assert(onlyMalformedShort == nil and onlyMalformedWeekly == nil,
    "dualMetrics should not return a scalar metric")

local reorderedModels = shared.modelHeadlines({ id = "antigravity", metrics = {
    { label = "Gemini", percent = 90, window_secs = 604800 },
    { label = "Gemini", percent = 20, window_secs = 18000 },
} })
assert(#reorderedModels == 1 and reorderedModels[1].metric.percent == 20,
    "Antigravity headline should use the session window when weekly arrives first")

local balanceDeepseek = {
    id = "deepseek", status = "ready", stale = false, metrics = {},
    sections = {
        { type = "spacer" },
        { type = "text", label = "Balance", value = "$2.90" },
        { type = "block", label = "Breakdown", body = { "granted $0.00 · topped-up $2.90" } },
    },
}
assert(shared.balanceText(balanceDeepseek) == "$2.90",
    "a balance section should surface as the capsule reading")

local balanceNous = {
    id = "nous", status = "ready", stale = false, metrics = {},
    sections = {
        { type = "text", label = "Subscription credits", value = "0.00 remaining" },
        { type = "text", label = "Top-up credits", value = "8.19 remaining" },
        { type = "text", label = "Total usable credits", value = "8.19" },
        { type = "text", label = "Renews", value = "25d 20h" },
    },
}
assert(shared.balanceText(balanceNous) == "8.19",
    "total usable credits should win over the reset countdown")
assert(shared.balanceText({ id = "nous", metrics = {}, sections = {
    { type = "text", label = "Top-up credits", value = "8.19 remaining" },
} }) == "8.19 remaining", "a lone credit line is still a balance")
assert(shared.balanceText(usageEntry("openai", 12)) == nil,
    "a percentage provider must keep its metric and report no balance text")
assert(shared.balanceText({ id = "deepseek", metrics = {}, sections = {
    { type = "text", label = "Balance", value = "credentials error: no API key" },
} }) == nil, "an error line is not a balance")

assert(type(shared.metricWindow) == "function", "quota window classifier must exist")
assert(shared.metricWindow({ window_secs = 2592000, label = "Weekly" }) == "monthly", "duration must distinguish month from week")
assert(shared.metricWindow({ label = "Codex weekly" }) == "weekly", "label-only weekly quota")
assert(shared.metricWindow({ window_secs = 10800 }) == "session", "short sessions remain selectable")
assert(shared.metricWindow({ label = "Monthly" }) == "monthly", "label-only monthly quota")
assert(shared.windowMetric({ { label = "Weekly", percent = 40 } }, "monthly") == nil, "absent pinned windows must not fall back")
assert(shared.displayPercent({ percent = 25 }, "remaining") == 75, "remaining complements consumption")
assert(shared.displayPercent({ percent = 125 }, "remaining") == 0, "over-quota remaining stops at zero")
assert(shared.displayPercent({}, "remaining") == nil, "missing quota never becomes remaining 100")
assert(shared.displayPercent({ percent = "bad" }, "used") == nil, "invalid quota never becomes zero")

assert(shared.capsuleMetric({ metrics = "invalid" }, "weekly") == nil,
       "an explicit window must reject malformed metric collections without crashing")
assert(shared.capsuleMetric({ metrics = 42 }, "monthly") == nil,
       "numeric metric collections must not crash explicit window selection")

-- A model-specific exhausted pool does not exhaust the provider's shared quota.
local sharedSession = { label = "Gemini", percent = 55, window_secs = 18000 }
local sharedWeek = { label = "Gemini", percent = 39, window_secs = 604800 }
local argonPool = { label = "Gemini 4 Argon", percent = 100, window_secs = 604800,
    reset_at = "2026-10-24T12:00:00Z", model_pool = true }
local pooled = { id = "antigravity", metrics = { argonPool, sharedSession, sharedWeek } }
assert(shared.headline(pooled) == sharedSession,
    "a full Argon pool must not replace usable shared quota in the provider headline")
assert(shared.capsuleMetric(pooled, "weekly") == sharedWeek,
    "explicit weekly selection must choose the shared weekly quota")
local pooledShort, pooledWeek = shared.dualMetrics(pooled.metrics)
assert(pooledShort == sharedSession and pooledWeek == sharedWeek,
    "provider gauges must use shared windows when model-specific pools are present")
local modelRows = shared.modelHeadlines(pooled)
assert(modelRows[1].displayName == "Gemini 4 Argon" and modelRows[1].metric == argonPool
    and modelRows[1].blockingMetric == argonPool,
    "a model pool retains its name, full usage and reset in its own row")
assert(shared.headline({ id = "antigravity", metrics = { argonPool } }) == argonPool,
    "a pool-only response must remain readable")
assert(shared.capsuleMetric({ metrics = { argonPool } }, "session") == argonPool,
    "an exhausted pool still blocks its own row when a window is selected")
sharedWeek.percent = 100
assert(shared.headline(pooled) == sharedWeek, "an exhausted shared quota still blocks the provider")
assert(shared.capsuleMetric({ metrics = { sharedSession, argonPool } }, "weekly") == nil,
    "a model pool must not fill a missing shared pinned window")

local money = { headline = "value", value = "$12.50", percent = 75 }
assert(shared.metricText(money, "used") == "$12.50"
    and shared.metricText(money, "remaining") == "$12.50",
    "a monetary headline must stay an amount regardless of percentage direction")
assert(shared.metricText({ headline = "value", percent = 75 }, "used") == "—",
    "missing headline amount cannot silently become a percentage")
assert(shared.metricText({ headline = "value", value = "  " }, "used") == "—",
    "empty headline amount is missing data")
assert(shared.metricText({ percent = 25 }, "used") == "25%"
    and shared.metricText({ percent = 25 }, "remaining") == "75%",
    "legacy percent metrics retain used and remaining readings")
assert(shared.providerGlyph("custom", "openai") == shared.providerGlyph("openai"),
    "a custom provider can borrow a known local mark")
assert(shared.providerGlyph("openai", "../../evil.svg") == shared.providerGlyph("openai"),
    "untrusted brands cannot load files or replace the known fallback")
assert(shared.providerGlyph("unknown", "evil") == "brain",
    "unknown custom brands keep the generic mark")
assert(shared.providerDashboard("custom", "openai") == nil,
    "borrowing an icon must never borrow an unrelated account dashboard")

-- CLI 1.45+ keeps Synthetic's printed precision and declares its own reading.
local regenerating = { percent = 30, percent_precise = 30.6, reading = "left", regen = "2%" }
for _, display in ipairs({ "used", "remaining" }) do
    assert(shared.metricText(regenerating, display) == "69.4%", "refilling budgets always print what remains")
    assert(shared.displayPercent(regenerating, display) == 70, "meters use the CLI's integer reading")
end
assert(shared.metricText({ percent = 30, percent_precise = 30.625 }, "remaining") == "69.38%",
    "printed precision is rounded without floating point tails")
for _, invalid in ipairs({ 0/0, math.huge, -math.huge, "invalid" }) do
    assert(shared.metricText({ percent = 30, percent_precise = invalid }, "used") == "30%",
        "malformed optional precision falls back to the legacy percent")
end
assert(shared.metricText({ percent = 30, reading = "unknown" }, "used") == "30%",
    "unknown future reading modes retain the user's setting")
assert(shared.metricText({ headline = "value", value = "$3.00", percent = 30,
    percent_precise = 30.6, reading = "left" }, "remaining") == "$3.00",
    "provider reading overrides never invert money")
assert(shared.providerGlyph("droid@work") == "robot", "Droid uses its own provider metadata")
assert(shared.providerGlyph("deeprelay") == "route", "DeepRelay uses its own provider metadata")

-- Priorities preserve CLI order and resolve named accounts against real entries.
local priorityReport = { entries = {
    { id = "openai@work", display_name = "Codex work", status = "ready" },
    { id = "anthropic", display_name = "Claude", status = "ready" },
}, ranking = {
    { entry_id = "anthropic", status = "on_track", unused_percent = 0 },
    { entry_id = "openai@work", status = "priority", unused_percent = 61,
      remaining_percent = 80, reset_at = "2026-10-17T16:00:00Z", urgent = true },
    { entry_id = "missing", status = "priority", name = "Injected account" },
    { entry_id = "openai@work", status = "priority", unused_percent = 99 },
}, recommendation = { entry_id = "openai@work" } }
assert(type(shared.priorities) == "function", "shared priorities model should exist")
local priorityRows = shared.priorities(priorityReport)
assert(#priorityRows == 2 and priorityRows[1].entry.id == "anthropic"
    and priorityRows[2].entry.id == "openai@work", "keep CLI order, ignore unknown and duplicate accounts")
assert(priorityRows[2].recommended and priorityRows[2].unused_percent == 61,
    "only the CLI recommendation names the suggested account")
assert(shared.priorities({ entries = {}, ranking = "broken" }) == nil,
    "unsupported or malformed priorities remain distinguishable from an empty list")
priorityReport.ranking[2].unused_percent = 0/0
priorityReport.ranking[2].remaining_percent = math.huge
priorityRows = shared.priorities(priorityReport)
assert(priorityRows[2].unused_percent == nil and priorityRows[2].remaining_percent == nil,
    "non-finite quota values must not reach the UI")
priorityReport.entries[1].stale = true
assert(not shared.priorities(priorityReport)[2].recommended, "old account readings cannot be suggested as fresh")

-- Malformed reset timestamps never crash a surface or normalize into another date.
for _,stamp in ipairs({
    '99999999999999999999-01-01T00:00:00Z', '2026-99-99T99:99:99Z',
    '2026-02-30T00:00:00Z', '2026-01-01T24:00:00Z',
    '2026-01-01T00:00:00+25:00', '2026-01-01T00:00:00junk',
}) do
    local ok,value=pcall(shared.parseIso,stamp)
    assert(ok and value==nil, 'malformed timestamp must be missing data: '..stamp)
end
assert(shared.parseIso('2026-01-01T03:00:00+03:00')==1767225600,
    'RFC3339 offsets must not move the announced reset by hours')
assert(shared.parseIso('2025-12-31T21:00:00-03:00')==1767225600,
    'negative offsets and date rollover represent the same instant')

priorityReport.entries[1].stale=false
priorityReport.ranking[2].reset_at="2026-10-16T15:59:00Z"
assert(not shared.priorities(priorityReport)[2].recommended
    and shared.priorities(priorityReport)[2].expired,
    "a passed reset must be confirmed before the account is suggested again")

-- CLI 1.49+ retains usable API-key snapshots after a rejected request.
local cachedMistral = { id = "mistral", status = "ready", stale = true,
    fetched_at = "2026-10-16T15:00:00Z", metrics = { { label = "Vibe budget", percent = 35 } },
    sections = { { type = "text", label = "HTTP 403", value = "authentication rejected" } } }
assert(#shared.entries({ entries = { cachedMistral } }) == 1,
    "a dated CLI cache must stay visible after an API-key auth failure")
assert(not shared.unavailable(cachedMistral), "cached budgets remain usable as old readings")
local cachedWallet = { id = "deeprelay", status = "ready", stale = true,
    fetched_at = "2026-10-16T15:00:00Z", metrics = {}, sections = {
        { type = "text", label = "Balance", value = "$12.50" },
        { type = "text", label = "HTTP 401", value = "authentication rejected" } } }
assert(#shared.entries({ entries = { cachedWallet } }) == 1
    and shared.balanceText(cachedWallet) == "$12.50", "a cached PAYG wallet must keep its balance")
cachedWallet.status = "error"
assert(shared.unavailable(cachedWallet), "an outright failure must not revive a cached wallet")
cachedMistral.fetched_at = nil
assert(shared.unavailable(cachedMistral), "an undated rejected reading must remain unavailable")
assert(shared.providerGlyph("mistral") ~= "brain", "Mistral needs a provider glyph")
assert(shared.providerDashboard("mistral@work") == "https://console.mistral.ai/",
    "Mistral accounts open the fixed provider dashboard")

-- Repeated dates avoid conversions; eviction never changes the UTC result.
do
    local stamp = "2031-01-01T00:00:00Z"
    local first = shared.parseIso(stamp)
    local before = dateConversions
    assert(shared.parseIso(stamp) == first and dateConversions == before,
        "a repeated timestamp must reuse its parsed result")
    for index = 1, 140 do
        local expected = 1988150400 + index * 60
        local value = os.date("!%Y-%m-%dT%H:%M:%SZ", expected)
        assert(shared.parseIso(value) == expected, "cache eviction must preserve UTC dates")
    end
    before = dateConversions
    assert(shared.parseIso(stamp) == first and dateConversions > before,
        "the bounded timestamp cache must evict old entries without changing their value")
    assert(shared.parseIso("not a timestamp") == nil, "cache use must preserve input validation")
end

-- Sorting evaluates each account's headline once and keeps stable ties.
do
    local original = shared.headline
    local calls = 0
    shared.headline = function(entry)
        calls = calls + 1
        return original(entry)
    end
    local entries = {}
    for index = 1, 12 do
        entries[index] = {id="openai@" .. index,status="ready",metrics={{percent=50}}}
    end
    local sorted = shared.entries({entries=entries})
    assert(calls == #entries, "sorting must not recompute headlines inside comparisons")
    for index, entry in ipairs(sorted) do assert(entry == entries[index], "equal quotas must keep CLI order") end
    shared.headline = original
end
do
    assert(shared.cornerRadius(10) == 10, "hosts without a settings getter retain the base radius")
    for _, case in ipairs({{0,0},{0.2,2},{1,10},{1.5,15},{-1,0},{"invalid",10},{math.huge,10}}) do
        noctalia.getSetting = function(key)
            assert(key == "shell.corner_radius_scale")
            return case[1]
        end
        assert(shared.cornerRadius(10) == case[2], "corner radius must safely follow shell scale")
    end
    noctalia.getSetting = nil
end

-- parseIso runs for every reset_at and fetched_at on every bar tick, so results
-- are memoized. A cached answer must match a fresh parse and skip os.time.
do
    local realTime = clock.time
    local timeCalls = 0
    clock.time = function(...)
        timeCalls = timeCalls + 1
        return realTime(...)
    end

    local stamp = "2024-07-10T12:00:00Z"
    local first = shared.parseIso(stamp)
    timeCalls = 0
    local second = shared.parseIso(stamp)
    assert(second == first and second == 1720612800, "a cached timestamp must parse to the same instant")
    assert(timeCalls == 0, "a cached timestamp must not reach os.time again, got " .. timeCalls .. " calls")

    -- Malformed stamps are not cached as a value: they stay missing data.
    assert(shared.parseIso("2026-02-30T00:00:00Z") == nil, "malformed stamps stay nil")
    assert(shared.parseIso("2026-02-30T00:00:00Z") == nil, "malformed stamps stay nil when repeated")

    -- Fill past the 128-entry bound: the cache resets instead of growing, and
    -- every answer after the reset is still a correct parse.
    local base = 1767225600 -- 2026-01-01T00:00:00Z
    for minute = 0, 299 do
        local value = string.format("2026-01-01T%02d:%02d:00Z", math.floor(minute / 60), minute % 60)
        assert(shared.parseIso(value) == base + minute * 60, "wrong instant while filling the cache: " .. value)
    end
    timeCalls = 0
    assert(shared.parseIso(stamp) == 1720612800, "an evicted timestamp must parse again correctly")
    assert(timeCalls > 0, "the cache must have been bounded and evicted the oldest batch")
    for minute = 0, 299 do
        local value = string.format("2026-01-01T%02d:%02d:00Z", math.floor(minute / 60), minute % 60)
        assert(shared.parseIso(value) == base + minute * 60, "wrong instant on a second pass: " .. value)
    end

    clock.time = realTime
end

io.write("ok: shared timestamps, availability, and provider order\n")
