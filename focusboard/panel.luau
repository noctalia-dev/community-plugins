--!nonstrict
-- FocusBoard Main Panel ([[panel]] id = "panel").
-- Two-Tab Hub: Board (TODO / DOING / DONE) | Daily & Activity (Habits + 30-week Heatmap).

local Model = require("./lib/model.luau")
local Storage = require("./lib/storage.luau")
local BoardView = require("./views/board.luau")
local DetailView = require("./views/detail.luau")
local DailyView = require("./views/daily.luau")
local ManageView = require("./views/manage.luau")

local AUTOSAVE_IDLE_TICKS = 2
local PANEL_PADDING = 14

local data = nil
local lastLoadedRev = -1
local closeButton = true
local notesDirty = false
local stateDirty = false
local idleTicks = 0
local lastOpenTabTs = 0
local lastMinuteTick = ""

local uiState = {
    activeTab = "board", -- "board" | "daily"
    openCardId = nil,
    manageOpen = false,
    editing = nil,
    inputRev = 1,
    showAllDone = false,
    revealCardId = nil,
    revealSubtaskId = nil,
    subtaskPage = 1,
    detailMode = "preview", -- "preview" | "edit"
    timerEditorOpen = false,
    timerRev = 1,
    timerDraft = nil,

    -- Daily & Heatmap state
    habitFormOpen = false,
    habitFormRev = 1,
    editingHabitId = nil,
    habitFormTitle = "",
    habitFormDays = { 1, 2, 3, 4, 5, 6, 7 },
    habitExpandOverrides = {},
    habitStepFocusId = nil,
    showOffDayHabits = false,
    selectedDay = nil,

    -- Manage state
    manageRev = 1,
    mottoDraft = "",
    newBoardDraft = "",
    newTagName = "",
    newTagColor = "default",
    backupPath = Storage.DEFAULT_BACKUP_PATH,
    backupStatus = nil,
    exportOverwritePath = nil,
    wipeText = "",

    -- Safety & undo toast
    pendingDeleteKey = nil,
    toast = nil, -- { text = string, undoJson = string|nil, expiresAt = number }

    -- Cached settings
    defaultWip = 3,
    autoArchive = "midnight",
    confirmDelete = true,
}

local render -- forward declaration

local function tr(key, fallback)
    local val = noctalia.tr(key)
    if (val == nil or val == "" or val == key) and fallback ~= nil then
        return fallback
    end
    return val
end

local function readSettings()
    local wip = tonumber(noctalia.getConfig("wip_limit"))
    uiState.defaultWip = (wip ~= nil) and math.max(0, math.min(20, math.floor(wip))) or 3

    local arch = noctalia.getConfig("auto_archive_done")
    uiState.autoArchive = (arch == "midnight" or arch == "week" or arch == "manual") and arch or "midnight"

    uiState.confirmDelete = noctalia.getConfig("confirm_delete") ~= false
    closeButton = noctalia.getSetting("shell.show_close_buttons") ~= false
end

local function rolloverOpts()
    return {
        autoArchive = uiState.autoArchive,
    }
end

local function showToast(text, undoJson)
    uiState.toast = {
        text = text,
        undoJson = undoJson,
        expiresAt = Model.nowSec() + 8,
    }
end

local function snapshotJson()
    return data and noctalia.json.encode(data) or nil
end

local function flushSaveNow()
    if not data then
        return
    end
    -- Update lastLoadedRev BEFORE Storage.save so our own rev watcher never triggers a redundant reload.
    lastLoadedRev = (data.rev or 0) + 1
    Storage.save(data)
    lastLoadedRev = data.rev or lastLoadedRev
    notesDirty = false
    stateDirty = false
end

-- Mark state dirty, refresh bar summary immediately, and flush JSON to disk on the next 1s tick
-- (or immediately on panel close/exit) so drag-and-drop & checkbox clicks stay instant on huge boards.
local function persist(immediate)
    if not data then
        return
    end
    if immediate then
        flushSaveNow()
        return
    end
    stateDirty = true
    Storage.publishSummary(data, false)
end

local function flushNotes()
    if notesDirty or stateDirty then
        flushSaveNow()
    end
end

local function ensureDataLoaded(forceReload)
    local liveRev = noctalia.state.get("rev")
    local needsReload = (data == nil) or (forceReload and (type(liveRev) ~= "number" or liveRev ~= lastLoadedRev))
    if needsReload then
        data = Storage.load()
        local rolled = Model.checkMidnightRollover(data, rolloverOpts())
        if rolled then
            flushSaveNow()
        else
            lastLoadedRev = data.rev or 1
            Storage.publishSummary(data)
        end
        if data.completionSound ~= false then
            Storage.preloadDoneSound()
        end
    end
end

