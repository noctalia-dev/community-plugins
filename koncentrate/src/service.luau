--!nonstrict
-- Background service for Koncentrate.
-- Owns the Pomodoro timer state machine, chime playback, IPC commands,
-- and persistent To-Do task tree so bar widget, panel, and desktop widget
-- stay perfectly synchronized.

local common = require("./src/common.luau")

local CHIME_NAME = "koncentrate_chime"

-- ── Configuration ────────────────────────────────────────────────────────────

local cfg = {
    focusTime = 25 * 60,
    shortBreakTime = 5 * 60,
    longBreakTime = 15 * 60,
    numberOfSessions = 5,
    timerStyle = "circle",
    playChime = true,
    chimePath = "assets/chime.mp3",
    showNotifications = true,
}

local loadedChimePath = ""
local chimeReady = false

local function expandPath(path: string): string
    if type(path) ~= "string" then
        return ""
    end
    local trimmed = noctalia.string.trim(path)
    if trimmed == "" then
        return ""
    end
    if string.sub(trimmed, 1, 7) == "file://" then
        trimmed = string.sub(trimmed, 8)
    end
    if string.sub(trimmed, 1, 2) == "~/" then
        local home = noctalia.env("HOME") or ""
        if home ~= "" then
            return home .. string.sub(trimmed, 2)
        end
    end
    return trimmed
end

local function loadChimeIfNeeded()
    if not cfg.playChime then
        return
    end
    local path = expandPath(cfg.chimePath)
    if path == "" then
        path = "assets/chime.mp3"
    end
    if path == loadedChimePath and chimeReady then
        return
    end
    loadedChimePath = path
    chimeReady = false
    noctalia.sound.load(CHIME_NAME, path, function(ok, err)
        if loadedChimePath ~= path then
            return
        end
        chimeReady = ok == true
        if not chimeReady then
            noctalia.log("koncentrate: failed to load chime '" .. path .. "': " .. tostring(err))
        end
    end)
end

local function readConfig()
    cfg.focusTime = math.max(1, math.floor(tonumber(noctalia.getConfig("focus_time")) or 25)) * 60
    cfg.shortBreakTime = math.max(1, math.floor(tonumber(noctalia.getConfig("short_break_time")) or 5)) * 60
    cfg.longBreakTime = math.max(1, math.floor(tonumber(noctalia.getConfig("long_break_time")) or 15)) * 60
    cfg.numberOfSessions = math.max(1, math.min(10, math.floor(tonumber(noctalia.getConfig("number_of_sessions")) or 5)))
    cfg.timerStyle = noctalia.getConfig("timer_style") or "circle"
    cfg.playChime = noctalia.getConfig("play_chime") ~= false
    cfg.chimePath = noctalia.getConfig("chime_path") or "assets/chime.mp3"
    cfg.showNotifications = noctalia.getConfig("show_notifications") ~= false
end

-- ── Timer State Machine (1:1 with Plasma Koncentrate) ────────────────────────

local timerState = 0 -- 0: Stopped/Paused, 1: Running
local stateVal = 1 -- 1: Focus 1, 2: Short Break 1, ..., 2*N: Long Break
local initialSeconds = 25 * 60
local counterSeconds = 25 * 60

local tickAnchorSecond: number? = nil
local lastProcessedSecond: number? = nil

local function resetTickClock()
    tickAnchorSecond = nil
    lastProcessedSecond = nil
end

local function phaseDurationFor(sv: number): number
    if sv == (2 * cfg.numberOfSessions) then
        return cfg.longBreakTime
    elseif (sv % 2) == 0 then
        return cfg.shortBreakTime
    else
        return cfg.focusTime
    end
end

local function resetTime()
    initialSeconds = phaseDurationFor(stateVal)
    counterSeconds = initialSeconds
end

local function nextState()
    if stateVal < (cfg.numberOfSessions * 2) then
        stateVal += 1
    else
        stateVal = 1
    end
    resetTime()
end

