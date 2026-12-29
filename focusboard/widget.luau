--!nonstrict
-- Smart FocusBoard bar widget: shows live doing/daily counts, top active DOING task, or minimal icon.
-- Left-click opens Board; right-click jumps directly to Daily & Heatmap.

local Model = require("./lib/model.luau")
local Storage = require("./lib/storage.luau")

local PANEL_ID = "ebadshelby/focusboard:panel"
local isVertical = barWidget.isVertical()

local function truncate(text, maxLen)
    if type(text) ~= "string" then
        return ""
    end
    if #text <= maxLen then
        return text
    end
    return string.sub(text, 1, maxLen - 1) .. "…"
end

local function refreshFromSummary(summary)
    if type(summary) ~= "table" then
        local st = Storage.load()
        Storage.publishSummary(st)
        summary = noctalia.state.get("summary")
    end
    if type(summary) ~= "table" then
        barWidget.render(ui.glyph({ name = "layout-kanban", size = 16, color = "on_surface" }))
        return
    end

    local showCount = summary.showBarCount ~= false
    local mode = showCount and (noctalia.getConfig("bar_display") or "counts") or "icon"
    local doing = summary.doingCount or 0
    local dDone = summary.dailyDone or 0
    local dTotal = summary.dailyTotal or 0
    local allDailyClear = dTotal > 0 and dDone == dTotal
    local accentColor = allDailyClear and "primary" or "on_surface"

    local children = {
        ui.glyph({ name = "layout-kanban", size = 15, color = accentColor }),
    }

    if mode == "doing" and not isVertical then
        if type(summary.topTitle) == "string" and summary.topTitle ~= "" then
            children[#children + 1] = ui.label({
                text = truncate(summary.topTitle, 24),
                color = "on_surface",
                fontWeight = "medium",
            })
            if dTotal > 0 then
                children[#children + 1] = ui.label({
                    text = string.format("%d/%d", dDone, dTotal),
                    color = allDailyClear and "primary" or "on_surface_variant",
                    fontSize = 12,
                })
            end
        elseif doing > 0 or dTotal > 0 then
            local parts = {}
            if doing > 0 then
                parts[#parts + 1] = tostring(doing)
            end
            if dTotal > 0 then
                parts[#parts + 1] = string.format("%d/%d", dDone, dTotal)
            end
            children[#children + 1] = ui.label({
                text = table.concat(parts, " · "),
                color = allDailyClear and "primary" or "on_surface_variant",
                fontWeight = "medium",
            })
        end
    elseif mode == "counts" then
        if isVertical then
            if dTotal > 0 then
                children[#children + 1] = ui.label({
                    text = string.format("%d/%d", dDone, dTotal),
                    color = allDailyClear and "primary" or "on_surface_variant",
                    fontSize = 11,
                    textAlign = "center",
                })
            elseif doing > 0 then
                children[#children + 1] = ui.label({
                    text = tostring(doing),
                    color = "on_surface_variant",
                    fontSize = 11,
                    textAlign = "center",
                })
            end
        else
            local parts = {}
            if doing > 0 then
                parts[#parts + 1] = tostring(doing) .. " active"
            end
            if dTotal > 0 then
                parts[#parts + 1] = string.format("%d/%d daily", dDone, dTotal)
            end
            if #parts > 0 then
                children[#children + 1] = ui.label({
                    text = table.concat(parts, " · "),
                    color = allDailyClear and "primary" or "on_surface_variant",
                    fontWeight = "medium",
                })
            end
        end
    end

    local container = isVertical and ui.column or ui.row
    barWidget.render(container({ gap = 6, align = "center", justify = "center" }, children))

    local rows = {}
    if type(summary.topTitle) == "string" and summary.topTitle ~= "" then
        rows[#rows + 1] = { key = "Active", value = truncate(summary.topTitle, 36) }
    end
    if type(summary.nextDueTitle) == "string" and summary.nextDueTitle ~= "" and type(summary.nextDueAt) == "number" then
        local countdown = Model.formatCountdown(summary.nextDueAt)
        if countdown then
            rows[#rows + 1] = {
                key = "Next Due",
                value = string.format("%s (%s)", truncate(summary.nextDueTitle, 24), countdown),
            }
        end
    end
    rows[#rows + 1] = { key = "Active tasks", value = tostring(doing) .. (doing == 1 and " task" or " tasks") }
    if dTotal > 0 then
        local dailyVal = allDailyClear and "All done!" or string.format("%d / %d", dDone, dTotal)
        rows[#rows + 1] = { key = "Daily", value = dailyVal }
    end
    rows[#rows + 1] = { key = "Today", value = tostring(summary.todayCount or 0) .. " completed" }
    if (summary.streak or 0) > 0 then
        local s = summary.streak
        rows[#rows + 1] = { key = "Streak", value = tostring(s) .. (s == 1 and " day" or " days") }
    end
    rows[#rows + 1] = { key = "L-Click", value = "Kanban Board" }
    rows[#rows + 1] = { key = "R-Click", value = "Daily & Heatmap" }
    barWidget.setTooltip(rows)
end

noctalia.state.watch("summary", function(summary)
    refreshFromSummary(summary)
end)

function update()
    refreshFromSummary(noctalia.state.get("summary"))
end

function onConfigChanged()
    refreshFromSummary(noctalia.state.get("summary"))
end

function onClick()
    noctalia.state.set("open_tab", { tab = "board", ts = noctalia.nowMs() })
    noctalia.togglePanel(PANEL_ID)
end

function onRightClick()
    noctalia.state.set("open_tab", { tab = "daily", ts = noctalia.nowMs() })
    noctalia.togglePanel(PANEL_ID)
end

refreshFromSummary(noctalia.state.get("summary"))