local function clearHabitForm()
    uiState.habitFormOpen = false
    uiState.editingHabitId = nil
    uiState.habitFormTitle = ""
    uiState.habitFormDays = { 1, 2, 3, 4, 5, 6, 7 }
    uiState.habitFormRev += 1
end

local actions = {}

-- Navigation & header actions
function actions.selectTab(tabName)
    flushNotes()
    uiState.activeTab = tabName
    uiState.openCardId = nil
    uiState.manageOpen = false
    uiState.editing = nil
    uiState.showAllDone = false
    uiState.pendingDeleteKey = nil
    render()
end

function actions.openManage()
    flushNotes()
    uiState.manageOpen = true
    uiState.openCardId = nil
    uiState.editing = nil
    uiState.pendingDeleteKey = nil
    local curBoard = Model.activeBoard(data)
    uiState.mottoDraft = curBoard and curBoard.name or "FocusBoard"
    uiState.newBoardDraft = ""
    uiState.backupStatus = nil
    uiState.exportOverwritePath = nil
    uiState.wipeText = ""
    uiState.manageRev += 1
    render()
end

function actions.closeManage()
    uiState.manageOpen = false
    uiState.pendingDeleteKey = nil
    render()
end

function actions.closePanel()
    flushNotes()
    panel.close()
end

function actions.dismissToast()
    uiState.toast = nil
    render()
end

function actions.undoToast()
    local toast = uiState.toast
    if not toast or not toast.undoJson then
        return
    end
    local ok, decoded = pcall(noctalia.json.decode, toast.undoJson)
    if ok and type(decoded) == "table" then
        data = Model.ensureSchema(decoded, true)
        uiState.toast = nil
        uiState.openCardId = nil
        uiState.editing = nil
        persist(true)
        render()
    end
end

-- Generic inline edit helpers
function actions.beginEdit(kind, id)
    uiState.editing = { kind = kind, id = id }
    uiState.pendingDeleteKey = nil
    if kind == "newBoard" then
        uiState.newBoardDraft = ""
    end
    uiState.inputRev += 1
    render()
end

function actions.cancelEdit()
    uiState.editing = nil
    uiState.newBoardDraft = ""
    uiState.pendingDeleteKey = nil
    render()
end

-- Board switcher & CRUD actions
function actions.setNewBoardDraft(text)
    uiState.newBoardDraft = text or ""
end

function actions.createBoard(submittedText)
    local name = Model.trim(type(submittedText) == "string" and submittedText or uiState.newBoardDraft)
    if name == "" then
        return
    end
    local board = Model.addBoard(data, name)
    if board then
        uiState.editing = nil
        uiState.newBoardDraft = ""
        uiState.mottoDraft = board.name
        uiState.openCardId = nil
        uiState.showAllDone = false
        uiState.inputRev += 1
        uiState.manageRev += 1
        persist()
    end
    render()
end

function actions.selectBoard(boardId)
    flushNotes()
    if Model.setActiveBoard(data, boardId) then
        local cur = Model.activeBoard(data)
        uiState.mottoDraft = cur and cur.name or "FocusBoard"
        uiState.openCardId = nil
        uiState.editing = nil
        uiState.showAllDone = false
        uiState.pendingDeleteKey = nil
        uiState.manageRev += 1
        persist()
    end
    render()
end

function actions.selectBoardByIndex(pos)
    local idx = (tonumber(pos) or -1) + 1
    local board = data.boards and data.boards[idx]
    if board and board.id ~= data.activeBoardId then
        actions.selectBoard(board.id)
    end
end

function actions.deleteBoard(boardId)
    if #(data.boards or {}) <= 1 then
        return
    end
    local key = "board:" .. boardId
    if uiState.confirmDelete and uiState.pendingDeleteKey ~= key then
        uiState.pendingDeleteKey = key
        render()
        return
    end
    local snap = snapshotJson()
    local ok, removedName = Model.deleteBoard(data, boardId)
    if ok then
        uiState.pendingDeleteKey = nil
        local cur = Model.activeBoard(data)
        uiState.mottoDraft = cur and cur.name or "FocusBoard"
        uiState.openCardId = nil
        uiState.showAllDone = false
        uiState.manageRev += 1
        persist()
        showToast(string.format(tr("toast.deleted_board", "Deleted board \"%s\""), removedName or "Board"), snap)
    end
    render()
end

-- Board actions
function actions.addCard(colId, title)
    local card = Model.addCard(data, colId, title)
    if card then
        uiState.inputRev += 1
        uiState.revealCardId = card.id
        persist()
    end
    render()
end

function actions.toggleShowAllDone()
    uiState.showAllDone = not uiState.showAllDone
    render()
end

function actions.archiveDoneNow()
    local snap = snapshotJson()
    local count = Model.archiveDoneCards(data, 0, data.activeBoardId)
    if count > 0 then
        persist()
        showToast(string.format(tr("toast.archived_done"), count), snap)
    end
    render()