local function goToPhase(phase: number)
    timerState = 0
    resetTickClock()
    if phase == 0 then
        stateVal = 1
    elseif phase == 1 then
        stateVal = 2
    elseif phase == 2 then
        stateVal = cfg.numberOfSessions * 2
    end
    resetTime()
end

local function incrementTime(seconds: number)
    counterSeconds += seconds
    initialSeconds = math.max(initialSeconds, counterSeconds)
end

local function decrementTime(seconds: number)
    if counterSeconds > seconds then
        counterSeconds -= seconds
    else
        counterSeconds = 0
    end
end

local function publishTimer()
    local progress = 0
    if initialSeconds > 0 then
        progress = math.max(0, math.min(1, counterSeconds / initialSeconds))
    end
    noctalia.state.set(common.STATE_TIMER, {
        timerState = timerState,
        stateVal = stateVal,
        counterSeconds = counterSeconds,
        initialSeconds = initialSeconds,
        progress = progress,
        numberOfSessions = cfg.numberOfSessions,
        timerStyle = cfg.timerStyle,
        display = common.formatTime(counterSeconds),
    })
end

local function notifyPhaseComplete(finishedStateVal: number)
    if cfg.playChime and chimeReady then
        noctalia.sound.play(CHIME_NAME)
    end
    if cfg.showNotifications then
        local bodyKey = "notification.focus_done"
        if common.isLongBreak(finishedStateVal, cfg.numberOfSessions) then
            bodyKey = "notification.long_break_done"
        elseif common.isBreak(finishedStateVal) then
            bodyKey = "notification.short_break_done"
        end
        noctalia.notify(noctalia.tr("app.name"), noctalia.tr(bodyKey))
    end
end

-- ── Task Tree Storage & Mutations ────────────────────────────────────────────

local taskTree: { any } = {}
local idCounter = 0

local function nextItemId(): string
    idCounter += 1
    return string.format("k-%d-%d", math.floor(noctalia.nowMs()), idCounter)
end

local function tasksFilePath(): string?
    local dir = noctalia.pluginDataDir()
    if not dir or dir == "" then
        return nil
    end
    return dir .. "/tasks.json"
end

local function normalizeTask(raw: any): any
    local itemId = (type(raw.id) == "string" and raw.id ~= "") and raw.id or nextItemId()
    return {
        id = itemId,
        type = "task",
        taskName = type(raw.taskName) == "string" and raw.taskName or "",
        done = raw.done == true,
        backgroundColor = common.resolveColorHex(raw.backgroundColor),
        deadline = type(raw.deadline) == "string" and raw.deadline or "",
    }
end

local function normalizeTree(rawList: any): { any }
    local out = {}
    if type(rawList) ~= "table" then
        return out
    end
    for _, raw in ipairs(rawList) do
        if type(raw) == "table" then
            if raw.type == "group" then
                local gId = (type(raw.id) == "string" and raw.id ~= "") and raw.id or nextItemId()
                local children = {}
                if type(raw.children) == "table" then
                    for _, child in ipairs(raw.children) do
                        if type(child) == "table" then
                            table.insert(children, normalizeTask(child))
                        end
                    end
                end
                table.insert(out, {
                    id = gId,
                    type = "group",
                    taskName = type(raw.taskName) == "string" and raw.taskName or "",
                    done = false,
                    backgroundColor = common.resolveColorHex(raw.backgroundColor),
                    isCollapsed = raw.isCollapsed == true,
                    children = children,
                })
            else
                table.insert(out, normalizeTask(raw))
            end
        end
    end
    return out
end

local function loadTasks()
    local path = tasksFilePath()
    if not path then
        taskTree = {}
        return
    end
    local raw = noctalia.readFile(path)
    if type(raw) ~= "string" or raw == "" then
        taskTree = {}
        return
    end
    local ok, decoded = pcall(function()
        return noctalia.json.decode(raw)
    end)
    if ok and type(decoded) == "table" then
        taskTree = normalizeTree(decoded)
    else
        taskTree = {}
    end
end

