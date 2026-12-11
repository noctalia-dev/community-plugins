--!nonstrict

local shared = require("./shared.luau")
local providerGlyph, parseIso = shared.providerGlyph, shared.parseIso
local resetClock = shared.resetClock
local ratio, severityRole = shared.ratio, shared.severityRole
local modelHeadlines, isCritical = shared.modelHeadlines, shared.isCritical
local modelGlyph = shared.modelGlyph
local modelDisplayName = shared.modelDisplayName
local pace = shared.pace
local requestRefresh = shared.requestRefresh
local providerWarning, unavailable, readFailure = shared.warning, shared.unavailable, shared.readFailure
local saysError, transportError = shared.saysError, shared.transportError
local NO_FAILURE, asFailure = shared.NO_FAILURE, shared.asFailure

local CARD = { gap = 5, padding = 10, radius = shared.cornerRadius(10), fill = "surface_container",
               border = "outline_variant/0.16", borderWidth = 1 }

local MAX_VISIBLE_TABS = 10

-- Leave room for the native frame within the manifest height limit.
local MAX_VIEWPORT_HEIGHT = 608

local report = nil
local polling = false
local refreshQueued = false
local showDiagnostics = false
local isOpen = false
local hasTimedReadings = false
local priorityRowsCache = nil
local showOverview = true
local hoveredAccount = nil
local hoveredTab = nil
local overviewSelection = nil
local selectedModel = nil
local selectedModelAccountId = nil
local expandedDiagnosticKey = nil
local catalog = nil
local catalogLoading = false
local catalogError = false

local failure = NO_FAILURE
local visibleEntriesCache = nil
-- Keep the last healthy plan so failed readings can detect a changed allowance.
local lastHealthyPlans = {}

local function displayMode()
    return noctalia.getConfig("usage_display") == "remaining" and "remaining" or "used"
end

local function percentText(metric)
    local mode = displayMode()
    local text = shared.percentText(metric, mode)
    if text ~= "—" and shared.isRemaining(metric, mode) then text = text .. " " .. noctalia.tr("ui.remaining") end
    return text
end

-- Reset and regeneration metadata already have dedicated rows.
local function usageDetailText(detail)
    local head = tostring(detail or ""):match("^[^·]*") or ""
    head = noctalia.string.trim(head)
    if head:lower():find("^resets?%s+in") then return "" end
    if head:lower():find("^regenerates?%s+") then return "" end
    return head
end

local function visibleAccountEntries()
    if visibleEntriesCache == nil then visibleEntriesCache = shared.entries(report) end
    return visibleEntriesCache
end

local function selectedAccountEntry()
    local wanted = noctalia.state.get("selected")
    local list = visibleAccountEntries()
    for _, entry in ipairs(list) do
        if entry.id == wanted then return entry end
    end
    return list[1]
end

local function updatedText(entry)
    local at = parseIso(entry and entry.fetched_at)
    if at == nil then return "" end
    local minutes = math.floor((os.time() - at) / 60)
    if minutes < 1 then return noctalia.tr("ui.updated_now") end
    return noctalia.tr("ui.updated_ago", { minutes = minutes })
end

local function severityWord(section)
    local severity = tostring(section and section.severity or "")
    if severity ~= "high" and severity ~= "critical" then return nil end
    return noctalia.tr("ui.severity." .. severity)
end

local function windowTiming(section, estimatePace)
    local paceText, _, paceWord = pace(section and section.detail)
    local elapsed = shared.elapsedPercent(section and section.detail)
    if elapsed == nil then
        local at = parseIso(section and section.reset_at)
        local win = tonumber(section and section.window_secs)
        if at ~= nil and win ~= nil and win > 0 then
            local rem = math.max(0, at - os.time())
            if rem <= win then
                elapsed = math.floor(((win - rem) / win) * 100 + 0.5)
            end
        end
    end
    if estimatePace and paceText == "" and elapsed ~= nil then
        local percent = tonumber(section and section.percent)
        local reset = parseIso(section and section.reset_at)
        if percent ~= nil and percent >= 0 and percent <= 100 and reset ~= nil and reset > os.time() then
            local delta = math.floor(percent + 0.5) - elapsed
            paceWord = math.abs(delta) <= 5 and "even" or delta > 0 and "ahead" or "behind"
            paceText = noctalia.tr("ui.pace_" .. paceWord, { points = math.abs(delta) })
        end
    end
    local remaining = shared.isRemaining(section, displayMode())
    local timePercent = elapsed ~= nil and elapsed >= 0 and elapsed <= 100
        and (remaining and (100 - elapsed) or elapsed) or nil
    local timeTooltip = timePercent ~= nil and noctalia.tr(
        remaining and "ui.time_remaining" or "ui.elapsed", { percent = timePercent }) or nil
    return paceText, paceWord, elapsed, timePercent, timeTooltip
end

local function metricRows(section, title, estimatePace)
    local percent = shared.displayPercent(section, displayMode())
    local tint = severityRole(section, "on_surface")
    local fill = severityRole(section, "primary")
    local value = tostring(section.value or ""):gsub(" of ", " / ")
    local showValue = value ~= "" and not value:match("^%d+%.?%d*%%$")
    if showValue and shared.isRemaining(section, displayMode()) then value = value .. " " .. noctalia.tr("ui.used") end

    local clock = resetClock(section)
    if clock ~= "" and type(section.regen) == "string" and noctalia.string.trim(section.regen) ~= "" then
        clock = noctalia.tr("ui.regenerates_at", { amount = section.regen, time = clock })
    end
    local paceText, paceWord, _, timePercent, timeTooltip = windowTiming(section, estimatePace)
    local resetStr = shared.resetDescription(section)

    local displayTitle = tostring(title or "")

    local rightMeta = {}
    local word = severityWord(section)
    if word ~= nil then
        rightMeta[#rightMeta + 1] = ui.label({ text = word, fontSize = 10,
            color = isCritical(section) and "error" or severityRole(section, "secondary") })
    end
    rightMeta[#rightMeta + 1] = ui.label({ text = percentText(section), fontSize = 16,
        fontWeight = "semibold", color = tint, textAlign = "right" })

    local topRow = ui.row({ gap = 8, align = "center" }, {
        ui.column({ maxWidth = 180, tooltip = timeTooltip ~= nil
            and (displayTitle .. " · " .. timeTooltip) or displayTitle }, {
            ui.label({
                text = displayTitle,
                fontSize = 11,
                fontWeight = "medium",
                color = "on_surface",
                maxLines = 1,
            }),
        }),
        ui.spacer({ flexGrow = 1 }),
        ui.row({ gap = 5, align = "center", justify = "end" }, rightMeta),
    })

    local progressBar = percent ~= nil and ui.progress({
        progress = ratio(percent),
        fill = fill,
        track = "on_surface/0.08",
        radius = shared.cornerRadius(3),
        height = 5,
    })

    local bottomRowElements = {}
    if resetStr ~= "" then
        bottomRowElements[#bottomRowElements + 1] = ui.row({ gap = 4, align = "center", tooltip = clock ~= "" and clock or nil }, {
            ui.glyph({ name = "clock", size = 10, color = "on_surface/0.8" }),
            ui.label({ text = resetStr, fontSize = 11, color = "on_surface/0.8",
                       maxLines = 1, maxWidth = paceText ~= "" and 190 or 340 }),
        })
    end

    local subRight = {}
    if paceText ~= "" then
        local paceColor = paceWord == "ahead" and "secondary"
            or "on_surface/0.8"
        local paceIcon = paceWord == "ahead" and "trending-up"
            or paceWord == "behind" and "trending-down"
            or "check"
        subRight[#subRight + 1] = ui.row({ gap = 3, align = "center" }, {
            ui.glyph({ name = paceIcon, size = 10, color = paceColor }),
            ui.label({ text = paceText, fontSize = 10, fontWeight = "medium", color = paceColor, maxLines = 1 }),
        })
    end

    local body = { topRow }
    if progressBar then body[#body + 1] = progressBar end
    if progressBar and timePercent ~= nil then
        body[#body + 1] = ui.progress({ progress = ratio(timePercent), height = 2,
            radius = shared.cornerRadius(1), fill = "on_surface_variant/0.32", track = "on_surface/0.04" })
    end

    if showValue then
        body[#body + 1] = ui.label({ text = value, fontSize = 11,
                                    color = "on_surface/0.8", maxLines = 2 })
    end

    if #bottomRowElements > 0 or #subRight > 0 then
        body[#body + 1] = ui.row({ gap = 6, align = "center" }, {
            ui.row({ gap = 4, align = "center" }, bottomRowElements),
            ui.spacer({ flexGrow = 1 }),
            ui.row({ gap = 4, align = "center", justify = "end" }, subRight),
        })
    end

    local rest = usageDetailText(section.detail)
    if rest ~= "" then
        body[#body + 1] = ui.label({ text = rest, fontSize = 10, color = "on_surface/0.8" })
    end

    return body
end

local function cardStyle(gap, fill, border)
    return { gap = gap, padding = CARD.padding, radius = CARD.radius,
             fill = fill or CARD.fill, border = border or CARD.border,
             borderWidth = CARD.borderWidth }
end

local function priorityDetails(entry, scoped)
    if noctalia.getConfig("show_priorities") ~= true or entry == nil then return nil end
    if priorityRowsCache == nil then priorityRowsCache = shared.priorities(report) or false end
    local rows = priorityRowsCache or nil
    local row = nil
    for _, candidate in ipairs(rows or {}) do
        if candidate.entry.id == entry.id then row = candidate; break end
    end
    local body = {
        ui.separator({ orientation = "horizontal", color = "outline_variant", opacity = 0.15 }),
        ui.label({ text = noctalia.tr(scoped and "ui.priority_scope_account" or "ui.priorities"),
            fontSize = 11, fontWeight = "semibold", color = "on_surface", maxLines = 2 }),
    }
    if row == nil then
        body[#body + 1] = ui.label({ text = noctalia.tr(rows == nil and "ui.priorities_unavailable"
            or "ui.priority_not_reported"), fontSize = 11, color = "on_surface/0.8", maxLines = 3 })
        return ui.column({ key = "inline-priority", gap = 4 }, body)
    end
    local old = failure.code ~= "" or row.stale
    local role = row.urgent and "secondary" or "on_surface"
    body[#body + 1] = ui.label({ text = noctalia.tr(row.recommended and not old
        and "ui.priority_recommended" or "ui.priority_status." .. row.status),
        fontSize = 11, color = row.recommended and not old and "primary" or role, maxLines = 2 })
    if row.unused_percent ~= nil then
        body[#body + 1] = ui.label({ text = noctalia.tr("ui.priority_unused", { percent = row.unused_percent }),
            fontSize = 12, color = role, maxLines = 2 })
    end
    if row.remaining_percent ~= nil then
        body[#body + 1] = ui.label({ text = noctalia.tr("ui.priority_remaining", { percent = row.remaining_percent }),
            fontSize = 11, color = "on_surface/0.8", maxLines = 2 })
    end
    local reset = shared.countdown(row)
    if reset ~= "" then
        body[#body + 1] = ui.row({ tooltip = resetClock(row) }, {
            ui.label({ text = noctalia.tr("ui.quota_reset", { time = reset }), fontSize = 11,
                color = "on_surface/0.8", maxLines = 2 }),
        })
    end
    if row.session_exhausted then
        body[#body + 1] = ui.label({ text = noctalia.tr("ui.priority_session_blocked"),
            fontSize = 11, color = "on_surface/0.8", maxLines = 2 })
    end
    if old then
        body[#body + 1] = ui.label({ text = noctalia.tr(row.expired and "ui.priority_expired" or "ui.stale_hint"),
            fontSize = 11, color = "on_surface/0.8", maxLines = 2 })
    end
    if report.priority_history_available == false then
        body[#body + 1] = ui.label({ text = noctalia.tr("ui.priorities_no_history"),
            fontSize = 11, color = "on_surface/0.8", maxLines = 2 })
    end
    return ui.column({ key = "inline-priority", gap = 4 }, body)