end

-- Card detail actions
function actions.openCard(cardId)
    flushNotes()
    local card = Model.getCard(data, cardId)
    if card then
        if card.subtasksExternal then
            Storage.ensureCardSubtasks(card)
        end
        uiState.openCardId = cardId
        uiState.manageOpen = false
        uiState.editing = nil
        uiState.detailMode = "preview"
        uiState.timerEditorOpen = false
        uiState.timerDraft = nil
        uiState.revealSubtaskId = nil
        -- Jump straight to the page with the first unchecked subtask for long checklists
        local page = 1
        for i, sub in ipairs(card.subtasks or {}) do
            if not sub.done then
                page = math.floor((i - 1) / 50) + 1
                break
            end
        end
        uiState.subtaskPage = page
        render()
    end
end

function actions.setSubtaskPage(page)
    uiState.subtaskPage = math.max(1, tonumber(page) or 1)
    uiState.revealSubtaskId = nil
    render()
end

function actions.closeCard()
    flushNotes()
    uiState.openCardId = nil
    uiState.editing = nil
    uiState.timerEditorOpen = false
    uiState.timerDraft = nil
    render()
end

function actions.renameCard(cardId, title)
    if Model.renameCard(data, cardId, title) then
        persist()
    end
    uiState.editing = nil
    render()
end

function actions.deleteCard(cardId)
    local snap = snapshotJson()
    local removed = Model.deleteCard(data, cardId)
    if removed then
        uiState.openCardId = nil
        uiState.editing = nil
        notesDirty = false
        persist()
        showToast(string.format(tr("toast.deleted_card"), removed.title), snap)
    end
    render()
end

function actions.toggleCardTag(cardId, tagId)
    if Model.toggleCardTag(data, cardId, tagId) then
        persist()
    end
    render()
end

function actions.moveCardToBoardIndex(cardId, pos)
    local idx = (tonumber(pos) or -1) + 1
    local board = data.boards and data.boards[idx]
    if board and Model.moveCardToBoard(data, cardId, board.id) then
        Model.setActiveBoard(data, board.id)
        local cur = Model.activeBoard(data)
        uiState.mottoDraft = cur and cur.name or "FocusBoard"
        persist()
    end
    render()
end

function actions.addSubtask(cardId, title)
    local sub = Model.addSubtask(data, cardId, title)
    if sub then
        local card = Model.getCard(data, cardId)
        local total = card and #(card.subtasks or {}) or 1
        uiState.subtaskPage = math.max(1, math.ceil(total / 50))
        uiState.inputRev += 1
        uiState.revealSubtaskId = sub.id
        persist()
    end
    render()
end

function actions.renameSubtask(cardId, subId, title)
    if Model.renameSubtask(data, cardId, subId, title) then
        persist()
    end
    uiState.editing = nil
    render()
end

function actions.setSubtaskDone(cardId, subId, done)
    if Model.setSubtaskDone(data, cardId, subId, done) then
        persist()
    end
    render()
end

function actions.deleteSubtask(cardId, subId)
    if Model.deleteSubtask(data, cardId, subId) then
        persist()
    end
    render()
end

function actions.toggleDetailMode()
    if uiState.detailMode == "edit" then
        flushNotes()
        uiState.detailMode = "preview"
    else
        uiState.detailMode = "edit"
    end
    render()
end

function actions.editCardNotes(cardId, text)
    if Model.setCardNotes(data, cardId, text) then
        notesDirty = true
        idleTicks = 0
    end
end

function actions.saveCardNotes(cardId, text)
    Model.setCardNotes(data, cardId, text)
    persist()
    uiState.detailMode = "preview"
    render()
end

-- Countdown / target date-time picker actions
local function draftFromTimestamp(ts)
    local t = os.date("*t", ts)
    local h12 = t.hour % 12
    if h12 == 0 then
        h12 = 12
    end
    return {
        year = t.year,
        month = t.month,
        day = t.day,
        hour12 = h12,
        minuteText = string.format("%02d", t.min),
        isPm = t.hour >= 12,
    }
end

function actions.computeTimerDraftTs()
    local d = uiState.timerDraft
    if type(d) ~= "table" then
        return nil
    end
    local year = tonumber(d.year) or tonumber(os.date("%Y")) or 2026
    local month = math.max(1, math.min(12, tonumber(d.month) or 1))
    local maxDay = Model.daysInMonth(year, month)
    local day = math.max(1, math.min(maxDay, tonumber(d.day) or 1))
    local h12 = math.max(1, math.min(12, tonumber(d.hour12) or 12))
    local hour24 = (h12 % 12) + (d.isPm and 12 or 0)
    local minNum = tonumber(d.minuteText) or 0
    minNum = math.max(0, math.min(59, math.floor(minNum)))
    return Model.localTimeToEpoch({
        year = year,
        month = month,
        day = day,
        hour = hour24,
        min = minNum,
        sec = 0,
    })
