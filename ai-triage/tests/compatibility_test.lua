-- Contract regressions for ai-usagebar v1.44.0 (schema_version = 1).
-- An optional Lua document, emitted by check_ai_usagebar.py --live, exercises
-- the same service -> state -> bar/panel path with the installed CLI's output.
local function source(path)
    local f = assert(io.open(path))
    local text = f:read("*a")
    f:close()
    return text
end

local function clone(value)
    if type(value) ~= "table" then return value end
    local out = {}
    for k, v in pairs(value) do out[k] = clone(v) end
    return out
end

local function host(report, config, shuvDocument)
    local values, watchers, runs, logs = { report = report }, {}, {}, {}
    local bar, tooltip, tree
    local noctalia = {
        getConfig = function(key) return (config or {})[key] end,
        nowMs = function() return 5000 end,
        setUpdateInterval = function() end,
        string = { trim = function(v) return tostring(v):match("^%s*(.-)%s*$") end },
        tr = function(key) return key end,
        commandExists = function() return false end,
        formatTime = function(fmt, at) return os.date(fmt, at) end,
        timeFormat = function() return "%H:%M" end,
        log = function(message) logs[#logs + 1] = message end,
        togglePanel = function() end,
        json = { decode = function(raw) return clone(raw == "shuvquota" and shuvDocument or report) end },
        http = function(request, callback)
            runs[#runs + 1] = { request = request, callback = callback }
            return true
        end,
        runAsync = function(command, callback, timeout)
            runs[#runs + 1] = { command = command, callback = callback, timeout = timeout }
            return true
        end,
        runStream = function(command, onLine)
            runs[#runs + 1] = { command = command, onLine = onLine,
                callback = function(result)
                    if result.stdout and result.stdout ~= "" then onLine(result.stdout) end
                    if result.stderr and result.stderr ~= "" then onLine(result.stderr) end
                    onLine("__AI_TRIAGE_EXIT__" .. tostring(result.timedOut and 124 or result.exitCode or 0))
                end }
            return true
        end,
        state = {
            get = function(key) return values[key] end,
            set = function(key, value)
                values[key] = value
                for _, callback in ipairs(watchers[key] or {}) do callback(value) end
            end,
            watch = function(key, callback)
                watchers[key] = watchers[key] or {}
                table.insert(watchers[key], callback)
            end,
        },
    }
    local ui = setmetatable({}, { __index = function(_, kind)
        return function(props, children) return { kind = kind, props = props, children = children } end
    end })
    local env = setmetatable({ noctalia = noctalia, ui = ui,
        barWidget = {
            render = function(node) bar = node end,
            setTooltip = function(rows) tooltip = rows end,
            setVisible = function() end,
            isVertical = function() return false end,
        },
        panel = {
            render = function(node) tree = node end,
            setWantsSecondTicks = function() end,
        },
    }, { __index = _G })
    local shared = assert(load(source("shared.luau"), "shared", "t", env))()
    env.require = function(path)
        if path == "./shared.luau" then return shared end
        assert(path == "./shuvquota.luau")
        return assert(load(source("shuvquota.luau"), "shuvquota", "t", env))()
    end
    return {
        env = env, shared = shared, values = values, runs = runs, logs = logs,
        load = function(path) assert(load(source(path), path, "t", env))() end,
        tooltip = function() return tooltip end,
        tree = function() return tree end,
        bar = function() return bar end,
    }
end

local function hasText(node, text)
    if type(node) ~= "table" then return false end
    if node.props and node.props.text == text then return true end
    for _, child in ipairs(node.children or {}) do
        if hasText(child, text) then return true end
    end
    return false
end

local function metric(label, percent, window)
    return { label = label, percent = percent, value = percent .. "%", headline = "percent",
        severity = "low", window_secs = window,
        reset_at = os.date("!%Y-%m-%dT%H:%M:%SZ", os.time() + (window or 18000)) }
end

if arg[1] == "--query-command" then
    local h = host(nil)
    h.load("service.luau")
    io.write(h.runs[1].command)
    return
end

local weekly = metric("Codex weekly", 69, 604800)
local partial = { schema_version = 1, entries = {
    { id = "openai", display_name = "Codex", status = "ready", metrics = { weekly },
        sections = { { type = "text", label = "Codex 5h", value = "Not reported" } } },
} }
local h = host(partial, { vendor = "openai" })
h.load("bar.luau")
assert(h.tooltip()[1].value == "69%", "a weekly-only tooltip must not contain nil or a fake session")
h.load("panel.luau")
h.env.onOpen()
assert(hasText(h.tree(), "Not reported"), "missing quota is not an offline provider")
assert(not hasText(h.tree(), "Offline"), "partial ready reports must stay online")

-- Droid reuses the common schema: Standard windows precede monthly/Core
-- details. Pinning it must keep its identity without selecting another vendor.
local droidSession = metric("5-hour quota", 20, 18000)
local droidWeekly = metric("Weekly quota", 40, 604800)
local droidMonthly = metric("Monthly quota", 60, 2592000)
local droid = { id = "droid", name = "Droid", display_name = "Droid", status = "ready",
    metrics = { droidSession, droidWeekly, droidMonthly },
    sections = {
        { type = "text", label = "Standard", value = "" },
        { type = "metric", label = "5-hour quota", percent = 20, value = "20%", window_secs = 18000 },
        { type = "metric", label = "Weekly quota", percent = 40, value = "40%", window_secs = 604800 },
        { type = "metric", label = "Monthly quota", percent = 60, value = "60%", window_secs = 2592000 },
        { type = "text", label = "Droid Core", value = "not used yet" },
        { type = "text", label = "Extra usage balance", value = "$12.50" },
    },
}
h = host({ schema_version = 1, entries = { partial.entries[1], droid } }, { vendor = "droid" })
assert(h.shared.providerGlyph("droid") == "robot", "Droid needs a provider glyph")
assert(h.shared.providerDashboard("droid") == "https://app.factory.ai/", "Droid opens Factory")
assert(h.shared.providerGlyph("deeprelay") == "route", "DeepRelay needs a provider glyph")
assert(h.shared.providerDashboard("deeprelay") == "https://deeprelay.ai/cloud/api-keys", "DeepRelay opens dashboard")
h.load("bar.luau")
assert(h.tooltip()[1].key == "Droid" and h.tooltip()[1].value == "20% / 40%",
    "a pinned Droid capsule must show its Standard 5h/weekly quotas")
h.load("panel.luau")
h.env.onOpen()
assert(hasText(h.tree(), "Droid"), "Droid must render in the triage panel")
h.load("service.luau")
h.runs[1].callback({ exitCode = 0, stdout = "{}" })
assert(h.values.error.code == "" and h.values.polling == false,
    "the poller must publish Droid through the common schema without errors")

local money = metric("Spend", 25, 604800)
money.headline, money.value = "value", "$5 / $20"
h = host({ entries = { { id = "anthropic_api", status = "ready", metrics = { money } } } },
    { vendor = "anthropic_api", visualization = "none" })
h.load("bar.luau")
assert(hasText(h.bar(), "$5 / $20"), "headline=value must show the amount on the bar")
assert(h.tooltip()[1].value == "$5 / $20", "the tooltip must agree with headline=value")

local venice = { id = "venice", display_name = "Venice", status = "ready", metrics = {}, sections = {
    { type = "text", label = "USD balance", value = "$50.23" },
    { type = "text", label = "DIEM", value = "100.023" },
    { type = "text", label = "Bundled credits", value = "2.125" },
    { type = "text", label = "API access", value = "Blocked" },
} }
h = host({ entries = { venice } }, { vendor = "venice" })
h.load("bar.luau")
assert(h.shared.providerGlyph(venice.id) == "wallet"
    and h.shared.providerDashboard(venice.id) == "https://venice.ai/settings/api")
assert(h.shared.headline(venice) == nil and hasText(h.bar(), "$50.23") and h.tooltip()[1].value == "$50.23",
    "Venice must show its USD balance without fabricating a usage quota")

local bf16 = { id = "bf16", display_name = "BF16", status = "ready", metrics = {}, sections = {
    { type = "text", label = "Available balance", value = "$42.50" },
    { type = "text", label = "Reserved balance", value = "$1.25" },
    { type = "text", label = "Tier", value = "Pro" },
    { type = "text", label = "Concurrency", value = "2/10" },
} }
h = host({ entries = { bf16 } }, { vendor = "bf16" })
h.load("bar.luau")
assert(h.shared.providerGlyph(bf16.id) == "wallet"
    and h.shared.providerDashboard(bf16.id) == "https://bf16.ai/")
assert(h.shared.headline(bf16) == nil and hasText(h.bar(), "$42.50") and h.tooltip()[1].value == "$42.50",
    "BF16 must show its available USD balance without fabricating a usage quota")
assert(h.shared.diagnostic({ id = "bf16", status = "error", error = "HTTP 401: unauthorized" }).actionKey
    == "ui.diagnostic.action.missing_key", "BF16 auth failures must suggest checking the API key")

local openkodoSession = metric("Session (5h)", 35, 18000)
local openkodoWeekly = metric("Weekly (7d)", 62, 604800)
local openkodoMonthly = { label = "Monthly", percent = 48, value = "48%", headline = "percent",
    severity = "low", reset_at = os.date("!%Y-%m-%dT%H:%M:%SZ", os.time() + 1296000) }
local openkodo = { id = "openkodo", name = "OpenKodo", display_name = "OpenKodo", status = "ready",
    brand = "openkodo", brand_color = "#4f46e5",
    metrics = { openkodoSession, openkodoWeekly, openkodoMonthly },
    sections = {
        { type = "metric", label = "Session (5h)", percent = 35, value = "35%", window_secs = 18000 },
        { type = "metric", label = "Weekly (7d)", percent = 62, value = "62%", window_secs = 604800 },
        { type = "metric", label = "Monthly", percent = 48, value = "48%" },
        { type = "text", label = "Est. 5h requests (model-a)", value = "120" },
    },
}
h = host({ schema_version = 1, entries = { partial.entries[1], openkodo } }, { vendor = "openkodo" })
assert(h.shared.providerGlyph(openkodo.id) == "code"
    and h.shared.providerDashboard(openkodo.id) == "https://openkodo.ai/")
assert(h.shared.diagnostic({ id = "openkodo", status = "error", error = "HTTP 401: unauthorized" }).actionKey
    == "ui.diagnostic.action.missing_key", "OpenKodo auth failures must suggest checking the API key")
h.load("bar.luau")
assert(h.tooltip()[1].key == "OpenKodo" and h.tooltip()[1].value == "35% / 62%",
    "a pinned OpenKodo capsule must show its 5h and weekly plan quotas ahead of monthly")
h.load("panel.luau")
h.env.onOpen()
assert(hasText(h.tree(), "OpenKodo"), "OpenKodo must render in the triage panel")

local spendOnly = { label = "Individual limit", percent = 45, value = "45%", headline = "percent",
    severity = "low", reset_at = os.date("!%Y-%m-%dT%H:%M:%SZ", os.time() + 864000) }
h = host({ entries = { { id = "openai", display_name = "Codex", status = "ready",
    metrics = { spendOnly } } } }, { vendor = "openai" })
h.load("bar.luau")
assert(hasText(h.bar(), "45%") and h.tooltip()[1].value == "45%",
    "Codex Business accounts reporting only an individual spending limit must render cleanly")
local s1, w1 = h.shared.dualMetrics({ metric("Codex 5h", 15, 18000), weekly, spendOnly })
assert(s1.label == "Codex 5h" and w1.label == "Codex weekly",
    "an additional Codex individual spending limit must not displace 5h/weekly windows")

local renamedPool = { id = "antigravity@work", metrics = {
    metric("Gemini", 20, 18000), metric("Gemini", 40, 604800),
    metric("Third-party models", 60, 18000), metric("Third-party models", 100, 604800),
} }
h = host(nil, { gearing_claude_oss = 3.5 })
local thirdParty = h.shared.collectModelItems({ renamedPool })[2]
assert(thirdParty.providerId == "claude-oss@work" and thirdParty.weeklyMetric.percent == 100)
assert(h.shared.modelTelemetryKey(thirdParty.providerId, thirdParty.name) == "claude-oss@work")
assert(h.shared.getModelGearing(thirdParty.providerId, thirdParty.name) == 3.5)
assert(h.shared.kickstartTarget(thirdParty) == nil
    and h.shared.kickstartTarget("antigravity", "Third-party models") == "claude-oss")
h = host(nil, { hidden_services = "claude-oss" })
assert(#h.shared.collectModelItems({ renamedPool }) == 1 and h.shared.headline(renamedPool).label == "Gemini",
    "legacy hidden-services settings must cover the renamed pool across accounts")

local named = { entries = {
    { id = "antigravity@aaa", display_name = "Antigravity · a***", status = "ready",
        metrics = { metric("Gemini", 10, 18000), metric("Gemini", 20, 604800) } },
    { id = "antigravity@bbb", display_name = "Antigravity · b***", status = "ready",
        metrics = { metric("Gemini", 40, 18000), metric("Gemini", 60, 604800) } },
} }
h = host(named, { vendor = "gemini", account = "bbb" })
h.load("bar.luau")
assert(h.tooltip()[1].value == "40% / 60%", "a model capsule must select its named account")
local models = h.shared.collectModelItems(named.entries)
assert(models[1].providerId == "gemini@aaa" and models[2].providerId == "gemini@bbb",
    "split Antigravity models must keep their account identity")
assert(h.shared.modelTelemetryKey("openai@work", "Codex") ~= h.shared.modelTelemetryKey("openai", "Codex"),
    "calibration must not mix account quotas")
assert(h.shared.getModelGearing("openai@work", "Codex") == h.shared.getModelGearing("openai", "Codex"),
    "named accounts must inherit provider gearing defaults")
h.load("service.luau")
assert(h.runs[1].command:find("timeout --kill-after=5s 180s", 1, true),
    "cold agy startup must use a bounded stream beyond the host's 60s async cap")
h.runs[1].callback({ exitCode = 0, stdout = "{}" })
assert(#h.runs == 1, "a named statusline reading must not trigger a default-account agy query")

-- The shell wrapper always reports how the stream finished. A timed-out
-- command must not publish even a complete-looking document from stdout.
h = host(partial)
h.load("service.luau")
h.runs[1].callback({ timedOut = true, stdout = "{}" })
assert(h.values.error.code == "timed_out" and h.values.polling == false,
    "stream deadlines must clear in-flight state and reject incomplete reads")
h = host(nil)
h.load("service.luau")
h.runs[1].callback({ exitCode = 127, stderr = "ai-usagebar: not found" })
assert(h.values.error.code == "not_installed", "stream command failures must preserve install diagnostics")
h = host(partial)
h.env.noctalia.runStream = function() return false end
h.load("service.luau")
assert(h.values.error.code == "spawn_failed" and h.values.polling == false,
    "stream spawn refusal must not leave the poller busy")

h = host(named)

local credits = { id = "openai", display_name = "Codex", metrics = { weekly },
    reset_credits = { available = 0, credits = {} },
    sections = { { type = "block", label = "Reset credits", body = { "None available" } } } }
assert(#h.shared.collectResetCredits({ credits }) == 0, "available=0 must not create a credit card")
credits.reset_credits = { available = 2, credits = {} }
local collected = h.shared.collectResetCredits({ credits })
assert(#collected == 1 and collected[1].expiresAt == math.huge, "count-only credits have no invented expiry")
local plan, stats = h.shared.analyzeResetCredits({ credits })
assert(stats.openai.earliestExpiry == nil and plan.creditAdvice.openai.status == "hold",
    "unknown credit expiration must not invent a claim deadline")
local work = clone(credits)
work.id, work.display_name = "openai@work", "Codex · work"
local _, accountStats = h.shared.analyzeResetCredits({ credits, work })
assert(accountStats.openai and accountStats["openai@work"], "reset inventories must remain per account")
credits.reset_credits = { available = 1, credits = {
    { expires_at = os.date("!%Y-%m-%dT%H:%M:%SZ", os.time() + 86400) } } }
credits.metrics = {}
plan = h.shared.analyzeResetCredits({ credits })
assert(plan.creditAdvice.openai.status == "hold", "partial reports must not invent weekly reset advice")

local stale = { entries = { { id = "anthropic", display_name = "Claude", status = "ready", stale = true,
    metrics = { metric("Session (5h)", 25, 18000) },
    sections = { { type = "text", label = "HTTP 429", value = "Rate limited" } } } } }
h = host(stale, { vendor = "anthropic" })
h.load("bar.luau")
assert(h.tooltip()[1].value == "ui.diagnostic.cause.rate_limited"
    and h.tooltip()[2].value == "ui.diagnostic.action.rate_limited"
    and h.tooltip()[3].value == "HTTP 429: Rate limited",
    "the failed query must show a cause, an action and its original detail")

-- Future collector grants appear as information without becoming available credits.
local scheduled = assert(loadfile("tests/fixtures/shuvquota_2.lua"))()
scheduled.generatedAt = os.date("!%Y-%m-%dT%H:%M:%SZ")
local futureGrant = scheduled.providers[2].accounts[1].extras[2].reset
futureGrant.startsAt = os.date("!%Y-%m-%dT%H:%M:%SZ", os.time() + 86400)
futureGrant.expiresAt = os.date("!%Y-%m-%dT%H:%M:%SZ", os.time() + 172800)
h = host(nil)
local scheduledReport = assert(h.env.require("./shuvquota.luau").normalize(scheduled, "test"))
h = host(scheduledReport)
h.load("panel.luau")
h.env.onOpen()
assert(hasText(h.tree(), "Claude · personal · Scheduled resets"))
assert(hasText(h.tree(), "1 Fable reset · from " .. futureGrant.startsAt))
assert(#scheduledReport.entries[2].reset_credits.credits <= 1,
    "scheduled grants must not be spendable")

-- End-to-end rendering with a real report, optionally supplied by the Python
-- runner. The injected decoder hands the CLI document to the actual poller.
if arg[1] then
    local document = assert(loadfile(arg[1]))()
    local isShuvquota = arg[2] == "shuvquota"
    local report = isShuvquota and assert(host({}).env.require("./shuvquota.luau").normalize(document,
        "shuvquota-127-0-0-1-4789")) or document
    assert(report.schema_version == 1, "unexpected usage schema")
    for _, entry in ipairs(report.entries) do
        local vendor, account = entry.id:match("^([^@]+)@(.+)$")
        vendor = vendor or entry.id
        h = host(report, { vendor = vendor, account = account, show_claude_fable = true,
            quota_backend = isShuvquota and "shuvquota" or nil }, isShuvquota and document or nil)
        h.load("bar.luau")
        h.load("panel.luau")
        h.load("service.luau")
        h.runs[1].callback(isShuvquota and { ok = true, status = 200, body = "shuvquota" }
            or { exitCode = 0, stdout = "{}" })
        -- Complete the optional Cloud Code reconciliation without making a
        -- second live call; the external CLI already supplied the report.
        if h.runs[2] then h.runs[2].callback({ exitCode = 1 }) end
        if h.env.onOpen then h.env.onOpen() end
        assert(h.values.error.code == "" and h.values.polling == false, "poller must publish the CLI report")
        assert(h.bar() and h.tree() and #h.tooltip() > 0, "collector entry must render in both surfaces: "
            .. entry.id .. " bar=" .. tostring(h.bar() ~= nil) .. " panel=" .. tostring(h.tree() ~= nil)
            .. " tooltip=" .. tostring(h.tooltip() and #h.tooltip()) .. " " .. table.concat(h.logs, "; "))
    end
end
io.write("ok: provider selection, third-party pools, partial quotas, balances, accounts, reset inventories, timeout and diagnostics\n")
