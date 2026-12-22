--!nonstrict
-- Compact bar widget: displays "Status Window", an icon glyph, or both (configured in Settings).
-- Left-click toggles Status Window; right-click toggles Settings.

local Storage = require("./lib/storage.luau")

local function refreshFromSummary(summary)
    if type(summary) ~= "table" then
        local state = Storage.load()
        Storage.publishSummary(state)
        summary = noctalia.state.get("summary")
    end
    if type(summary) ~= "table" then return end

    local mode = summary.barDisplay or "text"
    local iconName = summary.barIcon or "swords"

    if mode == "icon" then
        barWidget.render(ui.row({ align = "center", justify = "center" }, {
            ui.glyph({ name = iconName, size = 16 }),
        }))
    elseif mode == "both" then
        barWidget.render(ui.row({ gap = 6, align = "center", justify = "center" }, {
            ui.glyph({ name = iconName, size = 15 }),
            ui.label({ text = "Status Window" }),
        }))
    else
        barWidget.render(ui.row({ align = "center", justify = "center" }, {
            ui.label({ text = "Status Window" }),
        }))
    end

    local dDone = summary.dailyDone or 0
    local dTotal = summary.dailyTotal or 0
    local dailyVal = (dTotal > 0 and dDone == dTotal) and "Quest Cleared!" or (tostring(dDone) .. " / " .. tostring(dTotal))

    local rows = {
        { key = "Player", value = tostring(summary.playerName or "Player") .. " (" .. tostring(summary.rank or "E") .. "-Rank)" },
        { key = "Level",  value = "LV. " .. tostring(summary.level or 1) .. " (" .. tostring(summary.xp or 0) .. " / " .. tostring(summary.xpNeeded or 100) .. " XP)" },
        { key = "Daily",  value = dailyVal },
    }
    if (summary.todayXp or 0) > 0 then
        table.insert(rows, { key = "Today", value = "+" .. tostring(summary.todayXp) .. " XP" })
    end
    if summary.fatigued then
        table.insert(rows, { key = "Status", value = "[FATIGUED]" })
    end
    table.insert(rows, { key = "L-Click", value = "Status Window" })
    table.insert(rows, { key = "R-Click", value = "Settings" })

    barWidget.setTooltip(rows)
end

noctalia.state.watch("summary", function(summary)
    refreshFromSummary(summary)
end)

function update()
    refreshFromSummary(noctalia.state.get("summary"))
end

function onClick()
    noctalia.togglePanel("ebadshelby/status-window:panel")
end

function onRightClick()
    noctalia.togglePanel("ebadshelby/status-window:settings")
end

refreshFromSummary(noctalia.state.get("summary"))