end

function actions.openTimerEditor(cardId)
    local card = Model.getCard(data, cardId)
    if not card then
        return
    end
    local baseTs = (type(card.dueAt) == "number" and card.dueAt > 0) and card.dueAt or (Model.nowSec() + 3600)
    uiState.timerDraft = draftFromTimestamp(baseTs)
    uiState.timerEditorOpen = true
    uiState.timerRev += 1
    render()
end

function actions.closeTimerEditor()
    uiState.timerEditorOpen = false
    uiState.timerDraft = nil
    render()
end

function actions.setTimerMonth(pos)
    if not uiState.timerDraft then return end
    local m = math.max(1, math.min(12, (tonumber(pos) or 0) + 1))
    uiState.timerDraft.month = m
    local maxDay = Model.daysInMonth(uiState.timerDraft.year, m)
    if uiState.timerDraft.day > maxDay then
        uiState.timerDraft.day = maxDay
    end
    render()
end

function actions.setTimerDay(pos)
    if not uiState.timerDraft then return end
    local maxDay = Model.daysInMonth(uiState.timerDraft.year, uiState.timerDraft.month)
    uiState.timerDraft.day = math.max(1, math.min(maxDay, (tonumber(pos) or 0) + 1))
    render()
end

function actions.setTimerYear(pos)
    if not uiState.timerDraft then return end
    local baseYear = tonumber(os.date("%Y")) or 2026
    local y = baseYear + math.max(0, math.min(3, tonumber(pos) or 0))
    uiState.timerDraft.year = y
    local maxDay = Model.daysInMonth(y, uiState.timerDraft.month)
    if uiState.timerDraft.day > maxDay then
        uiState.timerDraft.day = maxDay
    end
    render()
end

function actions.setTimerHour(pos)
    if not uiState.timerDraft then return end
    uiState.timerDraft.hour12 = math.max(1, math.min(12, (tonumber(pos) or 0) + 1))
    render()
end

function actions.setTimerMinute(text)
    if not uiState.timerDraft then return end
    local digits = string.gsub(tostring(text or ""), "%D", "")
    if #digits > 2 then
        digits = string.sub(digits, 1, 2)
    end
    uiState.timerDraft.minuteText = digits
    render()
end

function actions.toggleTimerAmPm()
    if not uiState.timerDraft then return end
    uiState.timerDraft.isPm = not uiState.timerDraft.isPm
    render()
end

function actions.applyTimerPreset(presetId)
    local now = Model.nowSec()
    local targetTs = now + 3600
    local function endOfDay(offsetDays)
        local t = os.date("*t", Model.noonForTimestamp(now) + (offsetDays * 86400))
        return Model.localTimeToEpoch({
            year = t.year,
            month = t.month,
            day = t.day,
            hour = 23,
            min = 59,
            sec = 0,
        })
    end
    if presetId == "1h" then
        targetTs = now + 3600
    elseif presetId == "3h" then
        targetTs = now + 3 * 3600
    elseif presetId == "tonight" then
        targetTs = endOfDay(0)
    elseif presetId == "tomorrow" then
        targetTs = endOfDay(1)
    elseif presetId == "3d" then
        targetTs = endOfDay(3)
    elseif presetId == "1w" then
        targetTs = endOfDay(7)
    end
    uiState.timerDraft = draftFromTimestamp(targetTs)
    uiState.timerRev += 1
    render()
end

function actions.saveCardTimer(cardId)
    local ts = actions.computeTimerDraftTs()
    if ts and Model.setCardDueAt(data, cardId, ts) then
        persist()
    end
    uiState.timerEditorOpen = false
    uiState.timerDraft = nil
    render()
end

function actions.clearCardTimer(cardId)
    if Model.setCardDueAt(data, cardId, nil) then
        persist()
    end
    uiState.timerEditorOpen = false
    uiState.timerDraft = nil
    render()
end

-- Daily Habits & Heatmap actions
function actions.openNewHabit()
    uiState.habitFormOpen = true
    uiState.editingHabitId = nil
    uiState.habitFormTitle = ""
    uiState.habitFormDays = { 1, 2, 3, 4, 5, 6, 7 }
    uiState.habitFormRev += 1
    uiState.pendingDeleteKey = nil
    render()
end