end

local function quotaCard(name, readings, priority, highlighted, estimatePace)
    local titled = name ~= ""
    local body = {}
    if titled then
        body[#body + 1] = ui.row({ gap = 6, align = "center" }, {
            ui.glyph({ name = modelGlyph(name), size = 13, color = "on_surface/0.8" }),
            ui.label({ text = modelDisplayName(name), fontSize = 12, fontWeight = "semibold",
                       color = "on_surface", maxLines = 1 }),
        })
    end
    for index, reading in ipairs(readings) do
        if index > 1 then
            body[#body + 1] = ui.box({ height = 1, fill = "outline_variant/0.10" })
        end
        for _, node in ipairs(metricRows(reading.section, reading.title, estimatePace)) do
            body[#body + 1] = node
        end
    end
    if priority ~= nil then body[#body + 1] = priority end
    local style = highlighted and cardStyle(CARD.gap, CARD.fill, "primary") or cardStyle(CARD.gap)
    if name ~= "" then style.key = "model-card-" .. name end
    return ui.column(style, body)
end

local function blockCard(section)
    local label = tostring(section.label or "")
    local isResetCredits = label == "Reset credits"
    local isUnavailable = label == "Unavailable"
    local isCredits = label == "Credits"

    local iconName = isResetCredits and "ticket"
        or isUnavailable and "circle-off"
        or isCredits and "coin"
        or "info-circle"
    local iconColor = isResetCredits and "primary"
        or isUnavailable and "error"
        or isCredits and "secondary"
        or "on_surface/0.8"

    local body = {
        ui.row({ gap = 6, align = "center" }, {
            ui.glyph({ name = iconName, size = 13, color = iconColor }),
            ui.label({ text = label, fontSize = 12, fontWeight = "bold",
                       color = isUnavailable and "error" or "on_surface", maxLines = 1 }),
        }),
    }
    local lines = type(section.body) == "table" and section.body or {}
    for _, line in ipairs(lines) do
        local text = noctalia.string.trim(tostring(line))
        if text:find(":$") then text = text .. " —" end
        local kind, expiry = text:match("^(.-)%s+·%s+(.+)$")
        if isResetCredits and kind and expiry then
            body[#body + 1] = ui.column({ gap = 1 }, {
                ui.label({ text = kind, fontSize = 11, fontWeight = "medium", color = "on_surface", maxLines = 2 }),
                ui.label({ text = expiry, fontSize = 10, color = "on_surface/0.8", maxLines = 2 }),
            })
        else
            body[#body + 1] = ui.label({
                text = text ~= "" and text or "—",
                fontSize = 11,
                color = "on_surface/0.8",
                maxLines = isResetCredits and 3 or 1,
            })
        end
    end
    return ui.column(cardStyle(CARD.gap,
        isUnavailable and "error/0.06" or nil,
        isUnavailable and "error/0.18" or nil), body)
end

local function noteCard(text, failureLabel)
    local clean = noctalia.string.trim(tostring(text or ""))
    clean = clean:gsub("^[Cc]redentials error:%s*", "")
    local content = {
        ui.label({ text = clean, fontSize = 11, color = "on_surface/0.8",
                   flexGrow = 1, maxLines = 3 }),
    }
    if failureLabel ~= nil and failureLabel ~= "" then
        table.insert(content, 1, ui.label({
            text = failureLabel,
            fontSize = 12,
            fontWeight = "bold",
            color = "error",
        }))
    end
    return ui.row({ gap = 8, align = "start", padding = CARD.padding, radius = CARD.radius,
                    fill = failureLabel and "error/0.07" or "secondary/0.07",
                    border = failureLabel and "error/0.16" or "outline_variant/0.06",
                    borderWidth = CARD.borderWidth }, {
        ui.glyph({ name = "alert-triangle", size = 14, color = failureLabel and "error" or "secondary" }),
        ui.column({ gap = 3, flexGrow = 1 }, content),
    })
end

local function lastReadingAgeText(entry)
    local at = parseIso(entry and entry.fetched_at)
    if at == nil then return noctalia.tr("ui.last_reading_now") end
    local minutes = math.floor((os.time() - at) / 60)
    if minutes < 1 then return noctalia.tr("ui.last_reading_now") end
    return noctalia.tr("ui.last_reading", { minutes = minutes })
end

local function isGeminiPool(section, label)
    return section.model_pool == true
        and (label == "Gemini" or label:match("^Gemini%s") ~= nil)
end

local function groupReadings(items, windowed, entry)
    local order, byName, pools = {}, {}, {}
    local antigravity = windowed and entry ~= nil and shared.baseProvider(entry.id) == "antigravity"
    for _, item in ipairs(items) do
        if item.section.type == "metric" then
            local label = tostring(item.section.label or "")
            local geminiPool = antigravity and isGeminiPool(item.section, label)
            local name = geminiPool and "Gemini" or windowed and label or ""
            if byName[name] == nil then
                byName[name] = {}
                order[#order + 1] = name
            end
            local readings = byName[name]
            if geminiPool then
                pools[name] = pools[name] or {}
                readings = pools[name]
            end
            readings[#readings + 1] = {
                section = item.section,
                title = geminiPool and (label .. (item.window ~= "" and " · " .. item.window or ""))
                    or windowed and item.window or label,
            }
        end
    end
    -- Shared quotas precede model pools within each family.
    for name, readings in pairs(pools) do
        for _, reading in ipairs(readings) do
            byName[name][#byName[name] + 1] = reading
        end
    end
    return order, byName
end

-- Historical readings use text because gauges imply current data.
local function lastReadingCard(entry, items, windowed)
    local order, byName = groupReadings(items, windowed, entry)
    if #order == 0 then return nil end

    local body = {
        ui.label({ text = lastReadingAgeText(entry), fontSize = 12, fontWeight = "semibold",
                   color = "on_surface", maxLines = 1 }),
    }
    for _, name in ipairs(order) do
        local parts = {}
        for _, reading in ipairs(byName[name]) do
            local value = tostring(reading.section.value or "")
            if value == "" or value:match("^%d+%.?%d*%%$") then
                value = percentText(reading.section)
            elseif shared.isRemaining(reading.section, displayMode()) then
                value = value .. " " .. noctalia.tr("ui.used")
            end
            parts[#parts + 1] = noctalia.string.trim(reading.title .. " " .. value)
        end
        local line = table.concat(parts, " · ")
        if name ~= "" then
            body[#body + 1] = ui.row({ gap = 6, align = "center" }, {
                ui.label({ text = modelDisplayName(name), fontSize = 11, color = "on_surface/0.8", maxLines = 1 }),
                ui.spacer({ flexGrow = 1 }),
                ui.label({ text = line, fontSize = 11, color = "on_surface", maxLines = 1 }),
            })
        else
            body[#body + 1] = ui.label({ text = line, fontSize = 11, color = "on_surface",
                                        maxLines = 1 })
        end
    end
    local priority = priorityDetails(entry, windowed)
    if priority ~= nil then body[#body + 1] = priority end
    return ui.column(CARD, body)
end

-- Hide credit blocks only when they have no positive balance or usage.
local function isEmptyCredits(section)
    if section.type ~= "block" then return false end
    local label = tostring(section.label or ""):lower()
    if not label:find("credit", 1, true) then return false end

    local lines = type(section.body) == "table" and section.body or {}
    if #lines == 0 then return true end

    for _, line in ipairs(lines) do
        local text = tostring(line):lower()
        local balanceVal = text:match("balance:%s*(.*)")
        if balanceVal ~= nil then
            local num = tonumber(balanceVal:match("[%d%.]+"))
            if num ~= nil and num > 0 then
                return false
            end
        else
            for numStr in text:gmatch("[%d%.]+") do
                local n = tonumber(numStr)
                if n ~= nil and n > 0 then
                    return false
                end
            end
        end
    end
    return true
end

local function nonMetricSection(section, warned)
    if section.type == "block" then
        if isEmptyCredits(section) then return nil end
        return blockCard(section)
    end

    if section.type == "text" then
        local label = tostring(section.label or "")
        local value = tostring(section.value or "")
        if transportError(label) or transportError(value) then return nil end
        if label:lower() == "warning" or saysError(value) then
            if warned then return nil end
            return noteCard(value)
        end
        if label:lower() == "source" then
            return nil
        end
        local limit, percent = section.limit_cents, section.percent
        if not warned and type(limit) == "number" and limit > 0 and limit < math.huge
            and type(percent) == "number" and percent == percent and math.abs(percent) < math.huge then
            return ui.column(CARD, {
                ui.row({ gap = 6, align = "center" }, {
                    ui.label({ text = label, fontSize = 12, fontWeight = "semibold", color = "on_surface", maxLines = 1 }),
                    ui.spacer({ flexGrow = 1 }),
                    ui.label({ text = value, fontSize = 11, color = "on_surface/0.8", maxLines = 1 }),
                }),
                ui.progress({ progress = ratio(percent), height = 5, radius = shared.cornerRadius(2),
                    fill = severityRole(section, "primary"), track = "on_surface/0.10" }),
            })
        end
        local props = cardStyle(6)
        props.align = "center"
        return ui.row(props, {
            ui.label({ text = label, fontSize = 10, color = "on_surface/0.8" }),
            ui.spacer({ flexGrow = 1 }),
            ui.label({ text = value, fontSize = 10, fontWeight = "medium", color = "on_surface", maxLines = 1 }),
        })
    end

    if section.type == "title" then
        return ui.label({
            text = tostring(section.value or section.label or ""),
            fontSize = 12, fontWeight = "semibold", color = "on_surface",
        })
    end

    -- Keep unknown section types visible for newer CLI reports.
    return ui.label({
        text = tostring(section.value or section.label or section.type or "—"),
        fontSize = 11, color = "on_surface/0.8",
    })
end

local function tabsFitWithNames(candidates)
    if type(candidates) ~= "table" or #candidates <= 1 then return true end
    if #candidates >= 3 then return false end
    local estimated = 100 + (#candidates - 1) * 6 + 6
    for _, candidate in ipairs(candidates) do
        local name = tostring(candidate.display_name or candidate.name or candidate.id or "")
        estimated = estimated + 32 + (#name * 6)
    end
    return estimated <= 350
end

local function tabSizing(count)
    if count <= 4 then
        return { glyphSize = 16, alertSize = 12, paddingH = 10, minHeight = 30, gap = 6 }
    elseif count <= 6 then
        return { glyphSize = 15, alertSize = 11, paddingH = 8, minHeight = 28, gap = 5 }
    elseif count <= 8 then
        return { glyphSize = 14, alertSize = 11, paddingH = 6, minHeight = 26, gap = 4 }
    elseif count <= 10 then
        return { glyphSize = 12, alertSize = 10, paddingH = 4, minHeight = 24, gap = 3 }
    end
    return { glyphSize = 11, alertSize = 10, paddingH = 3, minHeight = 22, gap = 2 }
end

local function accountTab(entry, selected, compact, sizing)
    local tabKey = "provider-" .. tostring(entry.id)
    local hovered = hoveredTab == tabKey
    local displayName = tostring(entry.display_name or entry.name or entry.id or "")
    local broken = entry.status == "error" or unavailable(entry)
    local glyphSize = compact and sizing.glyphSize or 15
    local alertSize = compact and sizing.alertSize or 12
    local paddingH = compact and sizing.paddingH or 10
    local minHeight = compact and sizing.minHeight or 30
    local gap = compact and sizing.gap or 6

    local children = {
        ui.glyph({
            name = providerGlyph(entry.id, entry.brand),
            size = glyphSize,
            color = hovered and "on_hover" or selected and "primary" or "on_surface",
        }),
    }

    if not compact then
        children[#children + 1] = ui.label({
            text = displayName,
            fontSize = 12,
            fontWeight = selected and "bold" or "medium",
            color = hovered and "on_hover" or selected and "primary" or "on_surface",
            maxLines = 1,
        })
    end

    if broken then
        children[#children + 1] = ui.glyph({
            name = "alert-circle",
            size = alertSize,
            color = "error",
        })
    end

    return ui.row({
        key = tabKey,
        gap = gap,
        align = "center",
        justify = "center",
        tooltip = compact and displayName or nil,
        paddingH = paddingH,
        minHeight = minHeight,
        paddingV = 4,
        radius = shared.cornerRadius(8),
        flexGrow = 1,
        fill = hovered and "hover" or selected and "primary/0.12" or "surface_container/0.00",
        border = hovered and "hover" or selected and "primary/0.24" or "outline_variant/0.00",
        borderWidth = 1,
        onHover = function(state)
            local nextHover = state == "true" and tabKey or nil
            if state ~= "true" and hoveredTab ~= tabKey then return end
            if hoveredTab ~= nextHover then hoveredTab = nextHover; render() end
        end,
        onClick = function()
            noctalia.state.set("selected", tostring(entry.id))
            showOverview = false
            render()
        end,
    }, children)
end

local function openUrl(url)
    if type(url) == "string" and url:match("^https://[%w%.%-/_]+$") ~= nil
        and type(noctalia.runAsync) == "function" then
        noctalia.runAsync("xdg-open '" .. url .. "'")
    end
end

local function errorBlock()
    local key = "ui.error." .. failure.code
    local children = {
        ui.row({ gap = 6, align = "center" }, {
            ui.glyph({ name = "alert-circle", size = 18, color = "error" }),
            ui.label({ text = noctalia.tr(key), fontSize = 12, fontWeight = "bold", color = "error" }),
        }),
        ui.label({ text = noctalia.tr(key .. "_hint"), fontSize = 11, color = "on_surface/0.8" }),
    }

    if failure.detail ~= "" then
        children[#children + 1] = ui.label({
            text = failure.detail, fontSize = 11, color = "on_surface/0.8", maxLines = 3,
        })
    end

    local actions = {
        ui.button({
            text = noctalia.tr("ui.retry"), glyph = "refresh",
            variant = "outline", controlSize = "sm",
            enabled = not polling,
            onClick = requestRefresh,
        }),
    }

    if failure.code == "not_installed" then
        children[#children + 1] = ui.label({
            text = "https://github.com/akitaonrails/ai-usagebar",
            fontSize = 11, color = "on_surface", maxLines = 2,
        })
        actions[#actions + 1] = ui.button({
            text = noctalia.tr("ui.install"), glyph = "brand-github",
            variant = "outline", controlSize = "sm",
            onClick = function() openUrl("https://github.com/akitaonrails/ai-usagebar") end,
        })
    end
    children[#children + 1] = ui.row({ gap = 6, align = "center" }, actions)

    return ui.column({ gap = 8, padding = 12, radius = shared.cornerRadius(14),
                       fill = "error/0.06", border = "error/0.12", borderWidth = 1 }, children)
end

local function copySummary(entry)
    if entry == nil then return end
    local parts = { tostring(entry.display_name or entry.id) }
    local sub = tostring(entry.plan or "")
    if sub ~= "" and sub ~= parts[1] then
        parts[#parts + 1] = "(" .. sub .. ")"
    end
    local metricStrs = {}
    local metrics = type(entry.metrics) == "table" and entry.metrics or {}
    for _, m in ipairs(metrics) do
        if type(m) == "table" and m.label and shared.displayPercent(m, displayMode()) ~= nil then
            metricStrs[#metricStrs + 1] = tostring(m.label) .. " " .. percentText(m)
        end
    end
    if #metricStrs == 0 then
        local balance = shared.balanceText(entry)
        if balance ~= nil then metricStrs[#metricStrs + 1] = balance end
    end
    if #metricStrs > 0 then
        parts[#parts + 1] = "· " .. table.concat(metricStrs, " · ")
    end
    if parseIso(entry.fetched_at) ~= nil then
        parts[#parts + 1] = "· " .. noctalia.tr("ui.updated") .. " " .. entry.fetched_at
    end
    if entry.stale == true or failure.code ~= "" or (report and report.stale == true) then
        parts[#parts + 1] = "· " .. noctalia.tr("ui.stale_hint")
    end
    local text = table.concat(parts, " ")
    if type(noctalia.copyToClipboard) == "function" then
        noctalia.copyToClipboard(text, "text/plain")
    end
end

local function statusIndicator(entry)
    if failure.code ~= "" then
        return ui.row({ gap = 4, align = "center" }, {
            ui.glyph({ name = "clock-exclamation", size = 12, color = "secondary" }),
            ui.label({ text = noctalia.tr("ui.stale_hint"), fontSize = 11,
                color = "on_surface/0.8", maxLines = 1 }),
            ui.button({ text = noctalia.tr("ui.retry"), glyph = "refresh",
                variant = "ghost", controlSize = "sm", enabled = not polling,
                onClick = requestRefresh }),
        })
    end
    if entry == nil then return nil end
    if entry.stale == true then
        return ui.row({ gap = 4, align = "center" }, {
            ui.glyph({ name = "clock-exclamation", size = 12, color = "secondary" }),
            ui.label({ text = noctalia.tr("ui.stale_hint"), fontSize = 11,
                color = "on_surface/0.8", maxLines = 1 }),
        })
    end
    if unavailable(entry) then
        return ui.label({ text = noctalia.tr("ui.unavailable"), fontSize = 11,
            color = "error", maxLines = 1 })
    end

    if type(entry.metrics) ~= "table" or #entry.metrics == 0 then
        return ui.label({ text = shared.balanceText(entry) or noctalia.tr("ui.waiting"), fontSize = 11,
            color = "on_surface/0.8", maxLines = 1 })
    end

    local models = modelHeadlines(entry)
    if #models == 0 then
        models = { { displayName = "", glyph = providerGlyph(entry.id, entry.brand), metrics = entry.metrics } }
    end
    local notices = {}
    for _, model in ipairs(models) do
        local affected = {}
        for index, metric in ipairs(model.metrics or {}) do
            local percent = type(metric) == "table" and tonumber(metric.percent) or nil
            if percent ~= nil and percent > 50 then
                local fallback = shared.baseProvider(entry.id) == "antigravity" and "" or tostring(metric.label or "")
                local window = shared.windowLabel(metric, fallback)
                if metric.window_secs == nil then
                    local label = window:lower()
                    window = label:match("(%d+h)$") or label:match("(%d+d)$")
                        or (label:match("weekly$") and "7d") or window
                end
                affected[#affected + 1] = { metric = metric, percent = percent,
                    window = window, index = index }
            end
        end
        table.sort(affected, function(a, b)
            local aBlocked, bBlocked = a.percent >= 100, b.percent >= 100
            if aBlocked ~= bBlocked then return aBlocked end
            if aBlocked and bBlocked then
                local aReset = parseIso(a.metric.reset_at) or 0
                local bReset = parseIso(b.metric.reset_at) or 0
                if aReset ~= bReset then return aReset > bReset end
            end
            if a.percent ~= b.percent then return a.percent > b.percent end
            if (a.window == "7d") ~= (b.window == "7d") then return a.window == "7d" end
            return a.index < b.index
        end)
        if affected[1] ~= nil then
            affected[1].model = model
            affected[1].modelIndex = #notices + 1
            notices[#notices + 1] = affected[1]
        end
    end

    if #notices > 0 then
        table.sort(notices, function(a, b)
            local aBlocked, bBlocked = a.percent >= 100, b.percent >= 100
            if aBlocked ~= bBlocked then return aBlocked end
            if aBlocked then
                local aReset = parseIso(a.metric.reset_at) or 0
                local bReset = parseIso(b.metric.reset_at) or 0
                if aReset ~= bReset then return aReset > bReset end
            end
            if a.percent ~= b.percent then return a.percent > b.percent end
            return a.modelIndex < b.modelIndex
        end)
        local pills = {}
        for index = 1, math.min(#notices, 2) do
            local item = notices[index]
            local metric = item.metric
            local blocked = item.percent >= 100
            local role = blocked and "error" or severityRole(metric, "primary")
            local fullName = tostring(item.model.displayName or "")
            local modelName = fullName == "Claude & GPT OSS" and "OSS" or fullName:gsub("^Gemini (%d+)", "G%1")
            local severity = tostring(metric.severity or "")
            local reading = percentText(metric)
            local detail = blocked and noctalia.tr("ui.quota_exhausted")
                or (severity == "high" or severity == "critical")
                    and noctalia.tr("ui.severity." .. severity)
                or reading
            local left = blocked and shared.fixedCountdown(metric) or ""
            if left ~= "" then detail = detail .. " · " .. noctalia.tr("ui.quota_reset", { time = left }) end
            local content = { ui.glyph({ name = item.model.glyph, size = 9, color = role }) }
            if modelName ~= "" then
                content[#content + 1] = ui.label({ key = "status-name", text = modelName, fontSize = 9,
                    fontWeight = "bold", color = role, maxLines = 1, maxWidth = 48 })
            end
            content[#content + 1] = ui.label({ text = (item.window ~= "" and item.window .. " " or "")
                .. reading, fontSize = 9, fontWeight = "bold", color = role, maxLines = 1 })
            pills[#pills + 1] = ui.row({ key = "status-pill-" .. tostring(item.model.model or "provider"), gap = 2, align = "center", paddingH = 4,
                paddingV = 1, radius = shared.cornerRadius(5), fill = role .. "/0.10",
                border = role .. "/0.20", borderWidth = 1,
                tooltip = (fullName ~= "" and fullName .. " " or "")
                    .. (item.window ~= "" and item.window .. " " or "") .. reading .. " · " .. detail }, content)
        end
        if #notices > 2 then
            pills[#pills + 1] = ui.row({ tooltip = noctalia.tr("ui.more_statuses", { count = #notices - 2 }) }, {
                ui.label({ text = "+" .. tostring(#notices - 2), fontSize = 10, color = "on_surface/0.8" }),
            })
        end
        return ui.row({ key = "status-tags", gap = 4, align = "center" }, pills)
    end
    return nil
end

local function detailPane(entry)
    local children = {}

    local cards = {}
    local sections = entry ~= nil and type(entry.sections) == "table" and entry.sections or {}

    local windowed = false
    local heading = ""
    local items = {}
    for _, section in ipairs(sections) do
        if type(section) == "table" then
            local text = section.type == "text"
            if text and noctalia.string.trim(tostring(section.value or "")) == "" then
                heading = tostring(section.label or "")
                windowed = windowed or heading ~= ""
            elseif section.type ~= "spacer" then
                items[#items + 1] = { section = section, window = heading }
            end
        end
    end

    local warning = entry ~= nil and providerWarning(entry) or ""
    if warning ~= "" then
        local failureLabel = readFailure(entry) and noctalia.tr("ui.error.failed") or nil
        cards[#cards + 1] = noteCard(warning, failureLabel)
        local id = tostring(entry.id or "")
        local previous = lastHealthyPlans[id]
        local current = tostring(entry.plan or "")
        -- A plan change requires a nonempty plan name in both reports.
        if previous ~= nil and previous ~= "" and current ~= "" and previous ~= current then
            cards[#cards + 1] = ui.label({ text = noctalia.tr("ui.plan_changed"), fontSize = 11,
                                           color = "on_surface/0.8", maxLines = 2 })
        else
            local record = lastReadingCard(entry, items, windowed)
            if record ~= nil then cards[#cards + 1] = record end
        end
    else
        local order, byName = groupReadings(items, windowed, entry)
        for _, name in ipairs(order) do
            local cardName = name
            local readings = byName[name]
            if not windowed and entry ~= nil then
                cardName = ""
                for _, reading in ipairs(readings) do
                    local label = tostring(reading.title):lower()
                    if label:match("5h$") then
                        reading.title = noctalia.tr("ui.session")
                    elseif label:match("weekly$") then
                        reading.title = noctalia.tr("ui.weekly")
                    end
                end
            end
            cards[#cards + 1] = quotaCard(cardName, readings, priorityDetails(entry, windowed),
                entry.id == selectedModelAccountId and name == selectedModel,
                shared.baseProvider(entry.id) == "antigravity")
        end
    end

    for _, item in ipairs(items) do
        if item.section.type ~= "metric" then
            local card = nonMetricSection(item.section, warning ~= "")
            if card ~= nil then cards[#cards + 1] = card end
        end
    end

    if #cards > 0 then
        children[#children + 1] = ui.scroll({ gap = 8,
            paddingV = 2, align = "stretch", flexGrow = 1,
            revealKey = selectedModel ~= nil and entry.id == selectedModelAccountId
                and "model-card-" .. selectedModel or nil }, cards)
    elseif entry ~= nil then
        children[#children + 1] = ui.row({ gap = 6, align = "center" }, {
            ui.glyph({ name = "info-circle", size = 14, color = "on_surface/0.8" }),
            ui.label({ text = noctalia.tr("ui.no_usage"), fontSize = 11, color = "on_surface/0.8" }),
        })
        children[#children + 1] = ui.spacer({ flexGrow = 1 })
    end

    return ui.column({ gap = 6, paddingH = 0, paddingV = 0, flexGrow = 1,
                       align = "stretch" }, children)
end

local function requestCatalog()
    noctalia.state.set("command", { action = "catalog", at = noctalia.nowMs() })
end

local function diagnosticsButton(iconOnly)
    return ui.button({
        text = not iconOnly and noctalia.tr(showDiagnostics and "ui.back_to_usage" or "ui.provider_setup") or nil,
        tooltip = iconOnly and noctalia.tr("ui.provider_setup") or nil,
        glyph = showDiagnostics and "arrow-left" or "stethoscope",
        variant = "ghost", controlSize = "sm",
        onClick = function()
            showDiagnostics = not showDiagnostics
            if showDiagnostics then
                expandedDiagnosticKey = nil
                requestCatalog()
            end
            render()
        end,
    })
end

local function recoveryGuidanceKey(entry, cause, missingCredential)
    local text = cause:lower()
    if readFailure(entry) then return "ui.diagnostics_update_cli" end
    if shared.terminalAuth(entry) or text:match("http%s*:?%s*40[13]") then
        if shared.baseProvider(entry.id) == "antigravity" then return "ui.diagnostics_antigravity_auth" end
        return "ui.diagnostics_login"
    end
    if text:find("429", 1, true) or text:find("rate limit", 1, true)
        or text:find("timeout", 1, true) or text:find("timed out", 1, true)
        or text:find("temporar", 1, true) or text:match("http%s*:?%s*5%d%d") then
        return "ui.diagnostics_retry"
    end
    if text:find("authentication failed", 1, true) or text:find("auth failed", 1, true)
        or (text:find("authentication error", 1, true)
            and (text:find("expired", 1, true) or text:find("invalid", 1, true)
                or text:find("reject", 1, true) or text:find("unauthorized", 1, true))) then
        return "ui.diagnostics_login"
    end
    if shared.baseProvider(entry.id) == "antigravity" then return "ui.diagnostics_local_app" end
    if text:find("no api key", 1, true) or missingCredential then return "ui.diagnostics_configure" end
    return "ui.diagnostics_check_cli"
end

local function refreshDiagnostics()
    noctalia.state.set("command", { action = "diagnostics", at = noctalia.nowMs() })
end

local function diagnosticsPane()
    local expandedFound = false
    local function diagnosticCard(name, cause, guidance, details, identity)
        local key = tostring(identity or "global") .. "\0" .. name .. "\0" .. cause .. "\0" .. tostring(details or "")
        local expanded = details ~= nil and expandedDiagnosticKey == key
        if expanded then expandedFound = true end
        local children = {
            ui.label({ text = name, fontSize = 12, fontWeight = "semibold", color = "on_surface", maxLines = 2 }),
            ui.label({ text = cause, fontSize = 11, color = "on_surface/0.8", maxLines = 4 }),
            ui.label({ text = noctalia.tr(guidance), fontSize = 11, color = "on_surface", maxLines = 3 }),
        }
        if details ~= nil and details ~= "" and details ~= cause then
            children[#children + 1] = ui.button({ text = noctalia.tr("ui.details"),
                glyph = expanded and "chevron-up" or "chevron-down", variant = "outline", controlSize = "sm",
                onClick = function()
                    if expanded then expandedDiagnosticKey = nil else expandedDiagnosticKey = key end
                    render()
                end })
            if expanded then
                children[#children + 1] = ui.label({ text = details, fontSize = 11,
                    color = "on_surface/0.8", maxLines = 0 })
            end
        end
        return ui.column(cardStyle(6, "error/0.04", "error/0.16"), children)
    end
    local rows = {}
    local problems, disabledProviders = 0, {}
    local missingCredentials = {}
    local validCatalog = not catalogError and not catalogLoading
        and type(catalog) == "table" and type(catalog.vendors) == "table"
    local vendors = validCatalog and catalog.vendors or {}
    for _, vendor in ipairs(vendors) do
        if type(vendor) == "table" then
            local id = shared.baseProvider(vendor.id)
            if vendor.enabled == false then disabledProviders[id] = true end
            missingCredentials[id] = vendor.enabled == true and vendor.needs_credential == true
                and vendor.configured == false and id ~= "antigravity"
        end
    end
    if failure.code ~= "" then
        rows[#rows + 1] = diagnosticCard(noctalia.tr("ui.error." .. failure.code),
            noctalia.tr("ui.unavailable"),
            failure.code == "not_installed" and "ui.error.not_installed_hint" or "ui.diagnostics_retry",
            failure.detail ~= "" and failure.detail or nil)
        problems = problems + 1
    elseif report == nil or report.stale == true then
        rows[#rows + 1] = diagnosticCard(noctalia.tr("ui.diagnostics_usage_status"),
            noctalia.tr(report == nil and "ui.waiting" or "ui.stale_hint"),
            "ui.diagnostics_retry")
        problems = problems + 1
    end
    local rawEntries = type(report) == "table" and type(report.entries) == "table" and report.entries or {}
    for _, entry in ipairs(rawEntries) do
        local base = type(entry) == "table" and shared.baseProvider(entry.id) or ""
        local message = type(entry) == "table" and tostring(entry.error or ""):lower() or ""
        local defaultAccount = type(entry) == "table" and not tostring(entry.id or ""):find("@", 1, true)
        local missingDefault = defaultAccount and (message:find("no api key", 1, true)
            or (missingCredentials[base] and message:find("no such file", 1, true)))
        if type(entry) == "table" and not disabledProviders[base] and not missingDefault
            and (entry.status == "error" or unavailable(entry)
            or shared.terminalAuth(entry) or entry.stale == true) then
            local cause = providerWarning(entry)
            if cause == "" then
                local sections = type(entry.sections) == "table" and entry.sections or {}
                for _, section in ipairs(sections) do
                    if type(section) == "table" and section.type == "text"
                        and (tostring(section.label or ""):lower() == "unavailable"
                            or transportError(section.label) or transportError(section.value)) then
                        local label = tostring(section.label or "")
                        local value = tostring(section.value or "")
                        cause = transportError(label) and not transportError(value)
                            and (label .. ": " .. value) or (value ~= "" and value or label)
                        if cause ~= "" then break end
                    end
                end
            end
            if cause == "" then cause = noctalia.tr(entry.stale == true and "ui.stale_hint" or "ui.unavailable") end
            local historical = failure.code ~= "" or report.stale == true
            local guidance = historical and "ui.diagnostics_recheck" or recoveryGuidanceKey(entry, cause, missingCredentials[base])
            local configuring = guidance == "ui.diagnostics_configure"
            rows[#rows + 1] = diagnosticCard(tostring(entry.display_name or entry.name or entry.id or ""),
                configuring and noctalia.tr("ui.setup_required") or noctalia.tr(entry.stale == true and "ui.stale_hint" or "ui.unavailable"),
                guidance, cause, "entry:" .. tostring(entry.id or ""))
            problems = problems + 1
        end
    end
    if catalogLoading then
        rows[#rows + 1] = ui.label({ text = noctalia.tr("ui.setup_loading"), fontSize = 12, color = "on_surface/0.8" })
    end
    if not validCatalog then
        rows[#rows + 1] = ui.label({ text = noctalia.tr("ui.setup_unavailable"), fontSize = 12,
            color = "on_surface/0.8", maxLines = 3 })
    elseif #vendors == 0 then
        rows[#rows + 1] = ui.label({ text = noctalia.tr("ui.setup_empty"), fontSize = 12, color = "on_surface/0.8" })
    end
    if not expandedFound then expandedDiagnosticKey = nil end
    if validCatalog and report ~= nil and problems == 0 then
        rows[#rows + 1] = ui.label({ text = noctalia.tr("ui.diagnostics_no_problems"), fontSize = 12, color = "on_surface/0.8" })
    end
    local controls = { ui.button({ text = noctalia.tr("ui.refresh"), glyph = "refresh",
        variant = "outline", controlSize = "sm", enabled = not catalogLoading and not polling,
        onClick = refreshDiagnostics }) }
    return ui.column({ gap = 8, flexGrow = 1, align = "stretch" }, {
        ui.row({ gap = 8, align = "center" }, controls),
        ui.scroll({ gap = 8, flexGrow = 1, align = "stretch" }, rows),
    })
end

local function openAccount(entry)
    noctalia.state.set("selected", tostring(entry.id))
    showOverview = false
    render()
end

local function refreshButton()
    return ui.button({
        glyph = polling and "loader-2" or refreshQueued and "clock" or "refresh",
        variant = "ghost", controlSize = "sm",
        tooltip = noctalia.tr(polling and "ui.refreshing"
            or refreshQueued and "ui.refresh_queued" or "ui.refresh"),
        enabled = not polling, onClick = requestRefresh,
    })
end

local function closeButton()
    return ui.button({ glyph = "x", variant = "ghost", controlSize = "sm",
        tooltip = noctalia.tr("ui.close"),
        onClick = function() panel.close() end })
end

local function overviewMetricNode(metric, label)
    local text = shared.metricText(metric, displayMode())
    local left = shared.countdown(metric)
    local _, paceWord, _, timePercent = windowTiming(metric, true)
    local reading = { ui.label({ text = label, fontSize = 11, color = "on_surface/0.8", maxLines = 1,
        maxWidth = 185, flexGrow = 1 }) }
    if left ~= "" then
        reading[#reading + 1] = ui.row({ gap = 3, align = "center" }, {
            ui.glyph({ name = "clock", size = 10, color = "on_surface_variant" }),
            ui.label({ text = left, fontSize = 10, color = "on_surface/0.8", maxLines = 1 }),
        })
    end
    if paceWord ~= nil then
        local paceColor = paceWord == "ahead" and "secondary" or "on_surface/0.8"
        local paceIcon = paceWord == "ahead" and "trending-up"
            or paceWord == "behind" and "trending-down"
            or "check"
        reading[#reading + 1] = ui.glyph({ name = paceIcon, size = 11, color = paceColor })
    end
    reading[#reading + 1] = ui.label({ text = text, fontSize = 14, fontWeight = "semibold",
        minWidth = 42, textAlign = "right", color = severityRole(metric, "on_surface") })
    local children = { ui.row({ gap = 5, align = "center" }, reading) }
    local percent = shared.displayPercent(metric, displayMode())
    if percent ~= nil then
        children[#children + 1] = ui.progress({ progress = ratio(percent), height = 4, radius = shared.cornerRadius(2),
            fill = severityRole(metric, "primary"), track = "on_surface/0.10" })
        if timePercent ~= nil then
            children[#children + 1] = ui.progress({ progress = ratio(timePercent), height = 2, radius = shared.cornerRadius(1),
                fill = "on_surface_variant/0.32", track = "on_surface/0.04" })
        end
    end
    return ui.column({ gap = 3, align = "stretch" }, children)
end

local function antigravityOverviewGroups(entry)
    local order, byName, pools = {}, {}, {}
    for _, metric in ipairs(type(entry.metrics) == "table" and entry.metrics or {}) do
        if type(metric) == "table" then
            local rawLabel = tostring(metric.label or "")
            local geminiPool = isGeminiPool(metric, rawLabel)
            local family = geminiPool and "Gemini" or rawLabel
            if byName[family] == nil then
                byName[family] = {}
                order[#order + 1] = family
            end
            local windowKey = shared.metricWindow(metric)
            local windowLabel = windowKey ~= nil and noctalia.tr("ui." .. windowKey) or ""
            local rowLabel = (geminiPool or windowLabel == "")
                and (rawLabel .. (windowLabel ~= "" and " · " .. windowLabel or ""))
                or windowLabel
            local target = geminiPool and (pools[family] or {}) or byName[family]
            if geminiPool then pools[family] = target end
            target[#target + 1] = { metric = metric, label = rowLabel }
        end
    end
    for family, list in pairs(pools) do
        for _, item in ipairs(list) do
            byName[family][#byName[family] + 1] = item
        end
    end
    return order, byName
end

local function overviewCard(entry)
    local name = tostring(entry.display_name or entry.name or entry.id or "")
    local old = entry.stale == true or failure.code ~= ""
    local body = { ui.row({ gap = 8, align = "center" }, {
        ui.glyph({ name = providerGlyph(entry.id, entry.brand), size = 16, color = "on_surface" }),
        ui.label({ text = name, fontSize = 12, fontWeight = "semibold", color = "on_surface",
            maxLines = 1, maxWidth = 300, flexGrow = 1 }),
    }) }
    local isAntigravity = shared.baseProvider(entry.id) == "antigravity"
    local count, familyOverhead = 0, 0
    if isAntigravity then
        local order, byName = antigravityOverviewGroups(entry)
        familyOverhead = #order * 24
        for _, family in ipairs(order) do
            body[#body + 1] = ui.box({ height = 1, fill = "outline_variant/0.10" })
            if family ~= "" then
                body[#body + 1] = ui.row({ gap = 6, align = "center" }, {
                    ui.glyph({ name = modelGlyph(family), size = 13, color = "on_surface/0.8" }),
                    ui.label({ text = modelDisplayName(family), fontSize = 11, fontWeight = "semibold",
                        color = "on_surface", maxLines = 1 }),
                })
            end
            for _, item in ipairs(byName[family]) do
                count = count + 1
                body[#body + 1] = overviewMetricNode(item.metric, item.label)
            end
        end
    else
        for _, metric in ipairs(type(entry.metrics) == "table" and entry.metrics or {}) do
            if type(metric) == "table" and metric.model_pool ~= true then
                count = count + 1
                if count <= 3 then
                    body[#body + 1] = overviewMetricNode(metric, tostring(metric.label or ""))
                end
            end
        end
        if count > 3 then
            body[#body + 1] = ui.label({ text = noctalia.tr("ui.more_windows", { count = count - 3 }),
                fontSize = 10, color = "on_surface/0.8" })
        end
    end
    if count == 0 then
        body[#body + 1] = ui.label({ text = shared.balanceText(entry) or noctalia.tr("ui.no_usage"),
            fontSize = 12, fontWeight = "bold", color = "on_surface" })
    end
    if readFailure(entry) then
        body[#body + 1] = ui.label({ text = noctalia.tr("ui.error.failed"), fontSize = 11, color = "error" })
    end
    local stamp = updatedText(entry)
    if old or stamp ~= "" then
        body[#body + 1] = ui.row({ gap = 4, align = "center" }, {
            ui.glyph({ name = old and "history" or "clock", size = 10, color = "on_surface/0.8" }),
            ui.label({ text = old and noctalia.tr("ui.stale_hint") or stamp,
                fontSize = 10, color = "on_surface/0.8", maxLines = 2 }),
            old and stamp ~= "" and ui.label({ text = stamp, fontSize = 10,
                color = "on_surface/0.8", maxLines = 2 }) or nil,
        })
    end
    return ui.column({ key = "overview-" .. tostring(entry.id), gap = 6, padding = CARD.padding, radius = CARD.radius,
        fill = "surface_container", borderWidth = 1,
        border = hoveredAccount == entry.id and "hover"
            or overviewSelection == entry.id and "primary/0.40" or CARD.border,
        onHover = function(state)
            local nextHover = state == "true" and entry.id or nil
            if state ~= "true" and hoveredAccount ~= entry.id then return end
            if hoveredAccount ~= nextHover then hoveredAccount = nextHover; render() end
        end,
        onClick = function() openAccount(entry) end }, body),
        50 + familyOverhead + math.min(count, isAntigravity and math.huge or 3) * 36
            + (not isAntigravity and count > 3 and 16 or 0)
end

local function renderOverview(candidates)
    local selected = selectedAccountEntry()
    if selected ~= nil and noctalia.state.get("selected") ~= selected.id then
        noctalia.state.set("selected", selected.id)
    end
    local selectedIndex = 1
    for index, entry in ipairs(candidates) do
        if selected ~= nil and entry.id == selected.id then selectedIndex = index; break end
    end
    local first = math.floor((selectedIndex - 1) / 4) * 4 + 1
    local last = math.min(#candidates, first + 3)
    local cards, height = {}, 120
    for index = first, last do
        local entry = candidates[index]
        local card, cardHeight = overviewCard(entry)
        cards[#cards + 1] = card
        height = height + cardHeight
    end
    if #cards == 0 then
        cards[#cards + 1] = ui.label({ text = noctalia.tr("ui.no_usage"), fontSize = 12, color = "on_surface/0.8" })
        cards[#cards + 1] = ui.label({ text = noctalia.tr("ui.empty_hint"), fontSize = 11,
            color = "on_surface/0.8", maxLines = 3 })
    end
    local footer = {}
    if #candidates > 4 then
        footer[#footer + 1] = ui.spacer({ flexGrow = 1 })
        footer[#footer + 1] = ui.button({ glyph = "chevron-left", variant = "ghost", controlSize = "sm",
            tooltip = noctalia.tr("ui.previous_page"), enabled = first > 1,
            onClick = function() noctalia.state.set("selected", candidates[math.max(1, first - 4)].id); render() end })
        footer[#footer + 1] = ui.label({ text = tostring(first) .. "–" .. tostring(last) .. " / " .. tostring(#candidates),
            fontSize = 10, color = "on_surface/0.8" })
        footer[#footer + 1] = ui.button({ glyph = "chevron-right", variant = "ghost", controlSize = "sm",
            tooltip = noctalia.tr("ui.next_page"), enabled = last < #candidates,
            onClick = function() noctalia.state.set("selected", candidates[math.min(#candidates, last + 1)].id); render() end })
    elseif failure.code ~= "" then
        footer[#footer + 1] = ui.label({ text = noctalia.tr("ui.stale_hint"), fontSize = 10,
            color = "secondary", maxLines = 1 })
    end
    panel.render(ui.column({ key = "overview", height = math.max(220, math.min(MAX_VIEWPORT_HEIGHT, height)), gap = 5,
        paddingH = 10, paddingV = 8, align = "stretch", flexGrow = 1 }, {
        ui.row({ gap = 8, paddingH = 4, align = "center" }, {
            ui.glyph({ name = "brain", size = 18, color = "primary" }),
            ui.label({ text = noctalia.tr("ui.title"), fontSize = 14, fontWeight = "bold", color = "on_surface" }),
            ui.spacer({ flexGrow = 1 }),
            ui.row({ gap = 4, align = "center" }, {
                refreshButton(), diagnosticsButton(true),
                ui.button({ glyph = "settings", variant = "ghost", controlSize = "sm",
                    tooltip = noctalia.tr("ui.settings"), onClick = function() noctalia.openSettings() end }),
                closeButton(),
            }),
        }),
        ui.row({ gap = 8, paddingV = 4, align = "center" }, {
            ui.label({ text = noctalia.tr("ui.overview"), fontSize = 11, fontWeight = "medium", color = "on_surface_variant" }),
            ui.spacer({ flexGrow = 1 }),
            ui.label({ text = noctalia.tr("ui.account_count", { count = #candidates }), fontSize = 10,
                color = "on_surface_variant", maxLines = 1 }),
        }),
        ui.scroll({ key = "overview-scroll", gap = 8, align = "stretch", flexGrow = 1,
            revealKey = "overview-" .. tostring(noctalia.state.get("selected") or "") }, cards),
        ui.row({ gap = 4, align = "center" }, footer),
    }))
end

local function detailHeight(entry)
    local height = 195
    local sections = type(entry) == "table" and type(entry.sections) == "table" and entry.sections or {}
    local groups, seenGroups = 0, {}
    local isAntigravity = entry ~= nil and shared.baseProvider(entry.id) == "antigravity"
    local windowed = false
    for _, section in ipairs(sections) do
        if type(section) == "table" and section.type == "text"
            and noctalia.string.trim(tostring(section.value or "")) == ""
            and tostring(section.label or "") ~= "" then
            windowed = true
            break
        end
    end
    for _, section in ipairs(sections) do
        if type(section) == "table" then
            if section.type == "metric" then
                local paceText = windowTiming(section, isAntigravity)
                local hasTiming = shared.resetDescription(section) ~= "" or paceText ~= ""
                height = height + (hasTiming and 58 or 36)
                local value = tostring(section.value or "")
                if value ~= "" and not value:match("^%d+%.?%d*%%$") then height = height + 18 end
                if usageDetailText(section.detail) ~= "" then height = height + 14 end
                local label = tostring(section.label or "")
                local group = (isAntigravity and windowed and isGeminiPool(section, label)) and "Gemini"
                    or (windowed and label or "")
                if not seenGroups[group] then
                    seenGroups[group] = true
                    groups = groups + 1
                end
            elseif section.type == "block" and not isEmptyCredits(section) then
                height = height + 30 + math.min(type(section.body) == "table" and #section.body or 0, 8) * 16
            elseif section.type == "text" then
                local label = tostring(section.label or "")
                local value = tostring(section.value or "")
                if value ~= "" and label:lower() ~= "source"
                    and not transportError(label) and not transportError(value) then
                    height = height + 28
                end
            end
        end
    end
    height = height + groups * 28
    return math.max(220, math.min(MAX_VIEWPORT_HEIGHT, height))
end

function render()
    CARD.radius = shared.cornerRadius(10)
    panel.setWantsSecondTicks(isOpen and not showDiagnostics and hasTimedReadings)
    if not isOpen then return end
    priorityRowsCache = nil
    if showDiagnostics then
        panel.render(ui.column({ key = "diagnostics", gap = 10, padding = 12, flexGrow = 1, align = "stretch" }, {
            ui.row({ gap = 8, align = "center" }, {
                ui.label({ text = noctalia.tr("ui.provider_setup"), fontSize = 14,
                    fontWeight = "bold", color = "on_surface" }),
                ui.spacer({ flexGrow = 1 }),
                diagnosticsButton(),
            }),
            ui.separator({ orientation = "horizontal", color = "outline_variant", opacity = 0.15 }),
            diagnosticsPane(),
        }))
        return
    end
    local entry = selectedAccountEntry()
    if failure.code ~= "" and entry == nil then
        panel.render(ui.column({ key = "error", height = 320, flexGrow = 1, padding = 14, align = "center", justify = "center" }, {
            ui.column({ gap = 10, width = 320 }, {
                ui.row({ gap = 8, align = "center" }, {
                    ui.glyph({ name = "brain", size = 18, color = "primary" }),
                    ui.label({ text = noctalia.tr("ui.title"), fontSize = 15,
                               fontWeight = "bold", color = "on_surface" }),
                }),
                errorBlock(),
                diagnosticsButton(),
            }),
        }))
        return
    end

    local candidates = visibleAccountEntries()

    if showOverview and #candidates ~= 1 then renderOverview(candidates); return end
    if #candidates == 1 then showOverview = false end

    local compactTabs = not tabsFitWithNames(candidates)
    local shownProviders = math.min(#candidates, MAX_VISIBLE_TABS)
    local visibleTabs = (#candidates > 1 and 1 or 0) + shownProviders + (#candidates > MAX_VISIBLE_TABS and 2 or 0)
    local sizing = tabSizing(visibleTabs)
    local selectedIndex = 1
    for index, candidate in ipairs(candidates) do
        if entry ~= nil and candidate.id == entry.id then selectedIndex = index end
    end
    local start = math.max(1, math.min(selectedIndex - math.floor(MAX_VISIBLE_TABS / 2), #candidates - MAX_VISIBLE_TABS + 1))
    local tabs = {}
    if #candidates > 1 then
        tabs[#tabs + 1] = ui.row({ key = "overview-tab", gap = compactTabs and sizing.gap or 6, align = "center", justify = "center",
            paddingH = compactTabs and sizing.paddingH or 10, minHeight = compactTabs and sizing.minHeight or 30,
            paddingV = 4, radius = shared.cornerRadius(8), flexGrow = 1,
            fill = hoveredTab == "overview-tab" and "hover" or "surface_container/0.00",
            border = hoveredTab == "overview-tab" and "hover" or "outline_variant/0.00", borderWidth = 1,
            onHover = function(state)
                local nextHover = state == "true" and "overview-tab" or nil
                if state ~= "true" and hoveredTab ~= "overview-tab" then return end
                if hoveredTab ~= nextHover then hoveredTab = nextHover; render() end
            end,
            tooltip = compactTabs and noctalia.tr("ui.overview") or nil,
            onClick = function() hoveredAccount, overviewSelection, hoveredTab = nil, nil, nil; showOverview = true; render() end }, {
            ui.glyph({ name = "layout-grid", size = compactTabs and sizing.glyphSize or 15, color = hoveredTab == "overview-tab" and "on_hover" or "on_surface" }),
            not compactTabs and ui.label({ text = noctalia.tr("ui.overview"), fontSize = 12,
                fontWeight = "medium", color = hoveredTab == "overview-tab" and "on_hover" or "on_surface", maxLines = 1 }) or nil,
        })
    end
    if #candidates > MAX_VISIBLE_TABS then
        tabs[#tabs + 1] = ui.button({ glyph = "chevron-left", variant = "ghost", controlSize = "sm",
            tooltip = noctalia.tr("ui.previous_account"),
            onClick = function() openAccount(candidates[(selectedIndex - 2 + #candidates) % #candidates + 1]) end })
    end
    for index = start, math.min(#candidates, start + MAX_VISIBLE_TABS - 1) do
        local candidate = candidates[index]
        tabs[#tabs + 1] = accountTab(candidate, entry ~= nil and candidate.id == entry.id,
            compactTabs, sizing)
    end
    if #candidates > MAX_VISIBLE_TABS then
        tabs[#tabs + 1] = ui.button({ glyph = "chevron-right", variant = "ghost", controlSize = "sm",
            tooltip = noctalia.tr("ui.next_account"),
            onClick = function() openAccount(candidates[selectedIndex % #candidates + 1]) end })
    end

    local headerActions = {}
    local providerActions = {}
    local updatedRow = nil

    local fetched = parseIso(entry and entry.fetched_at)
    if fetched ~= nil then
        updatedRow = ui.row({ gap = 3, align = "center", tooltip = updatedText(entry) }, {
            ui.glyph({ name = "clock", size = 10, color = "on_surface/0.8" }),
            ui.label({
                text = noctalia.tr("ui.updated") .. " " .. noctalia.formatTime(noctalia.timeFormat(), fetched),
                fontSize = 11,
                color = "on_surface/0.8",
            }),
        })
    end

    if entry ~= nil then
        providerActions[#providerActions + 1] = ui.button({
            glyph = "copy",
            variant = "ghost",
            controlSize = "sm",
            tooltip = noctalia.tr("ui.copy_summary"),
            onClick = function() copySummary(entry) end,
        })
        local dashUrl = shared.providerDashboard(entry.id)
        if dashUrl ~= nil then
            providerActions[#providerActions + 1] = ui.button({
                glyph = "external-link",
                variant = "ghost",
                controlSize = "sm",
                tooltip = noctalia.tr("ui.open_dashboard"),
                onClick = function() openUrl(dashUrl) end,
            })
        end
    end

    headerActions[#headerActions + 1] = refreshButton()
    headerActions[#headerActions + 1] = diagnosticsButton(true)
    headerActions[#headerActions + 1] = ui.button({
        glyph = "settings",
        variant = "ghost", controlSize = "sm",
        tooltip = noctalia.tr("ui.settings"),
        onClick = function() noctalia.openSettings() end,
    })
    headerActions[#headerActions + 1] = closeButton()

    local topChildren = {
        ui.row({ gap = 8, align = "center" }, {
            ui.glyph({ name = "brain", size = 18, color = "primary" }),
            ui.label({ text = noctalia.tr("ui.title"), fontSize = 14, fontWeight = "bold", color = "on_surface" }),
            ui.spacer({ flexGrow = 1 }),
            ui.row({ gap = 4, align = "center" }, headerActions),
        }),
    }

    if #tabs > 0 then
        topChildren[#topChildren + 1] = ui.row({ key = "tabs-dock", gap = compactTabs and sizing.gap or 4, padding = 3, radius = shared.cornerRadius(10),
            fill = "surface_container/0.50", align = "center", justify = "center" }, tabs)
    end

    if compactTabs and entry ~= nil then
        local activeDisplayName = tostring(entry.display_name or entry.name or entry.id or ""):gsub("%s*·.*$", ""):gsub("@.*$", "")
        local plan = noctalia.string.trim(tostring(entry.plan or ""))
        local showPlan = plan ~= "" and plan ~= activeDisplayName
            and plan:lower() ~= tostring(entry.name or ""):lower()
            and plan:lower() ~= shared.baseProvider(entry.id):lower()
        local identityRow = {
            ui.label({ text = activeDisplayName, fontSize = 12, fontWeight = "semibold",
                color = "on_surface", maxLines = 1, maxWidth = 200, flexGrow = 1 }),
        }
        if showPlan then
            identityRow[#identityRow + 1] = ui.spacer({ flexGrow = 1 })
            identityRow[#identityRow + 1] = ui.label({ text = plan, fontSize = 11,
                color = "on_surface/0.75", maxLines = 1, maxWidth = 150 })
        end
        topChildren[#topChildren + 1] = ui.row({ key = "identity-row", gap = 6, paddingH = 2,
            align = "center" }, identityRow)
    end

    local footer = nil
    local status = statusIndicator(entry)
    if updatedRow ~= nil or status ~= nil or #providerActions > 0 then
        local providerMeta = {}
        if updatedRow ~= nil then providerMeta[#providerMeta + 1] = updatedRow end
        if status ~= nil then providerMeta[#providerMeta + 1] = status end
        providerMeta[#providerMeta + 1] = ui.spacer({ flexGrow = 1 })
        for _, action in ipairs(providerActions) do providerMeta[#providerMeta + 1] = action end
        footer = ui.row({ key = "meta-row", gap = 4, paddingH = 4, align = "center" }, providerMeta)
    end

    -- Use different root keys because native controls retain layout properties.
    panel.render(ui.column({ key = "usage", height = detailHeight(entry), gap = 6, paddingH = 10, paddingV = 8, flexGrow = 1, align = "stretch" }, {
        ui.column({ gap = 6, paddingH = 2 }, topChildren),
        ui.separator({ orientation = "horizontal", color = "outline_variant", opacity = 0.15 }),
        entry ~= nil and detailPane(entry) or ui.column({ gap = 10, padding = 12,
            flexGrow = 1, align = "center", justify = "center" }, {
            ui.label({ text = noctalia.tr("ui.no_usage"), fontSize = 12, color = "on_surface/0.8" }),
            diagnosticsButton(),
        }),
        footer,
    }))
end

local function updateReportMetadata()
    local seen = {}
    hasTimedReadings = false
    local function timed(value)
        if hasTimedReadings or type(value) ~= "table" then return end
        if parseIso(value.fetched_at) ~= nil or parseIso(value.reset_at) ~= nil then hasTimedReadings = true end
    end
    for _, entry in ipairs(visibleAccountEntries()) do
        if type(entry) == "table" then
            timed(entry)
            for _, metric in ipairs(type(entry.metrics) == "table" and entry.metrics or {}) do timed(metric) end
            for _, section in ipairs(type(entry.sections) == "table" and entry.sections or {}) do timed(section) end
            local id = tostring(entry.id or "")
            -- Keep the last healthy plan during an outage.
            if unavailable(entry) then
                seen[id] = lastHealthyPlans[id]
            else
                seen[id] = tostring(entry.plan or "")
            end
        end
    end
    for _, row in ipairs(type(report) == "table" and type(report.ranking) == "table" and report.ranking or {}) do
        timed(row)
    end
    lastHealthyPlans = seen
end

noctalia.state.watch("report", function(value)
    if type(value) == "table" then
        report = value
        visibleEntriesCache = nil
        failure = NO_FAILURE
        updateReportMetadata()
        render()
    end
end)

noctalia.state.watch("error", function(value)
    local nextFailure = asFailure(value)
    if nextFailure.code == failure.code and nextFailure.detail == failure.detail then return end
    failure = nextFailure
    render()
end)

noctalia.state.watch("polling", function(value)
    if polling == (value == true) then return end
    polling = value == true
    render()
end)

noctalia.state.watch("refresh_queued", function(value)
    if refreshQueued == (value == true) then return end
    refreshQueued = value == true
    render()
end)

noctalia.state.watch("catalog", function(value)
    catalog = value
    if showDiagnostics then render() end
end)

noctalia.state.watch("catalog_loading", function(value)
    if catalogLoading == (value == true) then return end
    catalogLoading = value == true
    if showDiagnostics then render() end
end)

noctalia.state.watch("catalog_error", function(value)
    if catalogError == (value == true) then return end
    catalogError = value == true
    if showDiagnostics then render() end
end)

function onOpen(context)
    isOpen = true
    hoveredAccount, overviewSelection, hoveredTab = nil, nil, nil
    expandedDiagnosticKey = nil
    showDiagnostics = context == "setup"
    local barDetail = noctalia.state.get("bar_detail") == true
    selectedModel = noctalia.state.get("bar_model")
    selectedModelAccountId = selectedModel ~= nil and noctalia.state.get("selected") or nil
    noctalia.state.set("bar_model", nil)
    noctalia.state.set("bar_detail", nil)
    showOverview = context == "overview" or ((context == nil or context == "") and not barDetail)
    catalog = noctalia.state.get("catalog")
    catalogLoading = noctalia.state.get("catalog_loading") == true
    catalogError = noctalia.state.get("catalog_error") == true
    if not showDiagnostics and not showOverview and type(context) == "string" and context ~= "" then
        noctalia.state.set("selected", context)
    end
    if showDiagnostics then requestCatalog() else requestRefresh() end
    report = noctalia.state.get("report")
    visibleEntriesCache = nil
    updateReportMetadata()
    failure = asFailure(noctalia.state.get("error"))
    polling = noctalia.state.get("polling") == true
    refreshQueued = noctalia.state.get("refresh_queued") == true
    render()
end

function update()
    if isOpen and not showDiagnostics and hasTimedReadings then render() end
end

function onConfigChanged()
    render()
end

function onClose()
    isOpen = false
    hoveredAccount, overviewSelection, hoveredTab = nil, nil, nil
    noctalia.state.set("bar_detail", nil)
    noctalia.state.set("bar_model", nil)
    selectedModel, selectedModelAccountId = nil, nil
    panel.setWantsSecondTicks(false)
end

function onKey(chord, pressed)
    if not pressed then return end
    local lower = tostring(chord or ""):lower()
    if lower == "escape" then
        if type(panel.close) == "function" then panel.close() end
    elseif lower == "o" and #visibleAccountEntries() > 1 then
        showDiagnostics = false
        hoveredAccount, overviewSelection, hoveredTab = nil, nil, nil
        showOverview = true
        render()
    elseif not showDiagnostics and showOverview and (lower == "return" or lower == "enter") then
        local entry = selectedAccountEntry()
        if entry ~= nil then openAccount(entry) end
    elseif lower == "r" then
        if showDiagnostics then refreshDiagnostics() else requestRefresh() end
    elseif not showDiagnostics and (lower == "up" or lower == "down" or lower == "left" or lower == "right") then
        local list = visibleAccountEntries()
        local currentIndex = 1
        local current = selectedAccountEntry()
        for index, candidate in ipairs(list) do
            if current ~= nil and candidate.id == current.id then
                currentIndex = index
                break
            end
        end
        if #list > 1 then
            local nextIndex = (lower == "up" or lower == "left") and ((currentIndex - 2 + #list) % #list + 1)
                                                                 or ((currentIndex % #list) + 1)
            noctalia.state.set("selected", list[nextIndex].id)
            if showOverview then overviewSelection = list[nextIndex].id end
            render()
        end
    end
end

render()
