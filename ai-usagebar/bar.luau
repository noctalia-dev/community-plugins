--!nonstrict

local shared = require("./shared.luau")
local providerGlyph, baseProvider = shared.providerGlyph, shared.baseProvider
local fixedCountdown = shared.fixedCountdown
local ratio, headline, severityRole = shared.ratio, shared.headline, shared.severityRole
local modelHeadlines, isCritical, dualMetrics = shared.modelHeadlines, shared.isCritical, shared.dualMetrics
local SEVERITY_RANK = shared.SEVERITY_RANK
local NO_FAILURE, asFailure = shared.NO_FAILURE, shared.asFailure
local unavailable = shared.unavailable

local vendor = tostring(noctalia.getConfig("vendor") or "auto")
local account = noctalia.string.trim(tostring(noctalia.getConfig("account") or ""))
local visualization = tostring(noctalia.getConfig("visualization") or "gauge")
local showName = visualization == "named"
local limit = math.max(1, math.min(4, tonumber(noctalia.getConfig("provider_limit")) or 1))

local quotaWindow = tostring(noctalia.getConfig("quota_window") or "auto")
if quotaWindow ~= "session" and quotaWindow ~= "weekly" and quotaWindow ~= "monthly" then quotaWindow = "auto" end
local usageDisplay = tostring(noctalia.getConfig("usage_display") or "used")
if usageDisplay ~= "remaining" then usageDisplay = "used" end
local autoProviders = noctalia.getConfig("auto_providers")

local MAX_TOOLTIP_ROWS = 10

local report = nil

local failure = NO_FAILURE
local scrollOffset = 0
local scrollTargetId = nil

local filteredEntriesCache = nil
local readyEntriesCache = nil
local barQuotaEntriesCache = {}