function actions.openEditHabit(habitId)
    local h = Model.getHabit(data, habitId)
    if not h then
        return
    end
    uiState.habitFormOpen = true
    uiState.editingHabitId = h.id
    uiState.habitFormTitle = h.title
    local copyDays = {}
    for _, d in ipairs(h.days or { 1, 2, 3, 4, 5, 6, 7 }) do
        copyDays[#copyDays + 1] = d
    end
    uiState.habitFormDays = copyDays
    uiState.habitFormRev += 1
    uiState.pendingDeleteKey = nil
    render()
end

function actions.closeHabitForm()
    clearHabitForm()
    render()
end

function actions.setHabitFormTitle(text)
    uiState.habitFormTitle = text or ""
end

function actions.setHabitFormDays(days)
    uiState.habitFormDays = Model.normalizeDays(days)
    render()
end

function actions.toggleHabitFormDay(d)
    local nextDays = {}
    local found = false
    for _, v in ipairs(uiState.habitFormDays or {}) do
        if v == d then
            found = true
        else
            nextDays[#nextDays + 1] = v
        end
    end
    if not found then
        nextDays[#nextDays + 1] = d
    end
    if #nextDays > 0 then
        uiState.habitFormDays = Model.normalizeDays(nextDays)
    end
    render()
end

function actions.submitHabitForm(submittedText)
    local title = Model.trim(type(submittedText) == "string" and submittedText or uiState.habitFormTitle)
    if title == "" then
        return
    end
    if uiState.editingHabitId then
        Model.updateHabit(data, uiState.editingHabitId, title, uiState.habitFormDays)
    else
        Model.addHabit(data, title, uiState.habitFormDays)
    end
    clearHabitForm()
    persist()
    render()
end

function actions.toggleHabit(habitId)
    uiState.pendingDeleteKey = nil
    uiState.habitStepFocusId = nil
    local h = Model.getHabit(data, habitId)
    if h and Model.toggleHabit(data, habitId) then
        if h.completedToday then
            -- Auto-collapse steps cleanly when habit is completed
            uiState.habitExpandOverrides[habitId] = nil
        end
        persist()
        if h.completedToday then
            Storage.playDoneSound(data.completionSound ~= false)
        end
    end
    render()
end

function actions.toggleHabitExpand(habitId)
    local h = Model.getHabit(data, habitId)
    if not h then
        return
    end
    local cur = uiState.habitExpandOverrides[habitId]
    local isCurrentlyExpanded
    if cur ~= nil then
        isCurrentlyExpanded = (cur == true)
    else
        local todayIso = Model.isoWeekday()
        local isOffDay = not Model.isHabitActiveOnDay(h, todayIso)
        isCurrentlyExpanded = (data.showHabitItems ~= false)
            and (not isOffDay)
            and (not h.completedToday)
            and type(h.steps) == "table"
            and #h.steps > 0
    end
    local nextExp = not isCurrentlyExpanded
    uiState.habitExpandOverrides[habitId] = nextExp
    uiState.habitStepFocusId = (nextExp and (#(h.steps or {}) == 0)) and habitId or nil
    render()
end

function actions.addHabitStep(habitId, title)
    local step = Model.addHabitStep(data, habitId, title)
    if step then
        uiState.habitExpandOverrides[habitId] = true
        uiState.habitStepFocusId = habitId
        uiState.inputRev += 1
        persist()
    end
    render()
end

function actions.toggleHabitStep(habitId, stepId)
    uiState.habitStepFocusId = nil
    local ok, completedNow = Model.toggleHabitStep(data, habitId, stepId)
    if ok then
        if completedNow then
            uiState.habitExpandOverrides[habitId] = nil
            Storage.playDoneSound(data.completionSound ~= false)
        end
        persist()
    end
    render()
end

function actions.deleteHabitStep(habitId, stepId)
    uiState.habitStepFocusId = nil
    local ok, completedNow = Model.deleteHabitStep(data, habitId, stepId)
    if ok then
        if completedNow then
            uiState.habitExpandOverrides[habitId] = nil
            Storage.playDoneSound(data.completionSound ~= false)
        end
        persist()
    end
    render()
end

function actions.deleteHabit(habitId)
    local key = "habit:" .. habitId
    if uiState.confirmDelete and uiState.pendingDeleteKey ~= key then
        uiState.pendingDeleteKey = key
        render()
        return
    end
    local snap = snapshotJson()
    local h = Model.getHabit(data, habitId)
    local title = h and h.title or "Habit"
    if Model.deleteHabit(data, habitId) then
        uiState.pendingDeleteKey = nil
        if uiState.editingHabitId == habitId then
            clearHabitForm()
        end
        persist()
        showToast(string.format(tr("toast.deleted_habit"), title), snap)
    end
    render()
end

function actions.toggleShowOffDays()
    uiState.showOffDayHabits = not uiState.showOffDayHabits
    render()
end

function actions.selectHeatmapDay(dateKey)
    uiState.selectedDay = dateKey
    render()
end

function actions.restoreArchivedCard(cardId)
    if Model.restoreCard(data, cardId) then
        persist()
        showToast(tr("toast.restored_card"), nil)
    end
    render()
end

-- Manage view actions
function actions.setMottoDraft(text)
    uiState.mottoDraft = text or ""
end

function actions.saveMotto(submittedText)
    local val = Model.trim(type(submittedText) == "string" and submittedText or uiState.mottoDraft)
    if val == "" then
        return
    end
    local cur = Model.activeBoard(data)
    if cur and Model.renameBoard(data, cur.id, val) then
        uiState.mottoDraft = val
        uiState.manageRev += 1
        persist()
        showToast(tr("toast.board_renamed", "Board title updated"), nil)
    end
    render()
end

function actions.setShowSubtasksOnBoard(enabled)
    data.showSubtasksOnBoard = (enabled == true)
    persist()
    render()
end

function actions.setShowHabitItems(enabled)
    data.showHabitItems = (enabled == true)
    uiState.habitExpandOverrides = {}
    persist()
    render()
end

function actions.setShowBarCount(enabled)
    data.showBarCount = (enabled == true)
    persist()
    render()
end

function actions.setCompletionSound(enabled)
    data.completionSound = (enabled == true)
    if data.completionSound then
        Storage.preloadDoneSound()
    end
    persist()
    render()
end

function actions.setNewTagName(text)
    uiState.newTagName = text or ""
end

function actions.setNewTagColor(colorId)
    uiState.newTagColor = Model.normalizeTagColor(colorId)
    render()
end

function actions.cycleTagColor(tagId)
    if Model.cycleTagColor(data, tagId) then
        persist()
    end
    render()
end

function actions.createTag(submittedText)
    local name = Model.trim(type(submittedText) == "string" and submittedText or uiState.newTagName)
    if name == "" then
        return
    end
    Model.addTag(data, name, uiState.newTagColor)
    uiState.newTagName = ""
    uiState.manageRev += 1
    persist()
    render()
end

function actions.deleteTag(tagId)
    local key = "tag:" .. tagId
    if uiState.confirmDelete and uiState.pendingDeleteKey ~= key then
        uiState.pendingDeleteKey = key
        render()
        return
    end
    uiState.pendingDeleteKey = nil
    if Model.deleteTag(data, tagId) then
        persist()
    end
    render()
end

function actions.setBackupPath(text)
    uiState.backupPath = text or ""
    uiState.exportOverwritePath = nil
end

local function doExportNow()
    local ok, res = Storage.exportBackup(data, uiState.backupPath)
    uiState.exportOverwritePath = nil
    if ok then
        uiState.backupStatus = { text = string.format(tr("manage.export_ok"), res), isErr = false }
    else
        uiState.backupStatus = { text = tostring(res), isErr = true }
    end
    render()
end

function actions.exportBackup()
    local resolved = Storage.resolvePath(uiState.backupPath)
    if noctalia.fileExists(resolved) then
        uiState.exportOverwritePath = resolved
        uiState.backupStatus = nil
        render()
        return
    end
    doExportNow()
end

function actions.confirmExportOverwrite()
    doExportNow()
end

function actions.cancelExportOverwrite()
    uiState.exportOverwritePath = nil
    render()
end

function actions.importBackup()
    uiState.exportOverwritePath = nil
    local ok, res = Storage.importBackup(uiState.backupPath)
    if ok then
        data = res
        lastLoadedRev = data.rev or lastLoadedRev
        stateDirty = false
        notesDirty = false
        local cur = Model.activeBoard(data)
        uiState.mottoDraft = cur and cur.name or "FocusBoard"
        uiState.manageRev += 1
        uiState.backupStatus = { text = tr("manage.import_ok"), isErr = false }
    else
        uiState.backupStatus = { text = tostring(res), isErr = true }
    end
    render()
end

function actions.setWipeText(text)
    uiState.wipeText = text or ""
    render()
end

function actions.resetAllData()
    if uiState.wipeText ~= "Reset All Data" and uiState.wipeText ~= "RESET" then
        return
    end
    local snap = snapshotJson()
    data = Model.newState()
    uiState.wipeText = ""
    uiState.mottoDraft = "FocusBoard"
    uiState.manageRev += 1
    persist(true)
    showToast(tr("toast.data_reset"), snap)
    render()
end

-- Header bar & Toast rendering
local function headerBar()
    local curBoard = Model.activeBoard(data)
    local titleText = (curBoard and curBoard.name ~= "") and curBoard.name or "FocusBoard"
    local boardActive = (uiState.activeTab == "board") and (not uiState.manageOpen)
    local dailyActive = (uiState.activeTab == "daily") and (not uiState.manageOpen)
    local boards = data.boards or {}

    local leftNode
    if uiState.editing ~= nil and uiState.editing.kind == "newBoard" then
        leftNode = ui.row({ key = "hdr-new-board", gap = 6, align = "center", flexGrow = 1 }, {
            ui.input({
                key = "hdr-new-board-in-" .. tostring(uiState.inputRev),
                value = uiState.newBoardDraft,
                placeholder = tr("header.new_board_placeholder", "New board name..."),
                width = 230,
                controlSize = "sm",
                focus = true,
                onChange = actions.setNewBoardDraft,
                onSubmit = actions.createBoard,
            }),
            ui.button({
                text = tr("common.add"),
                variant = "primary",
                controlSize = "sm",
                onClick = function()
                    actions.createBoard()
                end,
            }),
            ui.button({
                glyph = "close",
                variant = "ghost",
                controlSize = "sm",
                tooltip = tr("common.cancel"),
                onClick = actions.cancelEdit,
            }),
        })
    elseif #boards > 1 and not uiState.manageOpen then
        local names = {}
        local selIdx = 0
        for i, b in ipairs(boards) do
            names[i] = b.name
            if b.id == data.activeBoardId then
                selIdx = i - 1
            end
        end
        leftNode = ui.row({ key = "hdr-board-picker", gap = 4, align = "center", flexGrow = 1 }, {
            ui.select({
                key = "hdr-board-sel-" .. tostring(data.activeBoardId) .. "-" .. tostring(#boards) .. "-" .. titleText,
                options = names,
                selectedIndex = selIdx,
                width = 210,
                onChange = actions.selectBoardByIndex,
            }),
            ui.button({
                glyph = "plus",
                variant = "ghost",
                controlSize = "sm",
                opacity = 0.7,
                tooltip = tr("header.new_board", "New board"),
                onClick = function()
                    actions.beginEdit("newBoard", "new")
                end,
            }),
        })
    else
        local leftItems = {
            ui.label({
                text = titleText,
                fontSize = 16,
                fontWeight = "bold",
                color = "on_surface",
                maxWidth = 420,
                maxLines = 1,
            }),
        }
        if not uiState.manageOpen then
            leftItems[#leftItems + 1] = ui.button({
                glyph = "plus",
                variant = "ghost",
                controlSize = "sm",
                opacity = 0.55,
                tooltip = tr("header.new_board", "New board"),
                onClick = function()
                    actions.beginEdit("newBoard", "new")
                end,
            })
        end
        leftNode = ui.row({ key = "hdr-title-row", gap = 4, align = "center", flexGrow = 1 }, leftItems)
    end

    local rightNodes = {
        ui.row({ gap = 4, align = "center", fill = "surface_container/0.45", radius = 8, padding = 3 }, {
            ui.button({
                key = "tab-board" .. (boardActive and "-on" or ""),
                glyph = "layout-kanban",
                text = tr("tabs.board"),
                variant = boardActive and "primary" or "ghost",
                controlSize = "sm",
                onClick = function()
                    actions.selectTab("board")
                end,
            }),
            ui.button({
                key = "tab-daily" .. (dailyActive and "-on" or ""),
                glyph = "calendar-stats",
                text = tr("tabs.daily"),
                variant = dailyActive and "primary" or "ghost",
                controlSize = "sm",
                onClick = function()
                    actions.selectTab("daily")
                end,
            }),
        }),
    }

    rightNodes[#rightNodes + 1] = ui.button({
        key = "hdr-manage" .. (uiState.manageOpen and "-on" or ""),
        glyph = "settings",
        variant = uiState.manageOpen and "primary" or "ghost",
        controlSize = "sm",
        tooltip = tr("manage.title"),
        onClick = function()
            if uiState.manageOpen then
                actions.closeManage()
            else
                actions.openManage()
            end
        end,
    })

    if closeButton then
        rightNodes[#rightNodes + 1] = ui.button({
            glyph = "close",
            variant = "ghost",
            controlSize = "sm",
            tooltip = tr("common.close"),
            onClick = actions.closePanel,
        })
    end

    return ui.row({ key = "panel-header", align = "center", gap = 10 }, {
        leftNode,
        ui.row({ gap = 6, align = "center" }, rightNodes),
    })
end

local function toastBanner()
    local toast = uiState.toast
    if not toast then
        return nil
    end
    if Model.nowSec() > (toast.expiresAt or 0) then
        uiState.toast = nil
        return nil
    end
    local items = {
        ui.label({
            text = toast.text,
            fontSize = 12,
            color = "on_surface",
            flexGrow = 1,
            maxWidth = 760,
            maxLines = 1,
        }),
    }
    if toast.undoJson then
        items[#items + 1] = ui.button({
            glyph = "arrow-back-up",
            text = tr("common.undo"),
            variant = "primary",
            controlSize = "sm",
            onClick = actions.undoToast,
        })
    end
    items[#items + 1] = ui.button({
        glyph = "close",
        variant = "ghost",
        controlSize = "sm",
        onClick = actions.dismissToast,
    })
    return ui.row({
        key = "undo-toast",
        gap = 8,
        align = "center",
        paddingH = 10,
        paddingV = 5,
        radius = 8,
        fill = "primary/0.14",
        border = "primary/0.45",
        borderWidth = 1,
    }, items)
end

render = function()
    ensureDataLoaded(false)

    local body
    if uiState.manageOpen then
        body = ManageView.render(data, uiState, actions)
    elseif uiState.openCardId ~= nil then
        local card = Model.getCard(data, uiState.openCardId)
        if card then
            body = DetailView.render(data, card, uiState, actions)
        else
            uiState.openCardId = nil
            body = BoardView.render(data, uiState, actions)
        end
    elseif uiState.activeTab == "daily" then
        body = DailyView.render(data, uiState, actions)
    else
        body = BoardView.render(data, uiState, actions)
    end

    local rootRows = { headerBar() }
    local toastNode = toastBanner()
    if toastNode then
        rootRows[#rootRows + 1] = toastNode
    end
    rootRows[#rootRows + 1] = body

    panel.render(ui.column({
        key = "focusboard-root",
        flexGrow = 1,
        padding = PANEL_PADDING,
        gap = 10,
    }, rootRows))

    -- One-shot scroll reveal targets clear immediately after render
    uiState.revealCardId = nil
    uiState.revealSubtaskId = nil
end

-- Drag-and-drop callback referenced by views/board.luau
function onCardDropped(cardId, value)
    if type(cardId) ~= "string" or type(value) ~= "string" then
        return
    end
    ensureDataLoaded(false)
    local colId, slotStr = string.match(value, "^(.-):(%d+)$")
    if colId == nil then
        colId = value
    end
    local ok, info = Model.moveCard(data, cardId, colId, slotStr and tonumber(slotStr) or nil)
    if ok then
        persist()
        if info and not info.wasDone and info.isNowDone then
            Storage.playDoneSound(data.completionSound ~= false)
        end
    end
    render()
end

-- Drag-and-drop callback for reordering daily habits in views/daily.luau
function onHabitDropped(habitId, beforeHabitId)
    if type(habitId) ~= "string" or type(beforeHabitId) ~= "string" then
        return
    end
    ensureDataLoaded(false)
    if Model.moveHabitBefore(data, habitId, beforeHabitId) then
        persist()
    end
    render()
end

-- Keep panel synced if background service updates state (e.g. IPC add or midnight rollover)
noctalia.state.watch("rev", function(rev)
    if type(rev) == "number" and rev ~= lastLoadedRev and not notesDirty and not stateDirty then
        ensureDataLoaded(true)
        render()
    end
end)

function onConfigChanged()
    readSettings()
    render()
end

function update()
    if stateDirty then
        flushSaveNow()
        return
    end
    if notesDirty then
        idleTicks += 1
        if idleTicks >= AUTOSAVE_IDLE_TICKS then
            flushSaveNow()
        end
    end
    if uiState.toast and Model.nowSec() > (uiState.toast.expiresAt or 0) then
        uiState.toast = nil
        render()
        return
    end
    -- Refresh relative countdown labels live every minute when any active task has a timer
    local curMin = os.date("%Y%m%d%H%M")
    if curMin ~= lastMinuteTick then
        lastMinuteTick = curMin
        if data and not uiState.manageOpen and not uiState.timerEditorOpen and (uiState.activeTab == "board" or uiState.openCardId ~= nil) then
            for _, c in ipairs(data.cards or {}) do
                if not c.archived and type(c.dueAt) == "number" and c.dueAt > 0 then
                    render()
                    break
                end
            end
        end
    end
end

function onOpen(context)
    readSettings()
    panel.setWantsSecondTicks(true)
    flushNotes()
    ensureDataLoaded(true)

    local tabReq = noctalia.state.get("open_tab")
    if context == "daily" or context == "board" then
        uiState.activeTab = context
    elseif type(tabReq) == "table" and (tabReq.ts or 0) > lastOpenTabTs then
        lastOpenTabTs = tabReq.ts or 0
        if tabReq.tab == "daily" or tabReq.tab == "board" then
            uiState.activeTab = tabReq.tab
        end
    end

    uiState.openCardId = nil
    uiState.manageOpen = false
    uiState.editing = nil
    uiState.showAllDone = false
    uiState.pendingDeleteKey = nil
    uiState.habitExpandOverrides = {}
    uiState.habitStepFocusId = nil
    uiState.selectedDay = Model.todayKey()
    uiState.inputRev += 1
    render()
end

function onClose()
    flushNotes()
end

function onExit()
    flushNotes()
end

readSettings()
ensureDataLoaded(true)
render()
