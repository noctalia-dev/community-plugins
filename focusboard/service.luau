--!nonstrict
-- Background singleton service: midnight rollover, cross-entry state sync, and IPC quick-capture.

local Model = require("./lib/model.luau")
local Storage = require("./lib/storage.luau")

local PANEL_ID = "ebadshelby/focusboard:panel"
local cachedState = nil
local cachedRev = -1

local function rolloverOpts()
    local archiveMode = noctalia.getConfig("auto_archive_done")
    if archiveMode ~= "midnight" and archiveMode ~= "week" and archiveMode ~= "manual" then
        archiveMode = "midnight"
    end
    return {
        autoArchive = archiveMode,
    }
end

local function loadStateIfChanged(force)
    local liveRev = noctalia.state.get("rev")
    if not force and cachedState ~= nil and type(liveRev) == "number" and liveRev == cachedRev then
        return cachedState
    end
    cachedState = Storage.load()
    cachedRev = cachedState.rev or 1
    return cachedState
end

local function syncAndCheckRollover(forceReload)
    local opts = rolloverOpts()
    local state = loadStateIfChanged(forceReload)
    local rolled = Model.checkMidnightRollover(state, opts)
    local dueCards = Model.checkDueNotifications(state)
    if rolled or #dueCards > 0 then
        Storage.save(state)
        cachedRev = state.rev or cachedRev
    else
        Storage.publishSummary(state)
    end
    if #dueCards > 0 then
        if noctalia.notify then
            if #dueCards == 1 then
                noctalia.notify("FocusBoard", string.format("Countdown reached: \"%s\"", dueCards[1].title))
            else
                noctalia.notify("FocusBoard", string.format("%d task countdowns reached (\"%s\" and more)", #dueCards, dueCards[1].title))
            end
        end
        Storage.playDoneSound(state.completionSound ~= false)
    end
end

noctalia.setUpdateInterval(30000)

function update()
    -- Fast path: skip disk load & JSON decode unless midnight crossed, a countdown expired,
    -- or summary has not been initialized yet.
    local summary = noctalia.state.get("summary")
    if type(summary) == "table" and summary.lastDate == Model.todayKey() then
        local nextDue = summary.nextDueAt
        if nextDue == nil or nextDue > Model.nowSec() then
            return
        end
    end
    syncAndCheckRollover(false)
end

function onConfigChanged()
    syncAndCheckRollover(true)
end

-- Parse IPC add payload: "Task title" OR "Task title | column | tag"
local function parseAddPayload(payload)
    local parts = {}
    for seg in string.gmatch(payload .. "|", "(.-)|") do
        parts[#parts + 1] = Model.trim(seg)
    end
    return parts[1] or "", parts[2] or "", parts[3] or ""
end

function onIpc(event, payload)
    local opts = rolloverOpts()
    if event == "toggle" then
        noctalia.togglePanel(PANEL_ID)
    elseif event == "toggle-daily" then
        noctalia.state.set("open_tab", { tab = "daily", ts = noctalia.nowMs() })
        noctalia.togglePanel(PANEL_ID)
    elseif event == "add" and type(payload) == "string" then
        local title, colSpec, tagSpec = parseAddPayload(payload)
        if title == "" then
            return
        end
        local addedTitle, colName = nil, nil
        Storage.mutate(function(state)
            Model.checkMidnightRollover(state, opts)
            local col = (colSpec ~= "" and Model.findColumnByName(state, colSpec))
                or Model.findColumnByRole(state, "normal")
                or state.columns[1]
            local tagIds = {}
            if tagSpec ~= "" then
                local tag = Model.findTagByName(state, tagSpec) or Model.addTag(state, tagSpec)
                if tag then
                    tagIds[#tagIds + 1] = tag.id
                end
            end
            local card = Model.addCard(state, col and col.id, title, tagIds)
            if card then
                addedTitle = card.title
                colName = col and col.name or "Board"
            end
        end)
        cachedState = nil
        cachedRev = -1
        if addedTitle and noctalia.notify then
            noctalia.notify("FocusBoard", string.format("Added \"%s\" to %s", addedTitle, colName or "Board"))
        end
    elseif event == "done" and type(payload) == "string" then
        local needle = string.lower(Model.trim(payload))
        if needle == "" then
            return
        end
        local doneTitle = nil
        Storage.mutate(function(state)
            Model.checkMidnightRollover(state, opts)
            local doneCol = Model.findColumnByRole(state, "done")
            if not doneCol then
                return
            end
            for _, card in ipairs(state.cards) do
                if not card.archived and not Model.isCardDone(state, card) then
                    if card.id == payload or string.find(string.lower(card.title), needle, 1, true) then
                        Model.moveCard(state, card.id, doneCol.id, nil)
                        doneTitle = card.title
                        break
                    end
                end
            end
        end)
        cachedState = nil
        cachedRev = -1
        if doneTitle and noctalia.notify then
            noctalia.notify("FocusBoard", string.format("Completed \"%s\"", doneTitle))
        end
    elseif event == "habit" and type(payload) == "string" then
        local toggledTitle, toggledState = nil, false
        Storage.mutate(function(state)
            Model.checkMidnightRollover(state, opts)
            local h = Model.findHabitByQuery(state, payload)
            if h then
                Model.toggleHabit(state, h.id)
                toggledTitle = h.title
                toggledState = h.completedToday
            end
        end)
        cachedState = nil
        cachedRev = -1
        if toggledTitle and noctalia.notify then
            local status = toggledState and "Checked" or "Unchecked"
            noctalia.notify("FocusBoard", string.format("%s \"%s\"", status, toggledTitle))
        end
    elseif event == "archive-done" then
        local count = 0
        Storage.mutate(function(state)
            count = Model.archiveDoneCards(state, 0)
        end)
        cachedState = nil
        cachedRev = -1
        if count > 0 and noctalia.notify then
            noctalia.notify("FocusBoard", string.format("Archived %d completed task%s", count, count == 1 and "" or "s"))
        end
    elseif event == "reset-daily" then
        Storage.mutate(function(state)
            state.lastDate = "1970-01-01"
            Model.checkMidnightRollover(state, opts)
        end)
        cachedState = nil
        cachedRev = -1
    end
end

-- Initial sync on load
syncAndCheckRollover(true)
