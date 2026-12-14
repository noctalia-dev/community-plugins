-- Host harness for provider/account selection in bar.luau.

-- Keep exact countdown assertions independent of second boundaries during rendering.
local realTime = os.time
local os = setmetatable({
    time = function(date)
        if date ~= nil then return realTime(date) end
        return 1792166400
    end,
}, { __index = os })

local function read(path)
    local file = assert(io.open(path, "r"))
    local source = file:read("*a")
    file:close()
    return source
end

local function entry(id, displayName, percent)
    return {
        id = id,
        display_name = displayName,
        plan = "Plan",
        status = "ready",
        metrics = {
            {
                label = "Session",
                percent = percent,
                value = tostring(percent) .. "%",
                detail = "",
                severity = "low",
            },
        },
    }
end

local function loadBar(config, report, err)
    local values = {
        report = report,
        error = err or { code = "", detail = "" },
    }
    local rendered, tooltip
    local allocations = {}
    local watchers = {}
    local noctalia = {
        getConfig = function(key) return config[key] end,
        getSetting = function(key)
            assert(key == "shell.corner_radius_scale")
            return config.corner_radius_scale
        end,
        state = {
            get = function(key) return values[key] end,
            set = function(key, value) values[key] = value end,
            watch = function(key, callback) watchers[key] = callback end,
        },
        setUpdateInterval = function() end,
        togglePanel = function() end,
        tr = function(key, args)
            if key == "ui.regenerates_in" and args then return "Regenerates " .. args.amount .. " in " .. args.time end
            if key == "ui.regenerates_at" and args then return "Regenerates " .. args.amount .. " at " .. args.time end
            if key == "ui.hidden_value" then return tostring(args.count) .. " provider(s)" end
            if key == "ui.not_configured" then
                return tostring(args.vendor) .. " not configured"
            end
            return key
        end,
        string = {
            trim = function(value) return tostring(value):match("^%s*(.-)%s*$") end,
        },
    }
    local ui = setmetatable({}, {
        __index = function(_, kind)
            return function(props, children)
                allocations[kind] = (allocations[kind] or 0) + 1
                return { kind = kind, props = props or {}, children = children or {} }
            end
        end,
    })
    local hasOrientation = true
    local barWidget = {
        render = function(node) rendered = node end,
        setTooltip = function(rows) tooltip = rows end,
        isVertical = function() return hasOrientation and config.vertical == true end,
    }
    local sorts = 0
    local measuredTable = setmetatable({ sort = function(...)
        sorts = sorts + 1
        return table.sort(...)
    end }, { __index = table })
    local sharedEnv = setmetatable({ noctalia = noctalia, os = os, table = measuredTable }, { __index = _G })
    local shared = assert(load(read("shared.luau"), "shared", "t", sharedEnv))()
    local projections = 0
    local originalModelHeadlines = shared.modelHeadlines
    shared.modelHeadlines = function(...)
        projections = projections + 1
        return originalModelHeadlines(...)
    end
    local env = setmetatable({
        noctalia = noctalia,
        ui = ui,
        barWidget = barWidget,
        table = measuredTable,
        require = function(path)
            assert(path == "./shared.luau")
            return shared
        end,
    }, { __index = _G })
    assert(load(read("bar.luau"), "bar", "t", env))()
    return {
        env = env,
        values = values,
        rendered = function() return rendered end,
        sorts = function() return sorts end,
        allocations = allocations,
        modelProjections = function() return projections end,
        publishState = function(key, value) values[key] = value; watchers[key](value) end,
        tooltip = function() return tooltip end,
        publish = function(nextReport)
            values.report = nextReport
            if config.callback_snapshot_missing then hasOrientation = false end
            watchers.report(nextReport)
        end,
    }
end

local function containsText(node, wanted)
    if type(node) ~= "table" then return false end
    if type(node.props) == "table" and node.props.text == wanted then return true end
    for _, child in ipairs(node.children or {}) do
        if containsText(child, wanted) then return true end
    end
    return false
end

local function containsGlyph(node, wanted, color)
    if type(node) ~= "table" then return false end
    if type(node.props) == "table" and node.props.name == wanted
        and (color == nil or node.props.color == color) then return true end
    for _, child in ipairs(node.children or {}) do
        if containsGlyph(child, wanted, color) then return true end
    end
    return false
end

local agyFailureReport = { entries = { {
    id = "antigravity", status = "ready",
    metrics = { { label = "Gemini", percent = 40, window_secs = 18000 } },
} } }
local healthyModel = loadBar({ }, agyFailureReport)
local failedModel = loadBar({ }, agyFailureReport, { code = "timed_out", detail = "" })
assert(containsGlyph(healthyModel.rendered(), "brand-google"),
       "a healthy Antigravity model should keep its normal glyph color")
assert(containsGlyph(failedModel.rendered(), "brand-google", "error"),
       "a whole-report failure must flag the existing Antigravity model glyph")

local namedReport = {
    primary = "openai",
    entries = {
        entry("openai", "Codex", 90),
        entry("openai@work", "Codex · work", 20),
    },
}

local named = loadBar({
    vendor = "openai", account = "work", visualization = "named",
}, namedReport)
assert(named.tooltip()[1].key == "Codex · work", "account should select the matching named entry")
assert(containsText(named.rendered(), "Codex · work"), "named layout must distinguish a named account")
named.env.onClick()
assert(named.values.selected == "openai@work", "panel should open on the named account")

local function clickProvider(node)
    if node.props and node.props.key == "provider-click-openai@work" then node.props.onClick(); return true end
    for _, child in ipairs(node.children or {}) do if clickProvider(child) then return true end end
    return false
end
assert(clickProvider(named.rendered()) and named.values.selected == "openai@work" and named.values.bar_detail == false,
    "overview setting must apply when clicking the provider")

local default = loadBar({
    vendor = "openai", account = "", visualization = "none",
}, namedReport)
assert(default.tooltip()[1].key == "Codex", "an empty account should keep the default provider entry")

local malformedEntry = entry("openai", "Codex", 50)
malformedEntry.metrics = { 42 }
local malformedOk = pcall(loadBar, {
    vendor = "openai", account = "", visualization = "none",
}, { entries = { malformedEntry } })
assert(malformedOk, "malformed metrics should render as an empty reading")

local missing = loadBar({
    vendor = "openai", account = "missing", visualization = "none",
}, namedReport)
assert(missing.tooltip()[1].value == "openai@missing not configured",
    "a missing account should name the full entry id")

local auto = loadBar({
    vendor = "auto", account = "work", visualization = "none",
}, {
    primary = "openai",
    entries = {
        entry("anthropic", "Claude", 10),
        entry("openai@work", "Codex · work", 80),
    },
})
assert(auto.tooltip()[1].key == "Codex · work", "auto should ignore account and keep ranking by usage")

local primary = loadBar({
    vendor = "auto", account = "", visualization = "none",
}, {
    primary = "openai",
    entries = {
        entry("anthropic", "Claude", 50),
        entry("openai@work", "Codex · work", 50),
    },
})
assert(primary.tooltip()[1].key == "Codex · work",
    "primary provider should break a tie for a named account")

local sameProvider = loadBar({
    vendor = "auto", account = "", visualization = "none",
}, {
    primary = "openai",
    entries = {
        entry("openai@alpha", "Codex · alpha", 50),
        entry("openai@zeta", "Codex · zeta", 50),
    },
})
assert(sameProvider.tooltip()[1].key == "Codex · alpha",
    "named accounts of the same primary provider should keep lexical order")

-- Unavailable providers leave the bar after a failed report.
local function downEntry(id, displayName, percent)
    local down = entry(id, displayName, percent)
    down.sections = {
        { type = "text", label = "Warning",
          value = "credentials error: Antigravity: no local server found." },
    }
    return down
end