local function filteredEntries()
    if filteredEntriesCache ~= nil then return filteredEntriesCache end
    local all = shared.entries(report)
    if vendor ~= "auto" or autoProviders == nil
        or (type(autoProviders) == "table" and next(autoProviders) == nil) then
        filteredEntriesCache = all
        return all
    end
    local filtered = {}
    for _, entry in ipairs(all) do
        if type(autoProviders) == "table" then
            for _, id in ipairs(autoProviders) do
                if type(id) == "string" and (entry.id == id or baseProvider(entry.id) == id) then
                    filtered[#filtered + 1] = entry
                    break
                end
            end
        end
    end
    filteredEntriesCache = filtered
    return filtered
end

-- The bar follows shared quotas; model pools remain in the tooltip and panel.
local function barQuotaEntry(entry)
    if baseProvider(entry.id) ~= "antigravity" then return entry end
    if barQuotaEntriesCache[entry] ~= nil then return barQuotaEntriesCache[entry] end
    local visible = {}
    for key, value in pairs(entry) do visible[key] = value end
    visible.metrics = {}
    for _, metric in ipairs(type(entry.metrics) == "table" and entry.metrics or {}) do
        if type(metric) == "table" and metric.model_pool ~= true then
            visible.metrics[#visible.metrics + 1] = metric
        end
    end
    barQuotaEntriesCache[entry] = visible
    return visible
end

local function capsuleMetric(entry) return shared.capsuleMetric(barQuotaEntry(entry), quotaWindow) end
local function gaugeMetrics(metrics, selected)
    if quotaWindow ~= "auto" then return selected, nil end
    return dualMetrics(metrics)
end

local function pinnedEntryId()
    if vendor == "auto" or account == "" then return vendor end
    return vendor .. "@" .. account
end

local function entryPriority(entry)
    local metric = headline(barQuotaEntry(entry))
    if metric == nil then return -1, -1 end
    return SEVERITY_RANK[tostring(metric.severity or "")] or 0, tonumber(metric.percent) or -1
end

local function sortedReadyEntries()
    if readyEntriesCache ~= nil then return readyEntriesCache end
    local ready = {}
    for _, entry in ipairs(filteredEntries()) do
        if (entry.status ~= "error" and not unavailable(entry)) or shared.readFailure(entry) then
            ready[#ready + 1] = entry
        end
    end
    local primary = type(report) == "table" and report.primary or nil
    -- The CLI primary may identify a provider or a named account.
    local function isPrimary(entry)
        return primary ~= nil
            and (tostring(entry.id) == primary or baseProvider(entry.id) == primary)
    end
    local keys = {}
    for _, entry in ipairs(ready) do
        local severity, percent = entryPriority(entry)
        keys[entry] = { severity = severity, percent = percent, primary = isPrimary(entry), id = tostring(entry.id) }
    end
    table.sort(ready, function(a, b)
        local ka, kb = keys[a], keys[b]
        if ka.severity ~= kb.severity then return ka.severity > kb.severity end
        if ka.percent ~= kb.percent then return ka.percent > kb.percent end
        if ka.primary ~= kb.primary then return ka.primary end
        return ka.id < kb.id
    end)
    readyEntriesCache = ready
    return ready
end

local function displayedEntries()
    if vendor ~= "auto" then
        local all = filteredEntries()
        local wanted = pinnedEntryId()
        for _, entry in ipairs(all) do
            if entry.id == wanted then
                if unavailable(entry) and not shared.readFailure(entry) then return {}, 0 end
                return { entry }, 0
            end
        end
        return {}, 0
    end

    local ready = sortedReadyEntries()

    if scrollTargetId ~= nil then
        local found = false
        for index, entry in ipairs(ready) do
            if entry.id == scrollTargetId then
                scrollOffset = index - 1
                found = true
                break
            end
        end
        if not found then scrollTargetId = nil end
    end

    local picked = {}
    for i = 1, math.min(limit, #ready) do
        picked[i] = ready[(i - 1 + scrollOffset) % #ready + 1]
    end
    if #picked == 0 then return {}, 0 end
    if limit == 1 then return picked, 0 end
    return picked, #ready - #picked
end

local function unavailablePinnedEntry()
    if vendor == "auto" then return nil end
    local wanted = pinnedEntryId()
    local all = type(report) == "table" and type(report.entries) == "table" and report.entries or {}
    for _, entry in ipairs(all) do
        if type(entry) == "table" and entry.id == wanted and unavailable(entry) then return entry end
    end
    return nil
end

local function providerLabel(entry)
    local name = tostring(entry.display_name or entry.name or entry.id or "")
    if vendor ~= "auto" and account ~= "" then return name end
    -- Hide automatic account suffixes to avoid resizing the capsule between polls.
    return (name:gsub("%s*·.*$", ""))
end

local function pinnedAccountLabel(entry)
    if vendor == "auto" or account == "" then return nil end
    local raw = tostring(entry.display_name or entry.name or "")
    local suffix = raw:match("·%s*(.+)$")
    return noctalia.string.trim(suffix ~= nil and suffix ~= "" and suffix or account)
end

local function metricFill(metric)
    if isCritical(metric) then return "error" end
    return severityRole(metric, "primary")
end

local function quotaGauges(shortMetric, weeklyMetric, width)
    if shortMetric == nil and weeklyMetric == nil then return nil end

    local shortPercent = shared.displayPercent(shortMetric, usageDisplay)
    local weeklyPercent = shared.displayPercent(weeklyMetric, usageDisplay)

    if shortPercent == nil and weeklyPercent == nil then return nil end

    local shortFill = shortMetric and metricFill(shortMetric) or "primary"
    local weeklyFill = weeklyMetric and metricFill(weeklyMetric) or "primary"

    local topProgress = shortPercent ~= nil and shortPercent or (weeklyPercent or 0)
    local topFill = shortPercent ~= nil and shortFill or weeklyFill

    local stack = {
        ui.progress({
            progress = ratio(topProgress),
            fill = topFill,
            track = "on_surface/0.14",
            radius = shared.cornerRadius(2),
            width = width,
            height = 4,
        }),
    }

    if weeklyPercent ~= nil and shortPercent ~= nil then
        stack[#stack + 1] = ui.progress({
            progress = ratio(weeklyPercent),
            fill = weeklyFill,
            track = "on_surface/0.10",
            radius = shared.cornerRadius(1),
            width = width,
            height = 2,
        })
    end

    return ui.column({ gap = 2, align = "center" }, stack)
end

local function miniGauge(percent, tint)
    local level = type(percent) == "number" and math.max(0, math.min(100, percent)) / 100 or 0
    local h = 14
    local w = 6
    local filled = level <= 0 and 1 or math.max(2, math.floor(h * level + 0.5))
    return ui.column({
        key = "mini-gauge",
        width = w,
        height = h,
        minWidth = w,
        minHeight = h,
        radius = shared.cornerRadius(2),
        fill = "on_surface/0.16",
        justify = "end",
        align = "stretch",
    }, {
        ui.box({
            key = "level",
            width = w,
            height = filled,
            radius = shared.cornerRadius(2),
            fill = tint,
        }),
    })
end

local function readingGlyph(name, color)
    return ui.glyph({ name = name, size = 16, width = 18, height = 18, color = color })
end

local function hideExhaustedValue(metric)
    return type(metric) == "table" and (tonumber(metric.percent) or 0) >= 100
        and fixedCountdown(metric) ~= ""
end

local function withCountdown(value, metric, isVertical)
    local usedPercent = type(metric) == "table" and tonumber(metric.percent) or 0
    if not isCritical(metric) and usedPercent < 90 then return value end
    local left = fixedCountdown(metric)
    if left == "" then return value end
    if value == nil then
        return ui.label({ text = left, fontWeight = "semibold", maxLines = 1,
            color = usedPercent >= 100 and "error" or "on_surface" })
    end
    local countdown = ui.label({ text = left, fontSize = 10,
        color = "on_surface_variant", maxLines = 1 })
    return isVertical and ui.column({ gap = 2, align = "center" }, { value, countdown })
        or ui.row({ gap = 6, align = "center" }, { value, countdown })
end

local function separator(isVertical)
    return isVertical
        and ui.box({ width = 12, height = 1, fill = "on_surface_variant", opacity = 0.18 })
        or ui.box({ width = 1, height = 14, fill = "on_surface_variant", opacity = 0.18 })
end

local function openDetail(id, model)
    noctalia.state.set("selected", id)
    local detail = noctalia.getConfig("panel_view") == "provider"
    noctalia.state.set("bar_model", detail and model or nil)
    noctalia.state.set("bar_detail", detail)
    noctalia.togglePanel("felipeartur/ai-usagebar:panel")
end

local function providerChip(entry, refreshFailed, isVertical)
    entry = barQuotaEntry(entry)
    if shared.readFailure(entry) then
        local nodes = {
            readingGlyph(providerGlyph(entry.id, entry.brand), "error"),
            ui.label({ text = "—", color = "on_surface_variant" }),
        }
        if isVertical then
            return ui.column({ gap = 2, align = "center" }, nodes), #modelHeadlines(entry) > 0
        end
        return ui.row({ gap = 4, align = "center" }, nodes), #modelHeadlines(entry) > 0
    end
    local metric = shared.capsuleMetric(entry, quotaWindow)
    local balance = metric == nil and shared.balanceText(entry) or nil
    local tint = severityRole(metric, "on_surface")
    local percent = shared.displayPercent(metric, usageDisplay)
    local text = metric ~= nil and shared.metricText(metric, usageDisplay) or (balance or "—")
    local fill = severityRole(metric, "primary")
    -- Keep provider glyphs neutral; a failed read changes their color without changing layout.
    local submodels = modelHeadlines(entry)
    local hasSubmodels = #submodels > 0

    local glyph = not hasSubmodels
        and readingGlyph(providerGlyph(entry.id, entry.brand), refreshFailed and "error" or "on_surface") or nil
    local valueNode = nil
    if hasSubmodels then
        local parts = {}
        for _, item in ipairs(submodels) do
            local shownMetric = quotaWindow == "auto" and (item.blockingMetric or item.metric)
                or shared.capsuleMetric({ metrics = item.metrics }, quotaWindow)
            local modelTint = isCritical(shownMetric) and "error"
                or severityRole(shownMetric, "on_surface")
            local rowChildren = {
                readingGlyph(item.glyph or providerGlyph(entry.id, entry.brand),
                    refreshFailed and "error" or "on_surface"),
            }
            if showName and not isVertical then
                rowChildren[#rowChildren + 1] = ui.label({
                    text = item.displayName or item.model,
                    color = "on_surface_variant", maxLines = 1, maxWidth = 140,
                })
            end

            local value = not hideExhaustedValue(shownMetric) and ui.label({
                text = shared.metricText(shownMetric, usageDisplay),
                color = modelTint, fontWeight = "semibold",
                maxLines = 1,
            }) or nil
            local reading = withCountdown(value, shownMetric, isVertical)
            if reading ~= nil then rowChildren[#rowChildren + 1] = reading end
            if visualization == "gauge" and not isVertical then
                local shortMetric, weeklyMetric = gaugeMetrics(item.metrics, shownMetric)
                local barNode = quotaGauges(shortMetric, weeklyMetric, 22)
                if barNode ~= nil then rowChildren[#rowChildren + 1] = barNode end
            end
            if #parts > 0 then
                parts[#parts + 1] = separator(isVertical)
            end
            local target = { key = "model-click-" .. tostring(item.model), gap = isVertical and 2 or 4,
                align = "center", onClick = function() openDetail(entry.id, item.model) end }
            parts[#parts + 1] = isVertical and ui.column(target, rowChildren) or ui.row(target, rowChildren)
        end
        valueNode = isVertical
            and ui.column({ gap = 3, align = "center" }, parts)
            or ui.row({ gap = 8, align = "center" }, parts)
    elseif not hideExhaustedValue(metric) then
        valueNode = ui.label({
            text = text,
            color = tint,
            fontWeight = "semibold",
            maxLines = 1,
        })
    end

    if isVertical then
        local vertNodes = {}
        if glyph ~= nil then vertNodes[#vertNodes + 1] = glyph end
        if percent ~= nil and visualization == "gauge" and not hasSubmodels then
            vertNodes[#vertNodes + 1] = miniGauge(percent, fill)
        end
        local reading = hasSubmodels and valueNode or withCountdown(valueNode, metric, true)
        if reading ~= nil then vertNodes[#vertNodes + 1] = reading end
        if entry.stale == true then
            vertNodes[#vertNodes + 1] = ui.glyph({ name = "clock-exclamation", size = 11, color = "secondary" })
        end
        return ui.column({ gap = 2, align = "center" }, vertNodes), hasSubmodels
    end

    local accountTag = hasSubmodels and pinnedAccountLabel(entry) or nil
    local nameText = hasSubmodels and accountTag or (not hasSubmodels and providerLabel(entry) or nil)
    local name = showName and nameText ~= nil and nameText ~= "" and ui.label({ text = nameText,
                                         color = "on_surface_variant", maxLines = 1, maxWidth = 140 }) or nil

    local nodes = {}
    local function add(node) if node ~= nil then nodes[#nodes + 1] = node end end

    add(glyph)
    add(name)
    add(hasSubmodels and valueNode or withCountdown(valueNode, metric, false))
    if visualization == "gauge" and not hasSubmodels then
        local shortMetric, weeklyMetric = gaugeMetrics(entry.metrics, metric)
        local barNode = quotaGauges(shortMetric, weeklyMetric, 32)
        if barNode == nil and percent ~= nil then
            barNode = quotaGauges(metric, nil, 32)
        end
        add(barNode)
    end

    if entry.stale == true then
        add(ui.glyph({ name = "clock-exclamation", size = 11, color = "secondary" }))
    end
    return ui.row({ gap = 6, align = "center" }, nodes), hasSubmodels
end

local function windowTitle(title, metric)
    local seconds = tonumber(metric and metric.window_secs)
    local tag = tostring(metric and metric.label or "")
    if seconds ~= nil and seconds > 0 and seconds < math.huge then
        if seconds % 86400 == 0 then tag = string.format("%.0f", seconds / 86400) .. "d"
        elseif seconds % 3600 == 0 then tag = string.format("%.0f", seconds / 3600) .. "h"
        elseif seconds % 60 == 0 then tag = string.format("%.0f", seconds / 60) .. "m"
        else tag = tostring(seconds) .. "s" end
    end
    if tag == "" or tag == title then return title end
    if tag:sub(1, #title + 1) == title .. " " then return tag end
    return title .. " " .. tag
end

local function formatMetric(metric)
    if metric == nil then return "" end
    local value = shared.metricText(metric, usageDisplay)
    if quotaWindow ~= "auto" then
        value = tostring(metric.label or quotaWindow) .. ": " .. value
    end
    local left = shared.resetDescription(metric, true)
    if left ~= "" then value = value .. " · " .. left end
    return value
end

-- Native tooltips have no height cap, so limit the number of rows.
local function tooltipSummary(picked, hidden)
    local more = { key = noctalia.tr("ui.title"), value = noctalia.tr("ui.tooltip_more") }
    if failure.code ~= "" then
        return { { key = noctalia.tr("ui.title"), value = noctalia.tr("ui.error." .. failure.code) }, more }
    end
    if #picked == 0 then
        local down = unavailablePinnedEntry()
        if down ~= nil then
            return { { key = tostring(down.display_name or down.id), value = noctalia.tr("ui.unavailable") }, more }
        end
        local waiting = noctalia.tr("ui.waiting")
        if vendor ~= "auto" then
            waiting = noctalia.tr("ui.not_configured", { vendor = pinnedEntryId() })
        elseif autoProviders ~= nil and (type(autoProviders) ~= "table" or next(autoProviders) ~= nil) then
            waiting = noctalia.tr("ui.no_matching_providers")
        end
        return { { key = noctalia.tr("ui.title"), value = waiting } }
    end

    local readings = {}
    local hasQuota, needsPanel = false, false
    local function finishReading(rowKey, value, entry)
        if entry.stale == true then
            value = value .. " · " .. noctalia.tr("ui.stale")
            needsPanel = true
        end
        readings[#readings + 1] = { key = rowKey, value = value }
    end
    local function addReading(title, metrics, selected, entry)
        local first, second = gaugeMetrics(metrics, selected)
        if #metrics > 0 then hasQuota = true end
        if first ~= nil and second ~= nil then
            finishReading(windowTitle(title, first), formatMetric(first), entry)
            finishReading(windowTitle(title, second), formatMetric(second), entry)
            return
        end
        local value = formatMetric(first or second)
        if #metrics > 0 and value == "" and quotaWindow ~= "auto" then
            value = noctalia.tr("ui.window_unavailable")
        end
        if value == "" then value = shared.balanceText(entry) or noctalia.tr("ui.no_usage") end
        finishReading(title, value, entry)
    end
    for _, entry in ipairs(picked) do
        local title = tostring(entry.display_name or entry.id)
        if entry.status == "error" or shared.readFailure(entry) then
            readings[#readings + 1] = { key = title, value = noctalia.tr("ui.unavailable") }
            needsPanel = true
        else
            local models = modelHeadlines(entry)
            if #models > 0 then
                for _, item in ipairs(models) do
                    local metrics = item.metrics
                    local modelTitle = item.displayName or item.model
                    if tostring(entry.id):find("@", 1, true) then modelTitle = title .. " · " .. modelTitle end
                    addReading(modelTitle, metrics, shared.capsuleMetric({ metrics = metrics }, quotaWindow), entry)
                end
            else
                local metrics = type(entry.metrics) == "table" and entry.metrics or {}
                addReading(title, metrics, capsuleMetric(entry), entry)
            end
        end
    end
    local footer = {}
    if hasQuota then
        footer[#footer + 1] = { key = noctalia.tr("ui." .. usageDisplay), value = noctalia.tr("settings.quota_window.option." .. quotaWindow) }
    end
    if hidden > 0 then
        footer[#footer + 1] = { key = noctalia.tr("ui.hidden_label"), value = noctalia.tr("ui.hidden_value", { count = hidden }) }
    end
    local omitted = #readings + #footer > MAX_TOOLTIP_ROWS
    local budget = MAX_TOOLTIP_ROWS - #footer - ((omitted or needsPanel) and 1 or 0)
    local rows = {}
    for i = 1, math.min(budget, #readings) do rows[#rows + 1] = readings[i] end
    for _, row in ipairs(footer) do rows[#rows + 1] = row end
    if omitted or needsPanel then rows[#rows + 1] = more end
    return rows
end

local function tooltip(picked, hidden)
    local rows = tooltipSummary(picked, hidden)
    for _, row in ipairs(rows) do
        row.key = noctalia.string.trim((tostring(row.key):gsub("%s+", " ")))
        row.value = noctalia.string.trim((tostring(row.value):gsub("%s+", " ")))
    end
    return rows
end

local function render()
    local isVertical = type(barWidget.isVertical) == "function" and barWidget.isVertical() or false
    local picked, hidden = displayedEntries()
    -- Keep the last reading visible with a failure indicator.
    local refreshFailed = failure.code ~= "" and #picked > 0

    local children = {}
    for _, entry in ipairs(picked) do
        if #children > 0 then children[#children + 1] = separator(isVertical) end
        local content, hasSubmodels = providerChip(entry, refreshFailed, isVertical)
        if not hasSubmodels then
            local props = { key = "provider-click-" .. tostring(entry.id),
                onClick = function() openDetail(entry.id, nil) end }
            content = isVertical and ui.column(props, { content }) or ui.row(props, { content })
        end
        children[#children + 1] = content
    end

    if #children == 0 then
        children[1] = ui.glyph({
            name = "brain",
            color = failure.code ~= "" and "error" or "on_surface_variant",
        })
    elseif hidden > 0 then
        children[#children + 1] = ui.label({ text = "+" .. tostring(hidden), fontSize = 10,
                                             color = "on_surface_variant", maxLines = 1 })
    end

    if isVertical then
        barWidget.render(ui.column({ gap = 5, align = "center" }, children))
    else
        barWidget.render(ui.row({ gap = 8, align = "center" }, children))
    end
    barWidget.setTooltip(tooltip(picked, hidden))
end

noctalia.state.watch("report", function(value)
    if type(value) == "table" then
        report = value
        filteredEntriesCache, readyEntriesCache, barQuotaEntriesCache = nil, nil, {}
        failure = NO_FAILURE
        render()
    end
end)

noctalia.state.watch("error", function(value)
    local nextFailure = asFailure(value)
    if nextFailure.code == failure.code and nextFailure.detail == failure.detail then return end
    failure = nextFailure
    render()
end)

function onClick()
    local picked = displayedEntries()
    noctalia.state.set("selected", picked[1] ~= nil and picked[1].id or pinnedEntryId())
    noctalia.state.set("bar_model", nil)
    noctalia.state.set("bar_detail", noctalia.getConfig("panel_view") == "provider" and picked[1] ~= nil)
    noctalia.togglePanel("felipeartur/ai-usagebar:panel")
end

function onScroll(_axis, steps, _startsGesture)
    if vendor ~= "auto" or steps == 0 then return end
    local ready = sortedReadyEntries()
    if #ready <= 1 then return end

    scrollOffset = (scrollOffset + (steps > 0 and 1 or -1)) % #ready
    scrollTargetId = ready[scrollOffset + 1].id
    render()
end

report = noctalia.state.get("report")
failure = asFailure(noctalia.state.get("error"))

noctalia.setUpdateInterval(30000)
render()

function update()
    render()
end
