--!nonstrict
-- Top bar widget for Noctalia v5 daybar.

local tracker = require("./lib/tracker.luau")

local PANEL_ID = "zharfanfw/daybar:panel"
local lastSignature = ""

local function stateGlyph(state)
    if state == "running" then
        return "player-play"
    elseif state == "paused" then
        return "player-pause"
    end
    return "player-stop"
end

local function refresh()
    local now = os.time()
    local data = tracker.load()
    local state = tracker.sessionState(data)
    local active = data.active_session

    -- Poll every second only while actively running; keep idle/paused lightweight.
    noctalia.setUpdateInterval(state == "running" and 1000 or 15000)

    local glyph = stateGlyph(state)
    local text
    if active then
        local elapsed = tracker.sessionElapsed(data, now)
        text = string.format("%s  %s", active.activity, tracker.formatClock(elapsed))
    elseif data.selected_activity and data.selected_activity ~= "" then
        text = data.selected_activity
    else
        text = "Idle"
    end

    local sig = state .. "|" .. glyph .. "|" .. text
    if sig ~= lastSignature then
        lastSignature = sig
        barWidget.setGlyph(glyph)
        barWidget.setText(text)
    end
end

noctalia.state.watch(tracker.STATE_KEY, function()
    lastSignature = ""
    refresh()
end)

function update()
    refresh()
end

function onClick()
    noctalia.togglePanel(PANEL_ID)
end

function onRightClick()
    local data = tracker.load()
    local state = tracker.sessionState(data)

    if state == "running" then
        tracker.apply(tracker.pause)
    elseif state == "paused" and data.active_session then
        local act = data.active_session.activity
        tracker.apply(function(fresh, now)
            return tracker.start(fresh, act, now)
        end)
    else
        noctalia.togglePanel(PANEL_ID)
        return
    end

    lastSignature = ""
    refresh()
end