local dropped = loadBar({
    vendor = "auto", account = "", visualization = "none",
    provider_limit = 3,
}, {
    entries = {
        entry("anthropic", "Claude", 10),
        downEntry("antigravity", "Antigravity", 90),
        entry("openai", "Codex", 20),
    },
})
local names = {}
for _, row in ipairs(dropped.tooltip()) do names[#names + 1] = row.key end
local listed = false
for _, name in ipairs(names) do if name == "Antigravity" then listed = true end end
assert(not listed, "a provider that is down leaves the bar")
-- Dropping an unavailable provider preserves the remaining readings.
assert(names[1] == "Codex" and names[2] == "Claude", "the rest keep their order")

for _, row in ipairs(dropped.tooltip()) do
    assert(row.key ~= "ui.hidden_label", "it is dropped, not hidden behind a +1")
end

local rejected = entry("anthropic", "Claude", 90)
rejected.sections = {
    { type = "text", label = "HTTP 403", value = "authentication rejected" },
}
local withoutRejected = loadBar({
    vendor = "auto", account = "", visualization = "none",
    provider_limit = 2,
}, { entries = { rejected, entry("openai", "Codex", 20) } })
local rejectedRows = withoutRejected.tooltip()
assert(rejectedRows[1].key == "Codex" and #rejectedRows == 2,
       "a terminal provider should leave the bar immediately")

local pinnedDown = loadBar({
    vendor = "antigravity", account = "", visualization = "none",
}, { entries = { downEntry("antigravity", "Antigravity", 90) } })
local pinnedRow = pinnedDown.tooltip()[1]
assert(pinnedRow.key == "Antigravity"
    and pinnedRow.value == "ui.unavailable",
       "a down provider should give a short state; the panel keeps its diagnostic")
assert(not containsText(pinnedDown.rendered(), "90%"),
       "a pinned provider that is down must still withhold its reading")

local namedDown = loadBar({
    vendor = "openai", account = "work", visualization = "none",
}, { entries = { downEntry("openai@work", "Codex · work", 90) } })
assert(namedDown.tooltip()[1].key == "Codex · work",
       "a pinned named account should retain its own failure diagnostic")

-- Primary ties accept provider IDs and named account IDs.
local primaryNamed = loadBar({
    vendor = "auto", account = "", visualization = "none",
}, {
    primary = "openai@work",
    entries = {
        entry("anthropic", "Claude", 50),
        entry("openai@work", "Codex · work", 50),
    },
})
assert(primaryNamed.tooltip()[1].key == "Codex · work",
    "a primary reported as a full account id still breaks the tie")

-- Failures change existing glyph colors without resizing the capsule.
local function glyphColor(node, name)
    if type(node) ~= "table" then return nil end
    if node.kind == "glyph" and node.props.name == name then return node.props.color end
    for _, child in ipairs(node.children or {}) do
        local found = glyphColor(child, name)
        if found ~= nil then return found end
    end
    return nil
end

local function countNodes(node)
    if type(node) ~= "table" then return 0 end
    local total = 1
    for _, child in ipairs(node.children or {}) do total = total + countNodes(child) end
    return total
end

local steadyConfig = { vendor = "openai", account = "", visualization = "none" }
local steadyReport = { entries = { entry("openai", "Codex", 40) } }
local healthy = loadBar(steadyConfig, steadyReport)
local broken = loadBar(steadyConfig, steadyReport, { code = "timed_out", detail = "" })
assert(countNodes(broken.rendered()) == countNodes(healthy.rendered()),
    "a failed read may not add a node to the capsule")
assert(glyphColor(broken.rendered(), "alert-triangle") == nil,
    "no extra glyph widens the capsule on a failed read")
assert(glyphColor(broken.rendered(), "brand-openai") == "error",
    "the failure rides on the colour of the mark already drawn")
assert(glyphColor(healthy.rendered(), "brand-openai") == nil,
    "a healthy read leaves the mark in its identity colour")

local bottleneckBar = loadBar({
    vendor = "openai", account = "", visualization = "none",
}, {
    entries = {
        {
            id = "openai",
            display_name = "Codex",
            plan = "ChatGPT Plus",
            status = "ready",
            metrics = {
                { label = "Codex 5h", percent = 0, reset_at = os.date("!%Y-%m-%dT%H:%M:%SZ", os.time() + 7200), severity = "low", value = "0%" },
                { label = "Codex weekly", percent = 100, reset_at = os.date("!%Y-%m-%dT%H:%M:%SZ", os.time() + 590400), severity = "critical", value = "100%" },
            },
        },
    },
})
assert(containsText(bottleneckBar.rendered(), "6d 20h"),
       "the exhausted weekly window must replace an available session reading with its reset")
assert(not containsText(bottleneckBar.rendered(), "0%"),
       "capsule should not show 0% when weekly limit is 100%")
local bottleneckRows = bottleneckBar.tooltip()
assert(#bottleneckRows == 3
       and bottleneckRows[1].key == "Codex 5h" and bottleneckRows[1].value == "0% · 2h 00m"
       and bottleneckRows[2].key == "Codex weekly" and bottleneckRows[2].value == "100% · 6d 20h",
       "the tooltip shows each quota window with its own percentage and reset countdown")

local agyBar = loadBar({
    vendor = "antigravity", account = "", visualization = "none", panel_view = "provider",
}, {
    entries = {
        {
            id = "antigravity",
            display_name = "Antigravity",
            plan = "Google AI Pro",
            status = "ready",
            metrics = {
                { label = "Gemini", percent = 11, reset_at = os.date("!%Y-%m-%dT%H:%M:%SZ", os.time() + 7200), severity = "low", value = "11%" },
                { label = "Claude & GPT OSS", percent = 0, reset_at = os.date("!%Y-%m-%dT%H:%M:%SZ", os.time() + 3600), severity = "low", value = "0%" },
                { label = "Gemini", percent = 24, severity = "low", value = "24%" },
                { label = "Claude & GPT OSS", percent = 100, reset_at = os.date("!%Y-%m-%dT%H:%M:%SZ", os.time() + 590400), severity = "critical", value = "100%" },
            },
        },
    },
})
assert(containsGlyph(agyBar.rendered(), "brand-google"), "capsule should show Gemini brand glyph")
assert(containsGlyph(agyBar.rendered(), "robot"), "capsule should show robot glyph for Claude & GPT OSS")
assert(glyphColor(agyBar.rendered(), "robot") == nil, "healthy model glyph must inherit the widget icon color")
assert(containsText(agyBar.rendered(), "11%"), "available model should keep its active session percentage")
assert(not containsText(agyBar.rendered(), "100%"), "blocked models must replace their percentage with the reset by default")
assert(not containsText(agyBar.rendered(), "0%"), "blocked model should hide its irrelevant active session percentage")
assert(containsText(agyBar.rendered(), "6d 20h"), "blocked model should show its long-window unlock time")
assert(not containsGlyph(agyBar.rendered(), "clock"), "secondary reset must not repeat a clock glyph per model")
local agyTooltip = agyBar.tooltip()
assert(#agyTooltip == 5, "each dual-window model keeps its rows without inventing missing durations")
assert(agyTooltip[1].key == "Gemini" and agyTooltip[1].value == "11% · 2h 00m"
       and agyTooltip[2].key == "Gemini" and agyTooltip[2].value == "24%",
       "Gemini quotas with unknown durations retain their model labels and resets")
assert(agyTooltip[3].key == "Claude & GPT OSS" and agyTooltip[3].value == "0% · 1h 00m"
       and agyTooltip[4].key == "Claude & GPT OSS" and agyTooltip[4].value == "100% · 6d 20h",
       "the full model name and both window resets survive without eliding")

local normalAgyBar = loadBar({
    vendor = "antigravity", account = "", visualization = "none",
}, {
    entries = {
        {
            id = "antigravity",
            display_name = "Antigravity",
            plan = "Google AI Pro",
            status = "ready",
            metrics = {
                { label = "Gemini", percent = 11, severity = "low", value = "11%" },
                { label = "Claude & GPT OSS", percent = 0, severity = "low", value = "0%" },
                { label = "Gemini", percent = 43, severity = "low", value = "43%" },
                { label = "Claude & GPT OSS", percent = 78, severity = "high", value = "78%" },
            },
        },
    },
})
assert(containsGlyph(normalAgyBar.rendered(), "brand-google"), "capsule should show Gemini brand glyph")
assert(containsGlyph(normalAgyBar.rendered(), "robot"), "capsule should show robot glyph for Claude & GPT OSS")
assert(containsText(normalAgyBar.rendered(), "11%"), "capsule should show active session percentage (11%)")
assert(containsText(normalAgyBar.rendered(), "0%"), "capsule should show active session percentage (0%)")
assert(not containsText(normalAgyBar.rendered(), "78%"), "capsule should not stick to weekly percentage (78%)")
assert(#normalAgyBar.tooltip() == 5, "models without reset times keep one row per window plus mode")

local reorderedAgyBar = loadBar({ vendor = "antigravity", visualization = "gauge" }, { entries = {
    { id = "antigravity", display_name = "Antigravity", status = "ready", metrics = {
        { label = "Gemini", percent = 90, window_secs = 604800, severity = "high" },
        { label = "Gemini", percent = 20, window_secs = 18000, severity = "low" },
    } },
} })
assert(containsText(reorderedAgyBar.rendered(), "20%") and not containsText(reorderedAgyBar.rendered(), "90%"),
    "Antigravity capsule should show the session percentage when weekly arrives first")

local malformedGauge = loadBar({ vendor = "openai", visualization = "gauge" }, { entries = {
    { id = "openai", display_name = "Codex", status = "ready", metrics = { 42 } },
} })
assert(malformedGauge.rendered() ~= nil, "gauge should survive a non-table metric")

local countdownBar = loadBar({
    vendor = "antigravity", account = "", visualization = "none", panel_view = "provider",
}, {
    entries = {
        {
            id = "antigravity",
            display_name = "Antigravity",
            plan = "Google AI Pro",
            status = "ready",
            metrics = {
                { label = "Gemini", percent = 94, reset_at = os.date("!%Y-%m-%dT%H:%M:%SZ", os.time() + 3240), severity = "high", value = "94%" },
                { label = "Claude & GPT OSS", percent = 96, reset_at = os.date("!%Y-%m-%dT%H:%M:%SZ", os.time() + 83100), severity = "critical", value = "96%" },
            },
        },
    },
})
assert(containsText(countdownBar.rendered(), "0h 54m"), "capsule should retain hours below one hour when near limit")
assert(containsText(countdownBar.rendered(), "23h 05m"), "capsule should show hours and minutes below 24 hours when near limit")
local function separatorCount(node, width, height)
    local count = node.kind == "box" and node.props.width == width and node.props.height == height
        and node.props.fill == "on_surface_variant" and node.props.opacity == 0.18 and 1 or 0
    for _, child in ipairs(node.children or {}) do count = count + separatorCount(child, width, height) end
    return count
end
assert(containsText(countdownBar.rendered(), "·") and separatorCount(countdownBar.rendered(), 1, 14) == 0,
    "models must use a middle dot instead of a provider divider")
local modelTargets = {}
local function findModelTargets(node)
    if node.props and node.props.key and tostring(node.props.key):match("^model%-click%-") then
        modelTargets[#modelTargets + 1] = node
    end
    for _, child in ipairs(node.children or {}) do findModelTargets(child) end
end
findModelTargets(countdownBar.rendered())
assert(#modelTargets == 2, "each model has its own click target")
local overviewModels = loadBar({ vendor = "antigravity", panel_view = "overview" }, { entries = {
    { id = "antigravity", status = "ready", metrics = { { label = "Gemini", percent = 30 } } },
} })
local overviewTargets = {}
local function collectTargets(node)
    if node.props and node.props.key == "model-click-Gemini" then overviewTargets[#overviewTargets + 1] = node end
    for _, child in ipairs(node.children or {}) do collectTargets(child) end
end
collectTargets(overviewModels.rendered())
overviewTargets[1].props.onClick()
assert(overviewModels.values.bar_detail == false and overviewModels.values.bar_model == nil,
    "overview mode must apply to clicks on individual models")
modelTargets[2].props.onClick()
assert(countdownBar.values.selected == "antigravity" and countdownBar.values.bar_model == "Claude & GPT OSS"
    and countdownBar.values.bar_detail == true, "model click selects its provider and model detail")
-- Mixed providers and several model families retain distinct click targets.
do
local families = { "Gemini", "Claude & GPT OSS", "GPT", "Other" }
local metrics = {}
for index, family in ipairs(families) do
    metrics[#metrics + 1] = { label = family, percent = index * 10, window_secs = 18000 }
    metrics[#metrics + 1] = { label = family, percent = index * 15, window_secs = 604800 }
end
local report = { entries = {
    { id = "antigravity@work", status = "ready", metrics = metrics },
    entry("openai", "Codex", 95), entry("anthropic", "Claude", 80),
} }
for _, vertical in ipairs({ false, true }) do
    local mixed = loadBar({ provider_limit = 3, vertical = vertical, visualization = "none", panel_view = "provider" }, report)
    local targets, dots = {}, 0
    local function walk(node)
        if node.kind == "label" and node.props.text == "·" then dots = dots + 1 end
        if node.props and node.props.key and tostring(node.props.key):match("^model%-click%-") then
            targets[node.props.key] = node
        end
        for _, child in ipairs(node.children or {}) do walk(child) end
    end
    walk(mixed.rendered())
    for _, family in ipairs(families) do
        local target = assert(targets["model-click-" .. family], "each family must have one target")
        target.props.onClick()
        assert(mixed.values.selected == "antigravity@work" and mixed.values.bar_model == family,
            "each target must select its own family and named account")
    end
    assert(separatorCount(mixed.rendered(), vertical and 12 or 1, vertical and 1 or 14) == 0,
        "provider boundaries must use dots instead of line dividers")
    assert(dots == 5, "four models and three providers must have five middle-dot separators in either orientation")
end
end

local countdownTooltip = countdownBar.tooltip()
assert(countdownTooltip[1].value == "94% · 0h 54m", "reset stays with the corresponding model")
assert(countdownTooltip[2].value == "96% · 23h 05m", "fixed hours and minutes stay visible")

local parserFailure = loadBar({ vendor = "openai", }, { entries = {
    { id = "openai", display_name = "Codex", status = "error", metrics = {}, sections = {},
      error = "schema mismatch: openai usage response: invalid type: null" },
} })
assert(containsGlyph(parserFailure.rendered(), "brand-openai"), "Codex must remain identifiable when its parser fails")
assert(containsText(parserFailure.rendered(), "—"), "a parser failure must show missing data, not zero usage")

local resetSoon = os.date("!%Y-%m-%dT%H:%M:%SZ", os.time() + 7200)
local resetLater = os.date("!%Y-%m-%dT%H:%M:%SZ", os.time() + 590400)
local sessionBlocked = loadBar({ vendor = "openai", visualization = "none" }, { entries = {
    { id = "openai", status = "ready", metrics = {
        { label = "Session", percent = 100, window_secs = 18000, reset_at = resetSoon },
        { label = "Weekly", percent = 25, window_secs = 604800, reset_at = resetLater },
    } },
} })
assert(not containsText(sessionBlocked.rendered(), "100%") and containsText(sessionBlocked.rendered(), "2h 00m")
    and not containsGlyph(sessionBlocked.rendered(), "clock"),
    "reset-only mode keeps the countdown without a repeated clock glyph")
local verticalBlocked = loadBar({ vendor = "openai", vertical = true, visualization = "none" }, { entries = {
    { id = "openai", status = "ready", metrics = {
        { label = "Session", percent = 100, window_secs = 18000, reset_at = resetSoon },
    } },
} })
assert(not containsText(verticalBlocked.rendered(), "100%") and containsText(verticalBlocked.rendered(), "2h\n00m"),
    "vertical bars show reset instead of exhausted percentage")
local quotaEntry = entry("openai", "Codex", 100)
quotaEntry.metrics = {
    { label = "Gemini", percent = 100, severity = "critical", reset_at = resetSoon },
    { label = "Gemini", percent = 100, severity = "critical", reset_at = resetLater },
}
local bothBlocked = loadBar({ vendor = "openai", }, { entries = { quotaEntry } })
assert(not containsText(bothBlocked.rendered(), "100%"), "exhausted providers hide the percentage when showing reset")
assert(containsText(bothBlocked.rendered(), "6d 20h"), "two exhausted quotas must display the later reset")
assert(bothBlocked.tooltip()[1].value == "100% · 2h 00m"
    and bothBlocked.tooltip()[2].value == "100% · 6d 20h",
    "tooltip shows each exhausted window's own reset")
quotaEntry.id = "antigravity"
quotaEntry.metrics[1].percent = 0
local singleModel = loadBar({ vendor = "antigravity", }, { entries = { quotaEntry } })
assert(not containsText(singleModel.rendered(), "100%") and containsText(singleModel.rendered(), "6d 20h"), "a single exhausted model shows its reset without 100%")
quotaEntry.metrics[#quotaEntry.metrics + 1] = { label = "Claude & GPT OSS", percent = 95, severity = "critical" }
local function findNode(node, predicate)
    if predicate(node) then return node end
    for _, child in ipairs(node.children or {}) do
        local found = findNode(child, predicate)
        if found then return found end
    end
end
local poolReport = { entries = { {
    id = "antigravity", display_name = "Antigravity", status = "ready",
    metrics = {
        { label = "Gemini", percent = 10 },
        { label = "Gemini 4 Argon", percent = 35, model_pool = true },
    },
} } }
local namedPools = loadBar({ vendor = "antigravity", visualization = "named" }, poolReport)
assert(containsText(namedPools.rendered(), "Gemini") and not containsText(namedPools.rendered(), "Gemini 4 Argon"),
       "a model pool stays under its family in the panel, without a separate bar reading")
assert(containsText(namedPools.rendered(), "10%") and not containsText(namedPools.rendered(), "35%"),
       "the Gemini reading must retain its shared quota")
assert(not containsText(namedPools.rendered(), "Antigravity"), "model names replace the aggregate provider name")
local quietPools = loadBar({ vendor = "antigravity", visualization = "none" }, poolReport)
assert(not containsText(quietPools.rendered(), "Gemini") and not containsText(quietPools.rendered(), "Gemini 4 Argon"),
       "model names stay hidden by default")
local verticalPools = loadBar({ vendor = "antigravity", visualization = "named", vertical = true }, poolReport)
assert(not containsText(verticalPools.rendered(), "Gemini 4 Argon"), "model names must not widen a vertical bar")
assert(namedPools.tooltip()[2].key == "Gemini 4 Argon", "the tooltip preserves the full model pool name")
local poolEntry = poolReport.entries[1]
poolEntry.metrics[2].percent = 100
poolEntry.metrics[2].severity = "critical"
poolEntry.metrics[2].reset_at = resetLater
poolEntry.metrics[1].reset_at = resetSoon
local blockedPool = loadBar({ vendor = "antigravity", }, poolReport)
assert(containsText(blockedPool.rendered(), "10%") and not containsText(blockedPool.rendered(), "2h 00m"),
       "an exhausted model pool must not replace the Gemini quota or force a low-usage reset onto the bar")
assert(not containsText(blockedPool.rendered(), "100%") and not containsText(blockedPool.rendered(), "6d 20h"),
       "model pool exhaustion must not add a bar reading")
assert(blockedPool.tooltip()[1].value == "10% · 2h 00m"
       and blockedPool.tooltip()[2].key == "Gemini 4 Argon" and blockedPool.tooltip()[2].value == "100% · 6d 20h",
       "both the shared window reset and exhausted pool remain available in the tooltip")
local poolWindow = loadBar({ vendor = "antigravity", quota_window = "weekly" }, poolReport)
assert(containsText(poolWindow.rendered(), "—") and not containsText(poolWindow.rendered(), "100%"),
       "a pool cannot substitute for a missing shared quota window")
poolEntry.metrics[3] = { label = "Claude & GPT OSS", percent = 25 }
local sharedFamilies = loadBar({ vendor = "antigravity", visualization = "named" }, poolReport)
assert(containsText(sharedFamilies.rendered(), "Gemini") and containsText(sharedFamilies.rendered(), "10%")
       and containsText(sharedFamilies.rendered(), "Claude & GPT OSS") and containsText(sharedFamilies.rendered(), "25%")
       and not containsText(sharedFamilies.rendered(), "100%"),
       "hiding a pool must preserve both shared family readings")
local poolOnly = { id = "antigravity", status = "ready", metrics = { poolEntry.metrics[2] } }
local onlyPool = loadBar({ vendor = "antigravity", visualization = "named" }, { entries = { poolOnly } })
assert(containsText(onlyPool.rendered(), "—") and not containsText(onlyPool.rendered(), "100%")
       and not containsText(onlyPool.rendered(), "Gemini 4 Argon"),
       "pool-only reports must not invent a shared quota or standalone model reading")
local autoPool = loadBar({ }, {
    entries = { poolOnly, entry("openai", "Codex", 30) },
})
assert(containsGlyph(autoPool.rendered(), "brand-openai"),
       "an exhausted model-only quota must not rank Antigravity as globally exhausted")

local vertBar = loadBar({ vendor = "openai", vertical = true }, { entries = { quotaEntry } })
assert(vertBar.rendered().kind == "column", "vertical bar must render a column")

for _, provider in ipairs({ "openai", "antigravity" }) do
    for _, stale in ipairs({ false, true }) do
        for _, layout in ipairs({"none", "gauge", "named"}) do
            local reading = entry(provider, provider, 40)
            reading.stale = stale
            if provider == "antigravity" then
                reading.metrics = {
                    { label = "Gemini", percent = 40, window_secs = 18000 },
                    { label = "Claude & GPT OSS", percent = 20, window_secs = 18000 },
                }
            end
            local vertical = loadBar({vendor=provider, vertical=true, visualization=layout}, {entries={reading}})
            local identity = provider == "antigravity" and "brand-google" or "brand-openai"
            assert(glyphColor(vertical.rendered(), identity) == (stale and "secondary" or nil),
                "vertical identity color must distinguish stale data without another icon")
            assert(containsText(vertical.rendered(), "40%"), "vertical readings must retain their cached percentage")
            assert(containsGlyph(vertical.rendered(), provider == "antigravity" and "brand-google" or "brand-openai"),
                "every layout must identify the provider or model")
            if provider == "antigravity" then
                assert(containsGlyph(vertical.rendered(), "robot"), "every model must remain identifiable")
            end
        end
    end
end

local multiReport = {
    entries = {
        entry("openai", "Codex", 50),
        entry("anthropic", "Claude", 20),
    }
}
local scrollBar = loadBar({ vendor = "auto" }, multiReport)
assert(containsText(scrollBar.rendered(), "50%"), "initial auto shows first entry")
scrollBar.env.onScroll("vertical", 1, true)
assert(containsText(scrollBar.rendered(), "20%"), "scrolling down rotates to next entry")
scrollBar.publish({ entries = {
    entry("openai", "Codex", 50),
    entry("anthropic", "Claude", 90),
} })
assert(containsText(scrollBar.rendered(), "90%"),
       "refresh should preserve the selected provider even when usage reorders it")
scrollBar.env.onScroll("vertical", -1, true)
assert(containsText(scrollBar.rendered(), "50%"), "scrolling up returns to first entry")

local vertGaugeBar = loadBar({ vendor = "openai", vertical = true, visualization = "gauge" }, { entries = { entry("openai", "Codex", 65) } })
local miniGaugeNode = findNode(vertGaugeBar.rendered(), function(n) return n.props.key == "mini-gauge" end)
assert(miniGaugeNode ~= nil, "vertical bar with gauge visualization should render mini-gauge")

local fastEntry = entry("openai", "Codex", 80)
fastEntry.metrics[1].detail = "Resets in 4h 00m · 20% elapsed · 60pts ahead"
local pacingBar = loadBar({ vendor = "openai", }, { entries = { fastEntry } })
assert(not containsGlyph(pacingBar.rendered(), "arrow-up"), "the bar must leave pace details in the panel")

local function findAllNodes(node, predicate, acc)
    acc = acc or {}
    if type(node) ~= "table" then return acc end
    if predicate(node) then acc[#acc + 1] = node end
    for _, child in ipairs(node.children or {}) do
        findAllNodes(child, predicate, acc)
    end
    return acc
end

local dualBarTest = loadBar({ vendor = "openai", visualization = "gauge" }, {
    entries = {
        {
            id = "openai",
            display_name = "Codex",
            status = "ready",
            metrics = {
                { label = "Codex 5h", percent = 10, window_secs = 18000 },
                { label = "Codex weekly", percent = 95, window_secs = 604800 },
            },
        },
    },
})
local progressBars = findAllNodes(dualBarTest.rendered(), function(n) return n.kind == "progress" end)
assert(#progressBars == 2, "dual metric provider should render 2 progress bars")
assert(progressBars[1].props.height == 4 and progressBars[1].props.progress == 0.10,
       "top bar must be the 5h limit with height 4")
assert(progressBars[2].props.height == 2 and progressBars[2].props.progress == 0.95,
       "bottom bar must be the weekly limit with height 2")

local agyDualBar = loadBar({ vendor = "antigravity", visualization = "gauge" }, {
    entries = {
        {
            id = "antigravity",
            display_name = "Antigravity",
            status = "ready",
            metrics = {
                { label = "Gemini", percent = 15, window_secs = 18000 },
                { label = "Claude & GPT OSS", percent = 40, window_secs = 18000 },
                { label = "Gemini", percent = 80, window_secs = 604800 },
                { label = "Claude & GPT OSS", percent = 100, window_secs = 604800 },
            },
        },
    },
})
local agyBars = findAllNodes(agyDualBar.rendered(), function(n) return n.kind == "progress" end)
assert(#agyBars == 4, "antigravity with 2 models should render 4 progress bars (2 per model)")
assert(agyBars[1].props.height == 4 and agyBars[1].props.progress == 0.15, "Gemini top bar is 5h")
assert(agyBars[2].props.height == 2 and agyBars[2].props.progress == 0.80, "Gemini bottom bar is weekly")
assert(agyBars[3].props.height == 4 and agyBars[3].props.progress == 0.40, "Claude top bar is 5h")
assert(agyBars[4].props.height == 2 and agyBars[4].props.progress == 1.0, "Claude bottom bar is weekly")

-- Balance-only providers retain their amount and identity.
local balanceBar = loadBar({ vendor = "deepseek", visualization = "gauge" }, {
    entries = {
        { id = "deepseek", display_name = "DeepSeek", plan = "DeepSeek", status = "ready",
          metrics = {}, sections = {
            { type = "text", label = "Balance", value = "$2.90" },
        } },
    },
})
assert(containsGlyph(balanceBar.rendered(), "fish"), "a balance provider keeps its provider mark")
assert(containsText(balanceBar.rendered(), "$2.90"), "a balance-only provider should show its balance")
assert(not containsText(balanceBar.rendered(), "—"),
    "a balance-only provider should not fall back to the missing-data dash")

local nousBalanceBar = loadBar({ vendor = "nous", visualization = "none" }, {
    entries = {
        { id = "nous", display_name = "Nous Research", status = "ready", metrics = {}, sections = {
            { type = "text", label = "Subscription credits", value = "0.00 remaining" },
            { type = "text", label = "Total usable credits", value = "8.19" },
            { type = "text", label = "Renews", value = "25d 20h" },
        } },
    },
})
assert(containsText(nousBalanceBar.rendered(), "8.19"),
    "the capsule should prefer the usable total over zero credits or the renewal")
assert(not containsText(nousBalanceBar.rendered(), "0.00 remaining"),
    "subscription credits should not win when a total is present")

-- Balance tooltips retain the displayed amount.
local balanceRows = balanceBar.tooltip()
assert(#balanceRows == 1 and balanceRows[1].key == "DeepSeek" and balanceRows[1].value == "$2.90",
    "a balance provider's tooltip should show its balance where the capsule does")
local nousRows = nousBalanceBar.tooltip()
assert(#nousRows == 1 and nousRows[1].key == "Nous Research" and nousRows[1].value == "8.19",
    "a balance provider's tooltip should not report no usage")

local threeWindows = { id = "opencode-go", display_name = "Go", status = "ready", metrics = {
    { label = "Session", percent = 20, window_secs = 18000, severity = "low" },
    { label = "Weekly", percent = 60, window_secs = 604800, severity = "high" },
    { label = "Monthly", percent = 80, window_secs = 2592000, severity = "high" },
} }
local pinnedMonth = loadBar({ vendor = "opencode-go", quota_window = "monthly", usage_display = "remaining" }, { entries = { threeWindows } })
assert(containsText(pinnedMonth.rendered(), "20%"), "monthly remaining must use the actual monthly quota")
local pinnedBars = findAllNodes(pinnedMonth.rendered(), function(n) return n.kind == "progress" end)
assert(#pinnedBars == 1 and pinnedBars[1].props.progress == 0.2, "pin renders one matching remaining bar")
local absentMonth = loadBar({ vendor = "openai", quota_window = "monthly", usage_display = "remaining" }, { entries = { entry("openai", "Codex", 25) } })
assert(containsText(absentMonth.rendered(), "—"), "missing pinned quota must show dash")
assert(#findAllNodes(absentMonth.rendered(), function(n) return n.kind == "progress" end) == 0, "missing pinned quota has no gauge")
local subsetReport = { entries = { entry("openai@work", "Work", 90), entry("openai@home", "Home", 70), entry("anthropic", "Claude", 99) } }
local subset = loadBar({ auto_providers = { "openai@home" } }, subsetReport)
assert(subset.tooltip()[1].key == "Home", "exact account filter must exclude other accounts")
subset.env.onScroll("vertical", 1, true)
assert(subset.tooltip()[1].key == "Home", "scroll stays within automatic subset")
local providerSubset = loadBar({ auto_providers = { "openai" }, provider_limit = 4 }, subsetReport)
assert(providerSubset.tooltip()[1].key == "Work" and providerSubset.tooltip()[2].key == "Home", "base provider includes all its accounts")
local invalidSubset = loadBar({ auto_providers = { false, 42, "unknown" } }, subsetReport)
assert(not containsText(invalidSubset.rendered(), "99%"), "invalid nonempty filter must never include all providers")
local remainingAuto = loadBar({ usage_display = "remaining" }, subsetReport)
assert(remainingAuto.tooltip()[1].key == "Claude" and containsText(remainingAuto.rendered(), "1%"), "remaining must preserve consumed ranking")
local remainingBalance = loadBar({ vendor = "deepseek", quota_window = "monthly", usage_display = "remaining" }, { entries = {
    { id = "deepseek", status = "ready", metrics = {}, sections = { { type = "text", label = "Balance", value = "$2.90" } } },
} })
assert(containsText(remainingBalance.rendered(), "$2.90"), "window and direction settings must preserve balances")

assert(pinnedMonth.tooltip()[1].value == "Monthly: 20%", "pinned tooltip identifies actual quota and direction")
assert(pinnedMonth.tooltip()[#pinnedMonth.tooltip()].key == "ui.remaining", "tooltip explicitly names remaining mode")
assert(absentMonth.tooltip()[1].value == "ui.window_unavailable", "tooltip explains an absent pinned window")
local blockedPinEntry = { id = "openai", status = "ready", metrics = {
    { label = "Session", percent = 20, window_secs = 18000 },
    { label = "Weekly", percent = 100, severity = "critical", window_secs = 604800, reset_at = "2026-10-23T12:00:00Z" },
    { label = "Monthly", percent = 100, severity = "critical", window_secs = 2592000, reset_at = "2026-10-26T12:00:00Z" },
} }
local blockedPin = loadBar({ vendor = "openai", quota_window = "session", usage_display = "remaining" }, { entries = { blockedPinEntry } })
assert(not containsText(blockedPin.rendered(), "0%") and not containsGlyph(blockedPin.rendered(), "clock"), "remaining mode shows the exhausted window reset")
assert(blockedPin.tooltip()[1].value:find("Monthly: 0% · ", 1, true) == 1, "latest exhausted window overrides pin in tooltip")
local blockedBars = findAllNodes(blockedPin.rendered(), function(n) return n.kind == "progress" end)
assert(#blockedBars == 1 and blockedBars[1].props.progress == 0 and blockedBars[1].props.fill == "error", "zero remaining keeps exhausted consumption severity")
local agyPin = loadBar({ vendor = "antigravity", quota_window = "session", usage_display = "remaining" }, { entries = {
    { id = "antigravity", status = "ready", metrics = {
        { label = "Gemini", percent = 90, window_secs = 604800 },
        { label = "Claude", percent = 100, severity = "critical", window_secs = 604800 },
        { label = "Gemini", percent = 30, window_secs = 18000 },
        { label = "Claude", percent = 10, window_secs = 18000 },
    } },
} })
assert(containsText(agyPin.rendered(), "70%") and containsText(agyPin.rendered(), "0%"), "AGY selects session and blocking quota independently per model")
local agyPinnedBars = findAllNodes(agyPin.rendered(), function(n) return n.kind == "progress" end)
assert(#agyPinnedBars == 2 and agyPinnedBars[1].props.progress == 0.7 and agyPinnedBars[2].props.progress == 0, "AGY pin draws one remaining gauge per model")
local agyMissing = loadBar({ vendor = "antigravity", quota_window = "monthly", usage_display = "remaining" }, { entries = {
    { id = "antigravity", status = "ready", metrics = { { label = "Gemini", percent = 20, window_secs = 18000 } } },
} })
assert(containsText(agyMissing.rendered(), "—"), "AGY absent pinned quota never becomes zero or 100 remaining")
local invalidPercent = loadBar({ vendor = "antigravity", usage_display = "remaining" }, { entries = {
    { id = "antigravity", status = "ready", metrics = { { label = "Gemini", window_secs = 18000 } } },
} })
assert(containsText(invalidPercent.rendered(), "—"), "AGY missing percent must remain unknown")
local inverseAuto = loadBar({ vendor = "opencode-go", usage_display = "remaining" }, { entries = { threeWindows } })
local inverseBars = findAllNodes(inverseAuto.rendered(), function(n) return n.kind == "progress" end)
assert(#inverseBars == 2 and inverseBars[1].props.progress == 0.8 and inverseBars[2].props.progress == 0.4, "automatic gauges invert both windows")
assert(inverseBars[2].props.fill == "secondary", "remaining bars retain consumed severity")
local verticalRemaining = loadBar({ vendor = "opencode-go", quota_window = "weekly", usage_display = "remaining", vertical = true }, { entries = { threeWindows } })
assert(containsText(verticalRemaining.rendered(), "40%"), "vertical capsule applies remaining to its number")
local verticalLevel = findNode(verticalRemaining.rendered(), function(n) return n.props.key == "level" end)
assert(verticalLevel ~= nil and verticalLevel.props.height == 6, "vertical remaining gauge uses selected quota")
local pinnedIgnoresFilter = loadBar({ vendor = "anthropic", auto_providers = { "openai" } }, subsetReport)
assert(containsText(pinnedIgnoresFilter.rendered(), "99%"), "automatic filter cannot hide explicit provider pin")
local emptySubset = loadBar({ auto_providers = {} }, subsetReport)
assert(containsText(emptySubset.rendered(), "99%"), "empty automatic filter preserves all providers")
local subsetHidden = loadBar({ auto_providers = { "openai" }, provider_limit = 2 }, subsetReport)
assert(not containsText(subsetHidden.rendered(), "+1"), "hidden count excludes providers outside subset")

local unmatchedFilter = loadBar({ vendor = "auto", auto_providers = { "missing-provider" } }, namedReport)
assert(unmatchedFilter.tooltip()[1].value == "ui.no_matching_providers",
    "an unmatched automatic filter should explain the empty selection")

local amountEntry = entry("custom", "Custom credits", 75)
amountEntry.brand = "openai"
amountEntry.metrics[1].headline = "value"
amountEntry.metrics[1].value = "$12.50"
for _, mode in ipairs({ "used", "remaining" }) do
    local amountBar = loadBar({ vendor = "custom", quota_window = "session", usage_display = mode, visualization = "none" },
        { entries = { amountEntry } })
    assert(containsText(amountBar.rendered(), "$12.50") and not containsText(amountBar.rendered(), "75%"),
        "bar amount headlines preserve the reported currency in " .. mode .. " mode")
    assert(findNode(amountBar.rendered(), function(node)
        return node.kind == "glyph" and node.props.name == "brand-openai"
    end), "a custom bar entry can use its known local brand mark")
end
amountEntry.metrics[1].value = nil
local missingAmount = loadBar({ vendor = "custom", visualization = "none" }, { entries = { amountEntry } })
assert(containsText(missingAmount.rendered(), "—") and not containsText(missingAmount.rendered(), "75%"),
    "a missing amount does not substitute a believable percentage")

-- Tooltips summarize the capsule; the panel owns the full report.
local crowdedEntries = {}
for i = 1, 4 do
    local accountEntry = entry("antigravity@account" .. i, "Antigravity · conta " .. i, 80 - i)
    accountEntry.metrics = {
        { label = "Gemini", percent = 80 - i, window_secs = 18000, reset_at = resetSoon },
        { label = "Gemini 4 Argon", percent = 35, model_pool = true, window_secs = 604800 },
        { label = "Claude & GPT OSS", percent = 20, window_secs = 18000 },
    }
    crowdedEntries[#crowdedEntries + 1] = accountEntry
end
crowdedEntries[#crowdedEntries + 1] = entry("openai", "Codex", 10)
local crowded = loadBar({ provider_limit = 4, usage_display = "remaining" }, { entries = crowdedEntries })
local crowdedRows = crowded.tooltip()
assert(#crowdedRows == 10, "the ten-row budget includes readings, mode, hidden providers and the panel hint")
assert(crowdedRows[1].key == "Antigravity · conta 1 · Gemini"
    and crowdedRows[1].value == "21% · 2h 00m", "named accounts and remaining mode survive compaction")
assert(crowdedRows[2].key == "Antigravity · conta 1 · Gemini 4 Argon",
    "model pool details remain in the hover when there is room")
assert(crowdedRows[8].key == "ui.remaining" and crowdedRows[8].value == "settings.quota_window.option.auto",
    "the mode and selected window are never displaced by model rows")
assert(crowdedRows[9].key == "ui.hidden_label" and crowdedRows[9].value == "1 provider(s)",
    "hidden counts providers outside the capsule, not omitted model rows")
assert(crowdedRows[10].value == "ui.tooltip_more", "overflow directs the user to the full panel")

local codexAndAgy = loadBar({ provider_limit = 2 }, {
    entries = {
        {
            id = "openai",
            display_name = "Codex",
            status = "ready",
            metrics = {
                { label = "Codex 5h", percent = 94, window_secs = 18000, reset_at = resetSoon, severity = "high" },
                { label = "Codex weekly", percent = 15, window_secs = 604800, reset_at = resetLater, severity = "low" },
            },
        },
        {
            id = "antigravity",
            display_name = "Antigravity",
            status = "ready",
            metrics = {
                { label = "Gemini", percent = 0, window_secs = 18000, reset_at = resetSoon, severity = "low" },
                { label = "Gemini", percent = 0, window_secs = 604800, reset_at = resetLater, severity = "low" },
                { label = "Claude & GPT OSS", percent = 0, window_secs = 18000, reset_at = resetSoon, severity = "low" },
                { label = "Claude & GPT OSS", percent = 0, window_secs = 604800, reset_at = resetLater, severity = "low" },
                { label = "Gemini 4 Argon", percent = 2, model_pool = true, window_secs = 604800, reset_at = resetLater, severity = "low" },
            },
        },
    },
})
local codexAndAgyRows = codexAndAgy.tooltip()
assert(#codexAndAgyRows == 8,
    "Codex and Antigravity dual windows plus pool and mode fit without dropping models")
assert(codexAndAgyRows[1].key == "Codex 5h" and codexAndAgyRows[1].value == "94% · 2h 00m"
    and codexAndAgyRows[2].key == "Codex 7d" and codexAndAgyRows[2].value == "15% · 6d 20h"
    and codexAndAgyRows[3].key == "Gemini 5h" and codexAndAgyRows[3].value == "0% · 2h 00m"
    and codexAndAgyRows[4].key == "Gemini 7d" and codexAndAgyRows[4].value == "0% · 6d 20h"
    and codexAndAgyRows[5].key == "Claude & GPT OSS 5h" and codexAndAgyRows[5].value == "0% · 2h 00m"
    and codexAndAgyRows[6].key == "Claude & GPT OSS 7d" and codexAndAgyRows[6].value == "0% · 6d 20h"
    and codexAndAgyRows[7].key == "Gemini 4 Argon" and codexAndAgyRows[7].value == "2% · 6d 20h",
    "every window and model pool displays its own percentage and reset countdown")
for i = 1, 7 do
    assert(#codexAndAgyRows[i].key <= 19 and #codexAndAgyRows[i].value <= 14,
        "reading rows stay within Noctalia's non-truncating peer column budget")
end

local ordinary = loadBar({ provider_limit = 4 }, { entries = {
    entry("openai", "Codex", 80), entry("claude", "Claude", 70),
    entry("cursor", "Cursor", 60), entry("amp", "Amp", 50),
} })
assert(#ordinary.tooltip() == 5 and ordinary.tooltip()[4].key == "Amp",
    "four simple providers remain visible together with their mode")

local rawError = string.rep("sensitive raw diagnostic\n", 200)
local failed = loadBar({}, nil, { code = "cli_failed", detail = rawError })
assert(#failed.tooltip() == 2 and failed.tooltip()[1].value == "ui.error.cli_failed"
    and failed.tooltip()[2].value == "ui.tooltip_more", "global raw errors stay out of the hover")
local accountError = entry("openai", "Codex", 50)
accountError.status, accountError.error = "error", rawError
local failedAccount = loadBar({ vendor = "openai" }, { entries = { accountError } })
for _, row in ipairs(failedAccount.tooltip()) do
    assert(not row.value:find("sensitive", 1, true), "account diagnostics are also kept in the panel")
end

local unicodeAccount = entry("openai@ação", "  Codex\n·\tAção 日本語  ", 30)
local unicodeBar = loadBar({ vendor = "openai", account = "ação" }, { entries = { unicodeAccount } })
assert(unicodeBar.tooltip()[1].key == "Codex · Ação 日本語", "whitespace normalization preserves full Unicode names")
for _, row in ipairs(unicodeBar.tooltip()) do
    assert(not row.key:find("[\n\r\t]") and not row.value:find("[\n\r\t]"), "each structured row occupies one line")
end

amountEntry.metrics[1].value = "€12.50"
for _, mode in ipairs({ "used", "remaining" }) do
    local amountHover = loadBar({ vendor = "custom", usage_display = mode }, { entries = { amountEntry } })
    assert(amountHover.tooltip()[1].value == "€12.50", "tooltip honors monetary headlines in either display mode")
end

local refill = { id = "synthetic", display_name = "Synthetic", status = "ready", metrics = {
    { label = "Weekly", percent = 30, percent_precise = 30.6, reading = "left", regen = "2%",
      reset_at = "2026-10-16T18:00:00Z", window_secs = 604800, severity = "low" },
} }
for _, mode in ipairs({ "used", "remaining" }) do
    local fixture = loadBar({ usage_display = mode, }, { entries = { refill } })
    assert(containsText(fixture.rendered(), "69.4%"), "Synthetic preserves its remaining decimal reading in the bar")
    local described = false
    for _, row in ipairs(fixture.tooltip()) do
        if row.value:find("Regenerates 2% in 2h 00m", 1, true) then described = true end
    end
    assert(described, "the tooltip names the partial refill instead of a full reset")
end

-- Provider marks stay readable; reset metadata stays secondary near the limit.
do
local lowItem = entry("openai", "Codex", 70)
lowItem.metrics[1].reset_at = "2026-10-16T20:00:00Z"
local lowCapsule = loadBar({ vendor = "openai", visualization = "none" }, { entries = { lowItem } })
assert(not containsGlyph(lowCapsule.rendered(), "clock"),
    "the reset clock must stay hidden below 90% when the window is not critical")
local item = entry("openai", "Codex", 95)
item.metrics[1].reset_at = "2026-10-16T20:00:00Z"
local capsule = loadBar({ vendor = "openai", visualization = "none" }, { entries = { item } })
local function find(node, predicate)
    if type(node) ~= "table" then return nil end
    if predicate(node) then return node end
    for _, child in ipairs(node.children or {}) do
        local result = find(child, predicate)
        if result then return result end
    end
end
local mark = find(capsule.rendered(), function(n) return n.kind == "glyph" and n.props.name == "brand-openai" end)
assert(mark and mark.props.size == nil and mark.props.width == nil and mark.props.height == nil,
    "provider marks must inherit bar icon sizing instead of forcing a fixed slot")
local countdown = find(capsule.rendered(), function(n) return n.kind == "label" and n.props.fontSize == 10 end)
assert(countdown and countdown.props.color == "on_surface_variant" and not containsGlyph(capsule.rendered(), "clock"),
    "reset must remain secondary to the percentage without an extra clock glyph")
local noReset = loadBar({ vendor = "openai", }, { entries = { entry("openai", "Codex", 95) } })
assert(not containsGlyph(noReset.rendered(), "clock"), "missing reset must not reserve a clock or empty gap")
end

named.env.onClick()
assert(named.values.selected == "openai@work" and named.values.panel_context == nil,
    "bar clicks must highlight the account in the overview without bypassing it")

local detail = loadBar({ vendor = "openai", account = "work", panel_view = "provider" }, namedReport)
detail.env.onClick()
assert(detail.values.selected == "openai@work" and detail.values.bar_detail == true,
    "detail preference must target the account shown by this capsule")
local autoDetail = loadBar({ panel_view = "provider", provider_limit = 2 }, namedReport)
autoDetail.env.onClick()
assert(autoDetail.values.selected == "openai" and autoDetail.values.bar_detail == true,
    "automatic capsules must open the first visible provider")
local emptyDetail = loadBar({ vendor = "openai", account = "missing", panel_view = "provider" }, namedReport)
emptyDetail.env.onClick()
assert(emptyDetail.values.bar_detail ~= true, "an empty capsule must open the overview")

-- Multi-account Antigravity: pinned account label, auto_providers filtering, and Cloud Code-only model list.
do
    local agyDefault = {
        id = "antigravity",
        display_name = "Antigravity",
        brand = "antigravity",
        status = "ready",
        metrics = {
            { label = "Gemini", percent = 70, window_secs = 18000, reset_at = resetSoon },
            { label = "Claude & GPT OSS", percent = 15, window_secs = 18000, reset_at = resetSoon },
        },
    }
    local agyT3One = {
        id = "antigravity@t3-1",
        display_name = "Antigravity · t3-1",
        brand = "antigravity",
        status = "ready",
        metrics = {
            { label = "Claude & GPT OSS", percent = 22, window_secs = 18000, reset_at = resetSoon },
        },
    }
    local agyT3Two = {
        id = "antigravity@t3-2",
        display_name = "Antigravity · t3-2",
        brand = "antigravity",
        status = "ready",
        metrics = {
            { label = "Claude & GPT OSS", percent = 85, window_secs = 18000, reset_at = resetSoon },
        },
    }
    local multiAgyReport = { entries = { agyDefault, agyT3One, agyT3Two } }

    local pinnedAgy = loadBar({ vendor = "antigravity", account = "t3-1", visualization = "named", panel_view = "provider" }, multiAgyReport)
    assert(containsText(pinnedAgy.rendered(), "t3-1")
        and containsText(pinnedAgy.rendered(), "Claude & GPT OSS")
        and not containsText(pinnedAgy.rendered(), "Antigravity"),
        "pinned named Antigravity capsule with named layout must display the account label alongside its models")
    pinnedAgy.env.onClick()
    assert(pinnedAgy.values.selected == "antigravity@t3-1" and pinnedAgy.values.bar_detail == true,
        "pinned named Antigravity capsule must open its own account detail")

    local filteredAgy = loadBar({ auto_providers = { "antigravity@t3-1" } }, multiAgyReport)
    assert(containsText(filteredAgy.rendered(), "22%") and not containsText(filteredAgy.rendered(), "85%"),
        "auto_providers should allow selecting a specific antigravity@account")
end

-- Tooltip durations come from the report, never the metric's position.
do
local function windowed(seconds, label)
    return { label = label, percent = 20, window_secs = seconds }
end
for _, case in ipairs({
    { windowed(3600, "Hourly"), "1h" },
    { windowed(5400, "Quota"), "90m" },
    { windowed(2419200, "Monthly"), "28d" },
    { windowed(nil, "Session"), "Session" },
    { windowed(nil, "Requests"), "Requests" },
}) do
    local result = loadBar({}, { entries = { { id = "custom", display_name = "Custom", status = "ready",
        metrics = { case[1], windowed(604800, "Weekly") } } } })
    local found = false
    for _, row in ipairs(result.tooltip()) do
        if row.key == "Custom " .. case[2] then found = true end
    end
    assert(found, "tooltip must retain the actual duration or label: " .. case[2])
end
end

-- Unchanged ticks and scrolls reuse ordering; publishing a report invalidates it.
do
local report={entries={entry("openai","Codex",50),entry("anthropic","Claude",40)}}
local bar=loadBar({},report)
local initial=bar.sorts()
bar.env.update()
bar.env.onScroll("vertical",1,true)
assert(bar.sorts()==initial,"ticks and scrolling must not repeat account sorts")
bar.publish({entries={entry("openai","Codex",10),entry("anthropic","Claude",90)}})
assert(bar.sorts()>initial,"new reports must rebuild account ordering")
end

-- Hidden model gauges must not allocate UI nodes.
do
    local report = {entries={{id="antigravity",status="ready",metrics={
        {label="Gemini",percent=40,window_secs=18000},
        {label="Claude & GPT OSS",percent=50,window_secs=18000},
    }}}}
    for _, config in ipairs({{visualization="none"},{vertical=true}}) do
        local result = loadBar(config, report)
        assert((result.allocations.progress or 0) == 0, "hidden model gauges must not be constructed")
    end
end
do
    local bar = loadBar({}, {entries={entry("openai", "Codex", 30)}})
    local before = bar.rendered()
    bar.publishState("error", {code="", detail=""})
    assert(bar.rendered() == before, "unchanged errors must not rebuild the bar")
    bar.publishState("error", {code="failed", detail="offline"})
    assert(bar.rendered() ~= before, "changed errors must rebuild the bar")
end

for _, limit in ipairs({1, 2, 4}) do
    local bar = loadBar({provider_limit=limit}, {entries={
        entry("a", "A", 90), entry("b", "B", 80), entry("c", "C", 70),
        entry("d", "D", 60), entry("e", "E", 50),
    }})
    for step = 1, 7 do
        bar.env.onScroll("vertical", 1, true)
        local first = step % 5 + 1
        for offset = 0, limit - 1 do
            local percent = 100 - ((first + offset - 1) % 5 + 1) * 10
            assert(containsText(bar.rendered(), tostring(percent) .. "%"), "scroll must wrap the visible slice")
        end
    end
end
do
    local item = entry("openai", "Codex", 100)
    item.metrics[1].reset_at = os.date("!%Y-%m-%dT%H:%M:%SZ", os.time() + 7200)
    local bar = loadBar({corner_radius_scale=0}, {entries={item}})
    local number = findAllNodes(bar.rendered(), function(node) return node.props.text == "100%" end)[1]
    local reset = findAllNodes(bar.rendered(), function(node) return node.props.text == "2h 00m" end)[1]
    assert(number == nil, "exhausted percentage must give way to the blocking reset by default")
    assert(reset and reset.props.fontSize == nil and reset.props.color == "error",
        "blocking countdown must become the primary reading")
    for _, node in ipairs(findAllNodes(bar.rendered(), function(node) return node.props.radius ~= nil end)) do
        assert(node.props.radius == 0, "bar gauges must follow square shell corners")
    end
end
do
    local session = {label="5h",percent=100,window_secs=18000,
        reset_at=os.date("!%Y-%m-%dT%H:%M:%SZ",os.time()+7200)}
    local weekly = {label="Weekly",percent=30,window_secs=604800,
        reset_at=os.date("!%Y-%m-%dT%H:%M:%SZ",os.time()+3*86400)}
    local monthly = {label="Monthly",percent=70,window_secs=2592000,
        reset_at=os.date("!%Y-%m-%dT%H:%M:%SZ",os.time()+10*86400)}
    local report = {entries={{id="openai",status="ready",metrics={session,weekly,monthly}}}}
    for _, vertical in ipairs({false,true}) do
        for _, selected in ipairs({"auto","session","monthly"}) do
            weekly.percent, monthly.percent = 30, 70
            local bar = loadBar({vertical=vertical,quota_window=selected}, report)
            assert(containsText(bar.rendered(),vertical and "2h\n00m" or "2h 00m") and not containsText(bar.rendered(),"100%"),
                "only the exhausted 5h window must control the reset while longer quotas remain usable")
            weekly.percent = 100
            bar.publish(report)
            assert(containsText(bar.rendered(),vertical and "3d\n0h" or "3d 0h"), "an exhausted weekly quota must control availability")
            monthly.percent = 100
            bar.publish(report)
            assert(containsText(bar.rendered(),vertical and "10d\n0h" or "10d 0h"), "an exhausted monthly quota must control availability")
        end
    end
end
do
    for _, layout in ipairs({"none", "gauge", "named"}) do
        local bar = loadBar({visualization=layout}, {entries={entry("openai", "Codex", 42)}})
        assert(containsText(bar.rendered(), "42%") and containsGlyph(bar.rendered(), "brand-openai"),
            "every layout must retain identity and reading")
        assert(containsText(bar.rendered(), "Codex") == (layout == "named"), "only named layout adds a name")
        assert((bar.allocations.progress or 0) > 0 == (layout == "gauge"), "only meter layout builds gauges")
    end
end
do
    local report={entries={entry("openai","Codex",40)}}
    local bar=loadBar({},report)
    local before=countNodes(bar.rendered())
    bar.publishState("polling",true)
    assert(countNodes(bar.rendered())==before,"polling must not change bar geometry")
    local pending=false
    for _,row in ipairs(bar.tooltip()) do if row.value=="ui.refreshing" then pending=true end end
    assert(pending,"polling must be identified in the tooltip")
    report.entries[1].stale=true
    bar.publish(report)
    assert(countNodes(bar.rendered())==before,"stale data must not widen the bar")
    assert(glyphColor(bar.rendered(),"brand-openai")=="secondary","stale identity must be distinct from failure")
end
do
    local bar=loadBar({},nil)
    local before=bar.rendered()
    bar.publishState("polling",true)
    assert(bar.tooltip()[1].value=="ui.refreshing", "first read must be loading rather than unconfigured")
    assert(bar.rendered()==before,"loading must only update tooltip metadata")
    bar.publishState("polling",false)
    assert(bar.tooltip()[1].value=="ui.waiting", "empty idle state must remain distinct from loading")
end
do
    local report={entries={{id="antigravity",status="ready",metrics={{label="Gemini",percent=40,window_secs=18000}}}}}
    local bar=loadBar({vertical=true,callback_snapshot_missing=true},report)
    local projections=bar.modelProjections()
    bar.env.update()
    assert(bar.modelProjections()==projections,"unchanged paints must reuse model projections")
    bar.publish(report)
    assert(bar.rendered().kind=="column","report callbacks must preserve the bar orientation captured at load")
    assert(bar.modelProjections()>projections,"new reports must invalidate model projections")
end
do
    local bar=loadBar({visualization="none"},{entries={entry("openai","Codex",40)}})
    local reading=findAllNodes(bar.rendered(),function(node) return node.props.text=="40%" end)[1]
    assert(reading and reading.props.fontSize==nil and reading.props.fontWeight==nil and reading.props.color==nil,
        "healthy main readings must inherit native font, weight and foreground")
end
do
    local report = { stale = true, entries = { entry("openai", "Codex", 40) } }
    local bar = loadBar({ visualization = "none" }, report)
    assert(containsGlyph(bar.rendered(), "brand-openai", "secondary"),
        "a stale report must mark the provider even when its entry has no stale flag")
    local staleTooltip = false
    for _, row in ipairs(bar.tooltip()) do
        if row.value:find("ui.stale", 1, true) then staleTooltip = true end
    end
    assert(staleTooltip, "report-level stale status must reach the tooltip")
    report.stale = false
    bar.publish(report)
    assert(not containsGlyph(bar.rendered(), "brand-openai", "secondary"),
        "a fresh report must clear the stale identity color")
end
do
    for _, percent in ipairs({94, 100}) do
        local account = entry("openai", "Codex", percent)
        account.metrics[1].reset_at = os.date("!%Y-%m-%dT%H:%M:%SZ", os.time() + 59520)
        local bar = loadBar({vertical = true, visualization = "none"}, {entries = {account}})
        local countdown = findAllNodes(bar.rendered(), function(node)
            return node.kind == "label" and node.props.text == "16h\n32m"
        end)[1]
        assert(countdown and countdown.props.maxLines == 2 and countdown.props.fontSize == 10,
            "vertical reset times must use two compact lines instead of clipping across the bar")
        assert((percent == 100) == not containsText(bar.rendered(), tostring(percent) .. "%"),
            "only exhausted quotas must replace the percentage")
    end
end
io.write("ok: account selection, unavailable providers, and a steady capsule\n")