local function saveTasks()
    local path = tasksFilePath()
    if not path then
        return
    end
    -- Strip unnamed draft entries if any slipped through, mirroring Plasma saveTasks()
    local clean = {}
    for _, item in ipairs(taskTree) do
        if item.type == "group" then
            local cleanChildren = {}
            if type(item.children) == "table" then
                for _, child in ipairs(item.children) do
                    if noctalia.string.trim(child.taskName or "") ~= "" then
                        table.insert(cleanChildren, {
                            id = child.id,
                            type = "task",
                            taskName = child.taskName,
                            done = child.done == true,
                            backgroundColor = child.backgroundColor or "",
                            deadline = child.deadline or "",
                        })
                    end
                end
            end
            if noctalia.string.trim(item.taskName or "") ~= "" then
                table.insert(clean, {
                    id = item.id,
                    type = "group",
                    taskName = item.taskName,
                    backgroundColor = item.backgroundColor or "",
                    isCollapsed = item.isCollapsed == true,
                    children = cleanChildren,
                })
            end
        else
            if noctalia.string.trim(item.taskName or "") ~= "" then
                table.insert(clean, {
                    id = item.id,
                    type = "task",
                    taskName = item.taskName,
                    done = item.done == true,
                    backgroundColor = item.backgroundColor or "",
                    deadline = item.deadline or "",
                })
            end
        end
    end
    local encoded = noctalia.json.encode(clean, true)
    if encoded then
        noctalia.writeFile(path, encoded)
    end
end

local function publishTasks()
    local doneCount, totalCount = common.getTaskStats(taskTree)
    noctalia.state.set(common.STATE_TASKS, {
        tree = taskTree,
        done = doneCount,
        total = totalCount,
    })
end

-- Locate an item by id -> (rootIndex, subIndex_or_nil, item)
local function findById(targetId: string): (number?, number?, any?)
    for rIdx, item in ipairs(taskTree) do
        if item.id == targetId then
            return rIdx, nil, item
        end
        if item.type == "group" and type(item.children) == "table" then
            for sIdx, child in ipairs(item.children) do
                if child.id == targetId then
                    return rIdx, sIdx, child
                end
            end
        end
    end
    return nil, nil, nil
end

local function removeById(targetId: string): any?
    local rIdx, sIdx = findById(targetId)
    if rIdx == nil then
        return nil
    end
    if sIdx == nil then
        return table.remove(taskTree, rIdx)
    else
        return table.remove(taskTree[rIdx].children, sIdx)
    end
end

-- Move an item by drag-and-drop, mirroring Plasma Koncentrate's executeDrop()
-- targetKind:
--   "root"  -> insert at root index `index` (1-based)
--   "nest"  -> append inside group `groupId`
--   "child" -> insert inside group `groupId` at child index `index` (1-based)
local function handleMoveItem(cmd: { [string]: any })
    local dragId = cmd.dragId
    local targetKind = cmd.targetKind
    if type(dragId) ~= "string" or type(targetKind) ~= "string" then
        return
    end

    local sR, sS, dragged = findById(dragId)
    if sR == nil or dragged == nil then
        return
    end

    local draggedIsGroup = (sS == nil and dragged.type == "group")

    -- Mirror Plasma: groups cannot be nested inside groups or placed into child lists
    if draggedIsGroup and (targetKind == "nest" or targetKind == "child") then
        return
    end

    if targetKind == "root" then
        local insertAt = math.floor(tonumber(cmd.index) or (#taskTree + 1))
        local moving = removeById(dragId)
        if not moving then
            return
        end
        if sS == nil and sR < insertAt then
            insertAt -= 1
        end
        insertAt = math.max(1, math.min(insertAt, #taskTree + 1))
        table.insert(taskTree, insertAt, moving)
    elseif targetKind == "nest" then
        local groupId = cmd.groupId
        if type(groupId) ~= "string" or groupId == dragId then
            return
        end
        local moving = removeById(dragId)
        if not moving then
            return
        end
        local tR, tS, group = findById(groupId)
        if tR == nil or tS ~= nil or group == nil or group.type ~= "group" then
            -- Fallback: put back at root so nothing is lost
            table.insert(taskTree, moving)
            return
        end
        moving.type = "task"
        group.children = group.children or {}
        group.isCollapsed = false
        table.insert(group.children, moving)
    elseif targetKind == "child" then
        local groupId = cmd.groupId
        local insertAt = math.floor(tonumber(cmd.index) or 1)
        if type(groupId) ~= "string" or groupId == dragId then
            return
        end
        local origGroup = taskTree[sR]
        local sameGroup = (sS ~= nil and origGroup ~= nil and origGroup.id == groupId)
        local moving = removeById(dragId)
        if not moving then
            return
        end
        local tR, tS, group = findById(groupId)
        if tR == nil or tS ~= nil or group == nil or group.type ~= "group" then
            table.insert(taskTree, moving)
            return
        end
        moving.type = "task"
        group.children = group.children or {}
        if sameGroup and sS ~= nil and sS < insertAt then
            insertAt -= 1
        end
        insertAt = math.max(1, math.min(insertAt, #group.children + 1))
        table.insert(group.children, insertAt, moving)
    end

    saveTasks()
    publishTasks()
end

-- ── Command Dispatcher ───────────────────────────────────────────────────────

local lastNonce = ""

local function handleCommand(cmd: any)
    if type(cmd) ~= "table" or type(cmd.op) ~= "string" then
        return
    end
    if type(cmd.nonce) == "string" and cmd.nonce ~= "" then
        if cmd.nonce == lastNonce then
            return
        end
        lastNonce = cmd.nonce
    end

    local op = cmd.op

    -- Timer operations
    if op == "toggle" then
        timerState = (timerState == 1) and 0 or 1
        resetTickClock()
        publishTimer()
    elseif op == "start" then
        if timerState ~= 1 then
            timerState = 1
            resetTickClock()
            publishTimer()
        end
    elseif op == "pause" then
        if timerState ~= 0 then
            timerState = 0
            resetTickClock()
            publishTimer()
        end
    elseif op == "reset" then
        timerState = 0
        resetTickClock()
        resetTime()
        publishTimer()
    elseif op == "skip" then
        timerState = 0
        resetTickClock()
        nextState()
        publishTimer()
    elseif op == "go_to_phase" then
        goToPhase(tonumber(cmd.phase) or 0)
        publishTimer()
    elseif op == "increment_time" then
        incrementTime(tonumber(cmd.seconds) or 60)
        publishTimer()
    elseif op == "decrement_time" then
        decrementTime(tonumber(cmd.seconds) or 60)
        publishTimer()

    -- Task tree operations
    elseif op == "task_add" then
        local name = noctalia.string.trim(cmd.taskName or "")
        if name == "" then
            return
        end
        local item = {
            id = (type(cmd.id) == "string" and cmd.id ~= "") and cmd.id or nextItemId(),
            type = "task",
            taskName = name,
            done = false,
            backgroundColor = common.resolveColorHex(cmd.backgroundColor),
            deadline = type(cmd.deadline) == "string" and cmd.deadline or "",
        }
        table.insert(taskTree, item)
        saveTasks()
        publishTasks()
    elseif op == "group_add" then
        local name = noctalia.string.trim(cmd.taskName or "")
        if name == "" then
            return
        end
        -- Insert after existing groups, 1:1 with Plasma Koncentrate's New Group button
        local insertPos = 1
        for i, existing in ipairs(taskTree) do
            if existing.type == "group" then
                insertPos = i + 1
            end
        end
        local group = {
            id = (type(cmd.id) == "string" and cmd.id ~= "") and cmd.id or nextItemId(),
            type = "group",
            taskName = name,
            done = false,
            backgroundColor = common.resolveColorHex(cmd.backgroundColor),
            isCollapsed = false,
            children = {},
        }
        table.insert(taskTree, insertPos, group)
        saveTasks()
        publishTasks()
    elseif op == "task_toggle" then
        local _, _, item = findById(cmd.id)
        if item and item.type == "task" then
            item.done = not (item.done == true)
            saveTasks()
            publishTasks()
        end
    elseif op == "group_toggle" then
        local _, _, item = findById(cmd.id)
        if item and item.type == "group" then
            item.isCollapsed = not (item.isCollapsed == true)
            saveTasks()
            publishTasks()
        end
    elseif op == "item_update" then
        local _, _, item = findById(cmd.id)
        if not item then
            return
        end
        local trimmed = noctalia.string.trim(cmd.taskName or "")
        if trimmed == "" then
            -- Empty name on commit removes tasks or empty groups; preserve non-empty groups so children aren't lost
            local hasChildren = (item.type == "group" and type(item.children) == "table" and #item.children > 0)
            if not hasChildren then
                removeById(cmd.id)
            end
        else
            item.taskName = trimmed
            if item.type == "task" and cmd.deadline ~= nil then
                item.deadline = type(cmd.deadline) == "string" and cmd.deadline or ""
            end
        end
        saveTasks()
        publishTasks()
    elseif op == "item_set_color" then
        local _, _, item = findById(cmd.id)
        if item then
            item.backgroundColor = common.resolveColorHex(cmd.backgroundColor)
            saveTasks()
            publishTasks()
        end
    elseif op == "item_remove" then
        if removeById(cmd.id) ~= nil then
            saveTasks()
            publishTasks()
        end
    elseif op == "tasks_clear_done" then
        for i = #taskTree, 1, -1 do
            local item = taskTree[i]
            if item.type == "group" and type(item.children) == "table" then
                for j = #item.children, 1, -1 do
                    if item.children[j].done then
                        table.remove(item.children, j)
                    end
                end
            elseif item.done then
                table.remove(taskTree, i)
            end
        end
        saveTasks()
        publishTasks()
    elseif op == "item_move" then
        handleMoveItem(cmd)
    end
end

-- ── Lifecycle Hooks ──────────────────────────────────────────────────────────

function onConfigChanged()
    local wasAtFull = (timerState == 0 and counterSeconds == initialSeconds)
    readConfig()
    loadChimeIfNeeded()
    local clampedPhase = false
    if stateVal > (cfg.numberOfSessions * 2) then
        stateVal = 1
        timerState = 0
        resetTickClock()
        clampedPhase = true
    end
    if wasAtFull or clampedPhase then
        resetTime()
    end
    publishTimer()
end

local IPC_MAP = {
    toggle = { op = "toggle" },
    start = { op = "start" },
    pause = { op = "pause" },
    reset = { op = "reset" },
    skip = { op = "skip" },
    ["add-minute"] = { op = "increment_time", seconds = 60 },
    ["sub-minute"] = { op = "decrement_time", seconds = 60 },
    ["phase-pomodoro"] = { op = "go_to_phase", phase = 0 },
    ["phase-short-break"] = { op = "go_to_phase", phase = 1 },
    ["phase-long-break"] = { op = "go_to_phase", phase = 2 },
    ["clear-done"] = { op = "tasks_clear_done" },
}

function onIpc(event: string, _payload: any)
    local mapped = IPC_MAP[event]
    if not mapped then
        noctalia.log("koncentrate: unknown IPC event: " .. tostring(event))
        return
    end
    handleCommand(mapped)
end

noctalia.setUpdateInterval(250)

function update()
    if timerState ~= 1 then
        return
    end

    local nowSec = math.floor(noctalia.nowMs() / 1000)
    if tickAnchorSecond == nil then
        tickAnchorSecond = nowSec
        lastProcessedSecond = nowSec
        return
    end
    if nowSec <= (lastProcessedSecond or nowSec) then
        return
    end

    local elapsed = nowSec - (lastProcessedSecond or nowSec)
    lastProcessedSecond = nowSec

    if counterSeconds > elapsed then
        counterSeconds -= elapsed
        publishTimer()
    else
        local finishedStateVal = stateVal
        counterSeconds = 0
        timerState = 0
        resetTickClock()
        notifyPhaseComplete(finishedStateVal)
        nextState()
        publishTimer()
    end
end

-- ── Bootstrap ────────────────────────────────────────────────────────────────

readConfig()
resetTime()
loadChimeIfNeeded()
loadTasks()
publishTimer()
publishTasks()

noctalia.state.watch(common.STATE_CMD, function(cmd)
    handleCommand(cmd)
end)
