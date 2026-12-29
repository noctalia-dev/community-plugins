--!nonstrict
-- FocusBoard domain model: schema, Kanban columns/cards/subtasks/tags,
-- Today's Focus pinning, recurring daily habits, streaks, activity log, and midnight rollover.

local Model = {}

Model.SCHEMA_VERSION = 1
Model.CARD_WEIGHT = 2
Model.SUBTASK_WEIGHT = 1
Model.HABIT_WEIGHT = 1

Model.DEFAULT_TAG_STYLE = {
    fill = "primary/0.18",
    border = "primary/0.40",
    text = "primary",
}

-- 100% native Noctalia semantic theme roles (adapts to every dark/light color scheme).
Model.TAG_COLORS = {
    { id = "default",   label = "Primary",   swatch = "primary",            fill = "primary/0.18",    border = "primary/0.40",         text = "primary" },
    { id = "secondary", label = "Secondary", swatch = "secondary",          fill = "secondary/0.18",  border = "secondary/0.40",       text = "secondary" },
    { id = "tertiary",  label = "Tertiary",  swatch = "tertiary",           fill = "tertiary/0.18",   border = "tertiary/0.40",        text = "tertiary" },
    { id = "error",     label = "Alert",     swatch = "error",              fill = "error/0.18",      border = "error/0.40",           text = "error" },
    { id = "neutral",   label = "Muted",     swatch = "on_surface_variant", fill = "on_surface/0.10", border = "outline_variant/0.50", text = "on_surface_variant" },
}

local TAG_COLOR_MAP = {}
for _, entry in ipairs(Model.TAG_COLORS) do
    TAG_COLOR_MAP[entry.id] = entry
end

local LEGACY_HEX_MAP = {
    ["#F38BA8"] = "error",
    ["#57D18C"] = "tertiary",
    ["#F5A97F"] = "tertiary",
    ["#EED49F"] = "tertiary",
    ["#C6A0F6"] = "secondary",
    ["#7DC4E4"] = "secondary",
    ["#939AB7"] = "neutral",
}

function Model.normalizeTagColor(color)
    if type(color) == "string" then
        if TAG_COLOR_MAP[color] then
            return color
        end
        if LEGACY_HEX_MAP[color] then
            return LEGACY_HEX_MAP[color]
        end
    end
    return "default"
end

function Model.tagStyle(tagOrColor)
    local raw = type(tagOrColor) == "table" and tagOrColor.color or tagOrColor
    local c = Model.normalizeTagColor(raw)
    local entry = TAG_COLOR_MAP[c]
    if entry then
        return {
            fill = entry.fill,
            border = entry.border,
            text = entry.text,
        }
    end
    return Model.DEFAULT_TAG_STYLE
end

local idSeq = 0

function Model.newId(prefix)
    idSeq += 1
    local ts = (noctalia and noctalia.nowMs and noctalia.nowMs()) or (os.time() * 1000)
    return string.format("%s_%x_%d", prefix, ts, idSeq)
end

function Model.trim(s)
    if type(s) ~= "string" then
        return ""
    end
    local len = #s
    if len == 0 then
        return ""
    end
    if string.byte(s, 1) > 32 and string.byte(s, len) > 32 then
        return s
    end
    return string.match(s, "^%s*(.-)%s*$") or ""
end

-- Convert a local wall-clock table { year, month, day, hour, min, sec } into Unix epoch seconds.
-- Works identically in Luau (where os.time(tbl) assumes UTC) and standard Lua (local time).
function Model.localTimeToEpoch(tbl)
    local ref = os.time()
    local refLocal = os.date("*t", ref)
    local bias = os.time({
        year = refLocal.year,
        month = refLocal.month,
        day = refLocal.day,
        hour = refLocal.hour,
        min = refLocal.min,
        sec = refLocal.sec,
    }) - ref
    return os.time(tbl) - bias
end

-- Date helpers using local noon anchors to stay immune to DST transitions.
function Model.nowSec()
    return os.time()
end

function Model.noonForTimestamp(ts)
    local t = os.date("*t", ts or os.time())
    return Model.localTimeToEpoch({
        year = t.year,
        month = t.month,
        day = t.day,
        hour = 12,
        min = 0,
        sec = 0,
    })
end

function Model.todayKey(ts)
    return os.date("%Y-%m-%d", Model.noonForTimestamp(ts))
end

function Model.isoWeekday(ts)
    local t = os.date("*t", Model.noonForTimestamp(ts))
    return ((t.wday + 5) % 7) + 1 -- 1=Mon .. 7=Sun
end

function Model.parseDateKey(key)
    if type(key) ~= "string" then
        return nil
    end
    local y, m, d = string.match(key, "^(%d%d%d%d)-(%d%d)-(%d%d)$")
    if not y then
        return nil
    end
    return Model.localTimeToEpoch({
        year = tonumber(y),
        month = tonumber(m),
        day = tonumber(d),
        hour = 12,
        min = 0,
        sec = 0,
    })
end

function Model.daysBetween(fromKey, toKey)
    local a = Model.parseDateKey(fromKey)
    local b = Model.parseDateKey(toKey)
    if not a or not b then
        return 0
    end
    return math.floor((b - a) / 86400 + 0.5)
end

function Model.formatDateTime(ts)
    if type(ts) ~= "number" or ts <= 0 then
        return ""
    end
    local t = os.date("*t", ts)
    local mon = os.date("%b", ts)
    return string.format("%s %d, %d %s", mon, t.day, t.year, Model.formatTime(ts))
end

local MONTH_DAYS = { 31, 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31 }

function Model.daysInMonth(year, month)
    if month == 2 then
        local leap = (year % 4 == 0 and year % 100 ~= 0) or (year % 400 == 0)
        return leap and 29 or 28
    end
    return MONTH_DAYS[month] or 31
end

-- Returns (label, urgency) where urgency progresses: "later" (>=24h) -> "soon" (3h..24h) -> "urgent" (<3h or overdue)
function Model.formatCountdown(dueAt, nowSec)
    if type(dueAt) ~= "number" or dueAt <= 0 then
        return nil, nil
    end
    local diff = dueAt - (nowSec or Model.nowSec())
    if diff <= 0 then
        local over = -diff
        if over < 60 then
            return "Due now", "urgent"
        elseif over < 3600 then
            return string.format("-%dm", math.floor(over / 60)), "urgent"
        elseif over < 86400 then
            return string.format("-%dh", math.floor(over / 3600)), "urgent"
        else
            return string.format("-%dd", math.floor(over / 86400)), "urgent"
        end
    end

    if diff < 60 then
        return "<1m", "urgent"
    elseif diff < 3600 then
        return string.format("%dm", math.ceil(diff / 60)), "urgent"
    elseif diff < 3 * 3600 then
        return string.format("%dh", math.floor(diff / 3600)), "urgent"
    elseif diff < 86400 then
        return string.format("%dh", math.floor(diff / 3600)), "soon"
    else
        return string.format("%dd", math.floor(diff / 86400)), "later"
    end
end

function Model.countdownStyle(urgency)
    if urgency == "urgent" or urgency == "overdue" then
        return {
            fill = "error/0.22",
            border = "error/0.55",
            text = "error",
        }
    elseif urgency == "soon" then
        return {
            fill = "#F6AD552E",
            border = "#F6AD5580",
            text = "#F6AD55",
        }
    end
    return {
        fill = "primary/0.16",
        border = "primary/0.40",
        text = "primary",
    }
end

function Model.formatDayLabel(dateKey)
    local ts = Model.parseDateKey(dateKey)
    if not ts then
        return tostring(dateKey or "")
    end
    return os.date("%a, %b %d, %Y", ts)
end

function Model.formatTime(ts)
    if type(ts) ~= "number" or ts <= 0 then
        return ""
    end
    local t = os.date("*t", ts)
    local h = t.hour % 12
    if h == 0 then
        h = 12
    end
    local suffix = (t.hour >= 12) and "PM" or "AM"
    return string.format("%d:%02d %s", h, t.min, suffix)
end

function Model.normalizeDays(days)
    local seen = {}
    local out = {}
    if type(days) == "table" then
        for _, d in ipairs(days) do
            local n = tonumber(d)
            if n and n >= 1 and n <= 7 then
                n = math.floor(n)
                if not seen[n] then
                    seen[n] = true
                    out[#out + 1] = n
                end
            end
        end
    end
    table.sort(out)
    if #out == 0 then
        return { 1, 2, 3, 4, 5, 6, 7 }
    end
    return out
end

function Model.isHabitActiveOnDay(habit, isoDay)
    local days = habit and habit.days
    if type(days) ~= "table" or #days == 0 then
        return true
    end
    for _, d in ipairs(days) do
        if d == isoDay then
            return true
        end
    end
    return false
end

function Model.isHabitActiveToday(habit, ts)
    return Model.isHabitActiveOnDay(habit, Model.isoWeekday(ts))
end

function Model.daysScheduleLabel(days)
    local norm = Model.normalizeDays(days)
    if #norm == 7 then
        return "Every day"
    end
    if #norm == 5 and norm[1] == 1 and norm[5] == 5 then
        return "Weekdays"
    end
    if #norm == 2 and norm[1] == 6 and norm[2] == 7 then
        return "Weekends"
    end
    local names = { "M", "T", "W", "T", "F", "S", "S" }
    local parts = {}
    for _, d in ipairs(norm) do
        parts[#parts + 1] = names[d] or "?"
    end
    return table.concat(parts, " ")
end

-- Default initial state
function Model.newState()
    local today = Model.todayKey()
    return {
        schemaVersion = Model.SCHEMA_VERSION,
        rev = 1,
        lastDate = today,
        motto = "",
        showSubtasksOnBoard = true,
        showHabitItems = true,
        showBarCount = true,
        completionSound = true,
        boards = {
            { id = "board_default", name = "FocusBoard" },
        },
        activeBoardId = "board_default",
        tags = {
            { id = "tag_work", name = "WORK" },
            { id = "tag_personal", name = "PERSONAL" },
        },
        columns = {
            { id = "col_todo", name = "TODO", role = "normal", wipLimit = 0 },
            { id = "col_doing", name = "DOING", role = "doing", wipLimit = 0 },
            { id = "col_done", name = "DONE", role = "done", wipLimit = 0 },
        },
        cards = {},
        habits = {},
        activity = {},
    }
end

local function normalizeRole(role)
    if role == "doing" or role == "done" then
        return role
    end
    return "normal"
end

local subProgressCache = {}

function Model.ensureSchema(raw, strict)
    subProgressCache = {}
    if type(raw) ~= "table" then
        return Model.newState(), true
    end
    local migrated = false
    local st = raw

    -- Fast path for already-current state loaded from disk (avoids iterating thousands of subtasks on every load/tick)
    if not strict
        and st.schemaVersion == Model.SCHEMA_VERSION
        and type(st.lastDate) == "string"
        and type(st.boards) == "table" and #st.boards > 0
        and type(st.columns) == "table" and #st.columns == 3
        and type(st.columns[1]) == "table" and st.columns[1].id == "col_todo"
        and type(st.columns[2]) == "table" and st.columns[2].id == "col_doing"
        and type(st.columns[3]) == "table" and st.columns[3].id == "col_done"
        and type(st.cards) == "table"
        and type(st.habits) == "table"
        and type(st.activity) == "table"
        and type(st.tags) == "table"
    then
        if type(st.rev) ~= "number" then
            st.rev = 1
            migrated = true
        end
        if type(st.motto) ~= "string" then
            st.motto = ""
            migrated = true
        end
        if type(st.showSubtasksOnBoard) ~= "boolean" then
            st.showSubtasksOnBoard = true
            migrated = true
        end
        if type(st.showHabitItems) ~= "boolean" then
            st.showHabitItems = true
            migrated = true
        end
        if type(st.showBarCount) ~= "boolean" then
            st.showBarCount = true
            migrated = true
        end
        if type(st.completionSound) ~= "boolean" then
            st.completionSound = true
            migrated = true
        end
        local activeOk = false
        for _, b in ipairs(st.boards) do
            if type(b) == "table" and b.id == st.activeBoardId then
                activeOk = true
                break
            end
        end
        if not activeOk then
            st.activeBoardId = st.boards[1].id
            migrated = true
        end
        return st, migrated
    end

    if st.schemaVersion ~= Model.SCHEMA_VERSION then
        st.schemaVersion = Model.SCHEMA_VERSION
        migrated = true
    end
    if type(st.rev) ~= "number" then
        st.rev = 1
        migrated = true
    end
    if type(st.lastDate) ~= "string" or not Model.parseDateKey(st.lastDate) then
        st.lastDate = Model.todayKey()
        migrated = true
    end
    if type(st.motto) ~= "string" then
        st.motto = ""
        migrated = true
    end
    if type(st.showSubtasksOnBoard) ~= "boolean" then
        st.showSubtasksOnBoard = true
        migrated = true
    end
    if type(st.showHabitItems) ~= "boolean" then
        st.showHabitItems = true
        migrated = true
    end
    if type(st.showBarCount) ~= "boolean" then
        st.showBarCount = true
        migrated = true
    end
    if type(st.completionSound) ~= "boolean" then
        st.completionSound = true
        migrated = true
    end

    -- Boards migration: seamlessly upgrade single-board state using existing motto as first board name
    if type(st.boards) ~= "table" or #st.boards == 0 then
        local firstName = Model.trim(st.motto)
        if firstName == "" then
            firstName = "FocusBoard"
        end
        st.boards = {
            { id = "board_default", name = firstName },
        }
        st.activeBoardId = "board_default"
        migrated = true
    else
        local cleanBoards = {}
        local seenBoard = {}
        for _, b in ipairs(st.boards) do
            if type(b) == "table" and type(b.id) == "string" and b.id ~= "" and not seenBoard[b.id] then
                seenBoard[b.id] = true
                local bname = Model.trim(b.name)
                cleanBoards[#cleanBoards + 1] = {
                    id = b.id,
                    name = bname ~= "" and bname or "Board",
                }
            end
        end
        if #cleanBoards == 0 then
            cleanBoards = { { id = "board_default", name = "FocusBoard" } }
            migrated = true
        end
        st.boards = cleanBoards
    end

    local boardById = {}
    for _, b in ipairs(st.boards) do
        boardById[b.id] = b
    end
    if type(st.activeBoardId) ~= "string" or not boardById[st.activeBoardId] then
        st.activeBoardId = st.boards[1].id
        migrated = true
    end
    local defaultBoardId = st.boards[1].id

    if type(st.tags) ~= "table" then
        st.tags = Model.newState().tags
        migrated = true
    else
        local cleanTags = {}
        local seenTag = {}
        for _, tag in ipairs(st.tags) do
            if type(tag) == "table" and type(tag.id) == "string" and tag.id ~= "" and not seenTag[tag.id] then
                seenTag[tag.id] = true
                local name = Model.trim(tag.name)
                if name ~= "" then
                    local normColor = Model.normalizeTagColor(tag.color)
                    cleanTags[#cleanTags + 1] = {
                        id = tag.id,
                        name = name,
                        color = normColor ~= "default" and normColor or nil,
                    }
                end
            end
        end
        st.tags = cleanTags
    end

    local defaultCols = {
        { id = "col_todo", name = "TODO", role = "normal", wipLimit = 0 },
        { id = "col_doing", name = "DOING", role = "doing", wipLimit = 0 },
        { id = "col_done", name = "DONE", role = "done", wipLimit = 0 },
    }
    -- Map any legacy/custom column IDs onto the fixed TODO / DOING / DONE columns
    local roleByOldId = {}
    if type(st.columns) == "table" then
        for _, col in ipairs(st.columns) do
            if type(col) == "table" and type(col.id) == "string" then
                roleByOldId[col.id] = normalizeRole(col.role)
            end
        end
    end
    local needsColReset = (type(st.columns) ~= "table") or (#st.columns ~= 3)
    if not needsColReset then
        for i, dc in ipairs(defaultCols) do
            local cur = st.columns[i]
            if type(cur) ~= "table" or cur.id ~= dc.id or cur.role ~= dc.role then
                needsColReset = true
                break
            end
        end
    end
    if needsColReset then
        st.columns = defaultCols
        migrated = true
    end

    local colById = {}
    for _, col in ipairs(st.columns) do
        colById[col.id] = col
    end
    local function resolveColumnId(oldId)
        if colById[oldId] then
            return oldId
        end
        local oldRole = roleByOldId[oldId]
        if oldRole == "doing" then
            return "col_doing"
        elseif oldRole == "done" then
            return "col_done"
        end
        return "col_todo"
    end

    if type(st.cards) ~= "table" then
        st.cards = {}
        migrated = true
    else
        local cleanCards = {}
        local seenCard = {}
        local now = Model.nowSec()
        for i, card in ipairs(st.cards) do
            if type(card) == "table" and type(card.id) == "string" and card.id ~= "" and not seenCard[card.id] then
                seenCard[card.id] = true
                local colId = resolveColumnId(card.columnId)
                if colId ~= card.columnId then
                    migrated = true
                end
                local boardId = (type(card.boardId) == "string" and boardById[card.boardId]) and card.boardId or defaultBoardId
                if boardId ~= card.boardId then
                    migrated = true
                end
                local subs = {}
                if type(card.subtasks) == "table" then
                    for _, sub in ipairs(card.subtasks) do
                        if type(sub) == "table" and type(sub.id) == "string" and sub.id ~= "" then
                            local subTitle = Model.trim(sub.title)
                            if subTitle ~= "" then
                                subs[#subs + 1] = {
                                    id = sub.id,
                                    title = subTitle,
                                    done = sub.done == true,
                                    doneDay = type(sub.doneDay) == "string" and sub.doneDay or nil,
                                }
                            end
                        end
                    end
                end
                local tagIds = {}
                if type(card.tagIds) == "table" then
                    for _, tid in ipairs(card.tagIds) do
                        if type(tid) == "string" and tid ~= "" then
                            tagIds[#tagIds + 1] = tid
                        end
                    end
                end
                local title = Model.trim(card.title)
                if title == "" then
                    title = "Untitled"
                end
                cleanCards[#cleanCards + 1] = {
                    id = card.id,
                    boardId = boardId,
                    columnId = colId,
                    order = tonumber(card.order) or i,
                    title = title,
                    notes = type(card.notes) == "string" and card.notes or "",
                    tagIds = tagIds,
                    subtasks = subs,
                    subtasksExternal = card.subtasksExternal == true or nil,
                    subDone = tonumber(card.subDone) or nil,
                    subTotal = tonumber(card.subTotal) or nil,
                    createdAt = tonumber(card.createdAt) or now,
                    enteredColumnAt = tonumber(card.enteredColumnAt) or now,
                    dueAt = tonumber(card.dueAt) or nil,
                    dueNotified = card.dueNotified == true,
                    completedAt = tonumber(card.completedAt) or nil,
                    completedDay = type(card.completedDay) == "string" and card.completedDay or nil,
                    archived = card.archived == true,
                }
            end
        end
        st.cards = cleanCards
    end

    if type(st.habits) ~= "table" then
        st.habits = {}
        migrated = true
    else
        local cleanHabits = {}
        local seenHabit = {}
        for i, h in ipairs(st.habits) do
            if type(h) == "table" and type(h.id) == "string" and h.id ~= "" and not seenHabit[h.id] then
                seenHabit[h.id] = true
                local title = Model.trim(h.title)
                if title ~= "" then
                    local cleanSteps = {}
                    if type(h.steps) == "table" then
                        for _, stp in ipairs(h.steps) do
                            if type(stp) == "table" and type(stp.id) == "string" and stp.id ~= "" then
                                local stpTitle = Model.trim(stp.title)
                                if stpTitle ~= "" then
                                    cleanSteps[#cleanSteps + 1] = {
                                        id = stp.id,
                                        title = stpTitle,
                                        done = stp.done == true,
                                    }
                                end
                            end
                        end
                    end
                    cleanHabits[#cleanHabits + 1] = {
                        id = h.id,
                        title = title,
                        order = tonumber(h.order) or i,
                        days = Model.normalizeDays(h.days),
                        steps = cleanSteps,
                        completedToday = h.completedToday == true,
                        streak = math.max(0, math.floor(tonumber(h.streak) or 0)),
                        bestStreak = math.max(0, math.floor(tonumber(h.bestStreak) or 0)),
                        lastCompletedDay = type(h.lastCompletedDay) == "string" and h.lastCompletedDay or nil,
                    }
                end
            end
        end
        table.sort(cleanHabits, function(a, b)
            return (a.order or 0) < (b.order or 0)
        end)
        for i, h in ipairs(cleanHabits) do
            h.order = i
        end
        st.habits = cleanHabits
    end

    if type(st.activity) ~= "table" then
        st.activity = {}
        migrated = true
    else
        local cleanAct = {}
        for dayKey, bucket in pairs(st.activity) do
            if type(dayKey) == "string" and Model.parseDateKey(dayKey) and type(bucket) == "table" and type(bucket.entries) == "table" then
                local entries = {}
                for _, e in ipairs(bucket.entries) do
                    if type(e) == "table" and type(e.key) == "string" and e.key ~= "" then
                        entries[#entries + 1] = {
                            key = e.key,
                            kind = (e.kind == "card" or e.kind == "subtask" or e.kind == "habit") and e.kind or "card",
                            title = type(e.title) == "string" and e.title or "",
                            weight = tonumber(e.weight) or 1,
                            at = tonumber(e.at) or 0,
                            cardId = type(e.cardId) == "string" and e.cardId or nil,
                            boardId = type(e.boardId) == "string" and e.boardId or nil,
                            habitId = type(e.habitId) == "string" and e.habitId or nil,
                        }
                    end
                end
                if #entries > 0 then
                    cleanAct[dayKey] = { entries = entries }
                end
            end
        end
        st.activity = cleanAct
    end

    return st, migrated
end

-- Activity log helpers (exact sourceKey upsert & rollback so heatmap stays honest)
function Model.recordActivity(state, dayKey, entry)
    if not dayKey or not entry or not entry.key then
        return
    end
    state.activity = state.activity or {}
    local bucket = state.activity[dayKey]
    if not bucket then
        bucket = { entries = {} }
        state.activity[dayKey] = bucket
    end
    for i, existing in ipairs(bucket.entries) do
        if existing.key == entry.key then
            bucket.entries[i] = entry
            return
        end
    end
    bucket.entries[#bucket.entries + 1] = entry
end

function Model.removeActivity(state, dayKey, sourceKey)
    if not state.activity or not sourceKey then
        return
    end
    if dayKey then
        local bucket = state.activity[dayKey]
        if not bucket or type(bucket.entries) ~= "table" then
            return
        end
        for i = #bucket.entries, 1, -1 do
            if bucket.entries[i].key == sourceKey then
                table.remove(bucket.entries, i)
            end
        end
        if #bucket.entries == 0 then
            state.activity[dayKey] = nil
        end
        return
    end
    for dk, bucket in pairs(state.activity) do
        if type(bucket.entries) == "table" then
            for i = #bucket.entries, 1, -1 do
                if bucket.entries[i].key == sourceKey then
                    table.remove(bucket.entries, i)
                end
            end
            if #bucket.entries == 0 then
                state.activity[dk] = nil
            end
        end
    end
end

-- Board operations
function Model.getBoard(state, boardId)
    for i, b in ipairs(state.boards or {}) do
        if b.id == boardId then
            return b, i
        end
    end
    return nil, nil
end

function Model.activeBoard(state)
    local b = Model.getBoard(state, state.activeBoardId)
    if b then
        return b
    end
    return state.boards and state.boards[1] or nil
end

function Model.setActiveBoard(state, boardId)
    local b = Model.getBoard(state, boardId)
    if not b then
        return false
    end
    state.activeBoardId = b.id
    return true
end

function Model.addBoard(state, name)
    local clean = Model.trim(name)
    if clean == "" then
        return nil
    end
    local board = {
        id = Model.newId("board"),
        name = clean,
    }
    state.boards = state.boards or {}
    state.boards[#state.boards + 1] = board
    state.activeBoardId = board.id
    return board
end

function Model.renameBoard(state, boardId, name)
    local b = Model.getBoard(state, boardId)
    local clean = Model.trim(name)
    if not b or clean == "" then
        return false
    end
    b.name = clean
    if b.id == state.activeBoardId then
        state.motto = clean
    end
    return true
end

function Model.deleteBoard(state, boardId)
    if type(state.boards) ~= "table" or #state.boards <= 1 then
        return false, "last_board"
    end
    local b, idx = Model.getBoard(state, boardId)
    if not b then
        return false, "not_found"
    end
    -- Remove active (non-archived) cards on this board; keep archived cards & activity log history intact
    for i = #state.cards, 1, -1 do
        local c = state.cards[i]
        if c.boardId == boardId and not c.archived then
            table.remove(state.cards, i)
        end
    end
    table.remove(state.boards, idx)
    if state.activeBoardId == boardId then
        local nextIdx = math.min(idx, #state.boards)
        state.activeBoardId = state.boards[nextIdx].id
    end
    -- Detach any remaining archived cards from deleted board safely
    local fallbackId = state.boards[1].id
    for _, c in ipairs(state.cards) do
        if c.boardId == boardId then
            c.boardId = fallbackId
        end
    end
    return true, b.name
end

-- Lookup helpers
function Model.getColumn(state, columnId)
    for i, col in ipairs(state.columns) do
        if col.id == columnId then
            return col, i
        end
    end
    return nil, nil
end

function Model.findColumnByRole(state, role)
    for _, col in ipairs(state.columns) do
        if col.role == role then
            return col
        end
    end
    return nil
end

function Model.findColumnByName(state, name)
    local needle = string.lower(Model.trim(name))
    if needle == "" then
        return nil
    end
    for _, col in ipairs(state.columns) do
        if string.lower(col.name) == needle or col.role == needle then
            return col
        end
    end
    return nil
end

function Model.countColumnsWithRole(state, role)
    local n = 0
    for _, col in ipairs(state.columns) do
        if col.role == role then
            n += 1
        end
    end
    return n
end

function Model.getCard(state, cardId)
    for i, card in ipairs(state.cards) do
        if card.id == cardId then
            return card, i
        end
    end
    return nil, nil
end

function Model.getTag(state, tagId)
    for i, tag in ipairs(state.tags) do
        if tag.id == tagId then
            return tag, i
        end
    end
    return nil, nil
end

function Model.findTagByName(state, name)
    local needle = string.lower(Model.trim(name))
    if needle == "" then
        return nil
    end
    for _, tag in ipairs(state.tags) do
        if string.lower(tag.name) == needle then
            return tag
        end
    end
    return nil
end

function Model.getHabit(state, habitId)
    for i, h in ipairs(state.habits) do
        if h.id == habitId then
            return h, i
        end
    end
    return nil, nil
end

function Model.cardsInColumn(state, columnId, boardId)
    local targetBoard = boardId or state.activeBoardId
    local list = {}
    for _, card in ipairs(state.cards) do
        if not card.archived and card.columnId == columnId and card.boardId == targetBoard then
            list[#list + 1] = card
        end
    end
    table.sort(list, function(a, b)
        if (a.order or 0) ~= (b.order or 0) then
            return (a.order or 0) < (b.order or 0)
        end
        return (a.createdAt or 0) < (b.createdAt or 0)
    end)
    return list
end

local function renumberColumn(state, columnId, boardId)
    local list = Model.cardsInColumn(state, columnId, boardId)
    for i, card in ipairs(list) do
        card.order = i
    end
end

function Model.subtaskProgress(card)
    if type(card) ~= "table" then
        return 0, 0
    end
    local subs = card.subtasks
    if type(subs) == "table" and (#subs > 0 or not card.subtasksExternal) then
        local total = #subs
        if total == 0 then
            return 0, 0
        end
        local cached = subProgressCache[subs]
        if cached ~= nil then
            return cached, total
        end
        local done = 0
        for i = 1, total do
            if subs[i].done then
                done += 1
            end
        end
        subProgressCache[subs] = done
        return done, total
    end
    if card.subtasksExternal then
        return tonumber(card.subDone) or 0, tonumber(card.subTotal) or 0
    end
    return 0, 0
end

function Model.isCardDone(state, card)
    local col = Model.getColumn(state, card.columnId)
    return col ~= nil and col.role == "done"
end

function Model.isCardDoing(state, card)
    local col = Model.getColumn(state, card.columnId)
    return col ~= nil and col.role == "doing"
end

-- Card operations
function Model.addCard(state, columnId, title, tagIds, boardId)
    local clean = Model.trim(title)
    if clean == "" then
        return nil
    end
    local col = Model.getColumn(state, columnId) or state.columns[1]
    if not col then
        return nil
    end
    local targetBoard = boardId or state.activeBoardId or (state.boards and state.boards[1] and state.boards[1].id)
    local existing = Model.cardsInColumn(state, col.id, targetBoard)
    local now = Model.nowSec()
    local today = Model.todayKey(now)
    local card = {
        id = Model.newId("card"),
        boardId = targetBoard,
        columnId = col.id,
        order = #existing + 1,
        title = clean,
        notes = "",
        tagIds = {},
        subtasks = {},
        createdAt = now,
        enteredColumnAt = now,
        dueAt = nil,
        dueNotified = false,
        completedAt = (col.role == "done") and now or nil,
        completedDay = (col.role == "done") and today or nil,
        archived = false,
    }
    if type(tagIds) == "table" then
        for _, tid in ipairs(tagIds) do
            if Model.getTag(state, tid) then
                card.tagIds[#card.tagIds + 1] = tid
            end
        end
    end
    state.cards[#state.cards + 1] = card
    if col.role == "done" then
        Model.recordActivity(state, today, {
            key = "card:" .. card.id,
            kind = "card",
            title = card.title,
            weight = Model.CARD_WEIGHT,
            at = now,
            cardId = card.id,
            boardId = card.boardId,
        })
    end
    return card
end

function Model.renameCard(state, cardId, title)
    local card = Model.getCard(state, cardId)
    local clean = Model.trim(title)
    if not card or clean == "" then
        return false
    end
    card.title = clean
    if card.completedDay then
        local bucket = state.activity[card.completedDay]
        if bucket and bucket.entries then
            local key = "card:" .. card.id
            for _, e in ipairs(bucket.entries) do
                if e.key == key then
                    e.title = clean
                end
            end
        end
    end
    return true
end

function Model.setCardNotes(state, cardId, notes)
    local card = Model.getCard(state, cardId)
    if not card then
        return false
    end
    card.notes = type(notes) == "string" and notes or ""
    return true
end

function Model.setCardDueAt(state, cardId, dueAt)
    local card = Model.getCard(state, cardId)
    if not card then
        return false
    end
    if dueAt == nil or Model.isCardDone(state, card) then
        card.dueAt = nil
        card.dueNotified = false
    else
        local ts = tonumber(dueAt)
        card.dueAt = (ts and ts > 0) and math.floor(ts) or nil
        card.dueNotified = false
    end
    return true
end

function Model.nextDueCard(state)
    local best = nil
    for _, card in ipairs(state.cards) do
        if not card.archived and not Model.isCardDone(state, card) and type(card.dueAt) == "number" and card.dueAt > 0 then
            if best == nil or card.dueAt < best.dueAt then
                best = card
            end
        end
    end
    return best
end

-- Marks any newly-expired active task countdowns as notified once and returns them.
function Model.checkDueNotifications(state, nowSec)
    local now = nowSec or Model.nowSec()
    local fired = {}
    for _, card in ipairs(state.cards) do
        if not card.archived and not Model.isCardDone(state, card)
            and type(card.dueAt) == "number" and card.dueAt > 0
            and not card.dueNotified
            and card.dueAt <= now
        then
            card.dueNotified = true
            fired[#fired + 1] = card
        end
    end
    return fired
end

function Model.toggleCardTag(state, cardId, tagId)
    local card = Model.getCard(state, cardId)
    if not card or not Model.getTag(state, tagId) then
        return false
    end
    card.tagIds = card.tagIds or {}
    for i, tid in ipairs(card.tagIds) do
        if tid == tagId then
            table.remove(card.tagIds, i)
            return true
        end
    end
    card.tagIds[#card.tagIds + 1] = tagId
    return true
end

function Model.moveCardToBoard(state, cardId, targetBoardId)
    local card = Model.getCard(state, cardId)
    local board = Model.getBoard(state, targetBoardId)
    if not card or not board or card.boardId == board.id then
        return false
    end
    local prevBoardId = card.boardId
    local colId = card.columnId
    local targetSiblings = Model.cardsInColumn(state, colId, board.id)
    card.boardId = board.id
    card.order = #targetSiblings + 1
    renumberColumn(state, colId, prevBoardId)
    return true
end

function Model.moveCard(state, cardId, targetColId, slotIndex)
    local card = Model.getCard(state, cardId)
    local targetCol = Model.getColumn(state, targetColId)
    if not card or not targetCol then
        return false
    end
    local prevColId = card.columnId
    local prevCol = Model.getColumn(state, prevColId)
    local wasDone = prevCol ~= nil and prevCol.role == "done"
    local isNowDone = targetCol.role == "done"
    local now = Model.nowSec()
    local today = Model.todayKey(now)

    -- Compute ordered sibling list in target column on the card's board (excluding moving card)
    local cardBoard = card.boardId or state.activeBoardId
    local siblings = {}
    for _, c in ipairs(Model.cardsInColumn(state, targetColId, cardBoard)) do
        if c.id ~= card.id then
            siblings[#siblings + 1] = c
        end
    end

    -- Newly completed tasks default to the top of DONE so the latest wins stay visible.
    local insertPos = (targetCol.role == "done" and not wasDone) and 1 or (#siblings + 1)
    if type(slotIndex) == "number" then
        -- slotIndex is 1-based pre-removal position in the visual list
        local rawList = Model.cardsInColumn(state, targetColId, cardBoard)
        local origPos = nil
        for i, c in ipairs(rawList) do
            if c.id == card.id then
                origPos = i
                break
            end
        end
        local adjusted = slotIndex
        if origPos and prevColId == targetColId and slotIndex > origPos then
            adjusted = slotIndex - 1
        end
        insertPos = math.max(1, math.min(#siblings + 1, adjusted))
    end

    card.columnId = targetColId
    card.archived = false
    table.insert(siblings, insertPos, card)
    for i, c in ipairs(siblings) do
        c.order = i
    end

    if prevColId ~= targetColId then
        renumberColumn(state, prevColId, cardBoard)
        card.enteredColumnAt = now
    end

    -- Honest activity log tracking & clear countdown timer when task moves to DONE
    if not wasDone and isNowDone then
        card.dueAt = nil
        card.dueNotified = false
        card.completedAt = now
        card.completedDay = today
        Model.recordActivity(state, today, {
            key = "card:" .. card.id,
            kind = "card",
            title = card.title,
            weight = Model.CARD_WEIGHT,
            at = now,
            cardId = card.id,
            boardId = card.boardId,
        })
    elseif wasDone and not isNowDone then
        if card.completedDay then
            Model.removeActivity(state, card.completedDay, "card:" .. card.id)
        else
            Model.removeActivity(state, nil, "card:" .. card.id)
        end
        card.completedAt = nil
        card.completedDay = nil
    end

    return true, { prevColId = prevColId, wasDone = wasDone, isNowDone = isNowDone }
end

function Model.shiftCard(state, cardId, delta)
    local card = Model.getCard(state, cardId)
    if not card or card.archived then
        return false
    end
    local list = Model.cardsInColumn(state, card.columnId)
    local idx = nil
    for i, c in ipairs(list) do
        if c.id == cardId then
            idx = i
            break
        end
    end
    if not idx then
        return false
    end
    local target = idx + delta
    if target < 1 or target > #list then
        return false
    end
    list[idx], list[target] = list[target], list[idx]
    for i, c in ipairs(list) do
        c.order = i
    end
    return true
end

function Model.deleteCard(state, cardId)
    local card, idx = Model.getCard(state, cardId)
    if not card then
        return nil
    end
    local colId = card.columnId
    -- Keep past completed history intact if already archived; remove if active and deleted today
    if not card.archived and card.completedDay == Model.todayKey() then
        Model.removeActivity(state, card.completedDay, "card:" .. card.id)
    end
    table.remove(state.cards, idx)
    renumberColumn(state, colId, card.boardId)
    return card
end

-- Subtask operations
function Model.addSubtask(state, cardId, title)
    local card = Model.getCard(state, cardId)
    local clean = Model.trim(title)
    if not card or clean == "" then
        return nil
    end
    card.subtasks = card.subtasks or {}
    local sub = {
        id = Model.newId("sub"),
        title = clean,
        done = false,
        doneDay = nil,
    }
    card.subtasks[#card.subtasks + 1] = sub
    subProgressCache[card.subtasks] = nil
    card._subtasksDirty = true
    local d, t = Model.subtaskProgress(card)
    card.subDone = d
    card.subTotal = t
    return sub
end

function Model.renameSubtask(state, cardId, subtaskId, title)
    local card = Model.getCard(state, cardId)
    local clean = Model.trim(title)
    if not card or clean == "" then
        return false
    end
    for _, sub in ipairs(card.subtasks or {}) do
        if sub.id == subtaskId then
            sub.title = clean
            card._subtasksDirty = true
            if sub.done and sub.doneDay then
                local bucket = state.activity[sub.doneDay]
                local key = "sub:" .. card.id .. ":" .. sub.id
                if bucket and bucket.entries then
                    for _, e in ipairs(bucket.entries) do
                        if e.key == key then
                            e.title = card.title .. " — " .. clean
                        end
                    end
                end
            end
            return true
        end
    end
    return false
end

function Model.setSubtaskDone(state, cardId, subtaskId, done)
    local card = Model.getCard(state, cardId)
    if not card then
        return false
    end
    local now = Model.nowSec()
    local today = Model.todayKey(now)
    for _, sub in ipairs(card.subtasks or {}) do
        if sub.id == subtaskId then
            local nextDone = (done == true)
            if sub.done == nextDone then
                return false
            end
            local sourceKey = "sub:" .. card.id .. ":" .. sub.id
            sub.done = nextDone
            subProgressCache[card.subtasks] = nil
            card._subtasksDirty = true
            local d, t = Model.subtaskProgress(card)
            card.subDone = d
            card.subTotal = t
            if nextDone then
                sub.doneDay = today
                Model.recordActivity(state, today, {
                    key = sourceKey,
                    kind = "subtask",
                    title = card.title .. " — " .. sub.title,
                    weight = Model.SUBTASK_WEIGHT,
                    at = now,
                    cardId = card.id,
                })
            else
                Model.removeActivity(state, sub.doneDay, sourceKey)
                sub.doneDay = nil
            end
            return true
        end
    end
    return false
end

function Model.deleteSubtask(state, cardId, subtaskId)
    local card = Model.getCard(state, cardId)
    if not card then
        return false
    end
    for i, sub in ipairs(card.subtasks or {}) do
        if sub.id == subtaskId then
            if sub.done and sub.doneDay == Model.todayKey() then
                Model.removeActivity(state, sub.doneDay, "sub:" .. card.id .. ":" .. sub.id)
            end
            table.remove(card.subtasks, i)
            subProgressCache[card.subtasks] = nil
            card._subtasksDirty = true
            local d, t = Model.subtaskProgress(card)
            card.subDone = d
            card.subTotal = t
            return true
        end
    end
    return false
end

-- Archive & Restore DONE cards (pass boardId to scope to one board, or nil for all boards)
function Model.archiveDoneCards(state, maxAgeDays, boardId)
    local today = Model.todayKey()
    local archivedCount = 0
    for _, card in ipairs(state.cards) do
        if not card.archived and Model.isCardDone(state, card) and (boardId == nil or card.boardId == boardId) then
            local shouldArchive = false
            if maxAgeDays == nil or maxAgeDays <= 0 then
                shouldArchive = true
            else
                local doneDay = card.completedDay or today
                if Model.daysBetween(doneDay, today) >= maxAgeDays then
                    shouldArchive = true
                end
            end
            if shouldArchive then
                card.archived = true
                archivedCount += 1
            end
        end
    end
    return archivedCount
end

function Model.restoreCard(state, cardId)
    local card = Model.getCard(state, cardId)
    if not card then
        return false
    end
    local todoCol = Model.findColumnByRole(state, "normal") or state.columns[1]
    if not todoCol then
        return false
    end
    if not Model.getBoard(state, card.boardId) then
        card.boardId = state.activeBoardId or (state.boards and state.boards[1] and state.boards[1].id)
    end
    card.archived = false
    return Model.moveCard(state, card.id, todoCol.id, nil)
end

-- Tag operations
function Model.addTag(state, name, color)
    local clean = Model.trim(name)
    if clean == "" then
        return nil
    end
    local existing = Model.findTagByName(state, clean)
    if existing then
        return existing
    end
    local normColor = Model.normalizeTagColor(color)
    local tag = {
        id = Model.newId("tag"),
        name = clean,
        color = normColor ~= "default" and normColor or nil,
    }
    state.tags[#state.tags + 1] = tag
    return tag
end

function Model.cycleTagColor(state, tagId)
    local tag = Model.getTag(state, tagId)
    if not tag then
        return false
    end
    local cur = Model.normalizeTagColor(tag.color)
    for i, entry in ipairs(Model.TAG_COLORS) do
        if entry.id == cur then
            local nextEntry = Model.TAG_COLORS[(i % #Model.TAG_COLORS) + 1]
            tag.color = nextEntry.id ~= "default" and nextEntry.id or nil
            return true
        end
    end
    tag.color = nil
    return true
end

function Model.deleteTag(state, tagId)
    local _, idx = Model.getTag(state, tagId)
    if not idx then
        return false
    end
    table.remove(state.tags, idx)
    for _, card in ipairs(state.cards) do
        for i = #(card.tagIds or {}), 1, -1 do
            if card.tagIds[i] == tagId then
                table.remove(card.tagIds, i)
            end
        end
    end
    return true
end

-- Daily Habits
function Model.addHabit(state, title, days)
    local clean = Model.trim(title)
    if clean == "" then
        return nil
    end
    local h = {
        id = Model.newId("hab"),
        title = clean,
        order = #state.habits + 1,
        days = Model.normalizeDays(days),
        steps = {},
        completedToday = false,
        streak = 0,
        bestStreak = 0,
        lastCompletedDay = nil,
    }
    state.habits[#state.habits + 1] = h
    return h
end

function Model.updateHabit(state, habitId, title, days)
    local h = Model.getHabit(state, habitId)
    local clean = Model.trim(title)
    if not h or clean == "" then
        return false
    end
    h.title = clean
    if type(days) == "table" then
        h.days = Model.normalizeDays(days)
    end
    return true
end

function Model.moveHabitBefore(state, habitId, beforeHabitId)
    local habit, fromIdx = Model.getHabit(state, habitId)
    if not habit or habitId == beforeHabitId then
        return false
    end
    table.remove(state.habits, fromIdx)
    if beforeHabitId == "__end__" or beforeHabitId == nil then
        state.habits[#state.habits + 1] = habit
    else
        local inserted = false
        for i, h in ipairs(state.habits) do
            if h.id == beforeHabitId then
                table.insert(state.habits, i, habit)
                inserted = true
                break
            end
        end
        if not inserted then
            state.habits[#state.habits + 1] = habit
        end
    end
    for i, h in ipairs(state.habits) do
        h.order = i
    end
    return true
end

function Model.shiftHabit(state, habitId, delta)
    local _, idx = Model.getHabit(state, habitId)
    if not idx then
        return false
    end
    local target = idx + delta
    if target < 1 or target > #state.habits then
        return false
    end
    state.habits[idx], state.habits[target] = state.habits[target], state.habits[idx]
    for i, h in ipairs(state.habits) do
        h.order = i
    end
    return true
end

function Model.deleteHabit(state, habitId)
    local h, idx = Model.getHabit(state, habitId)
    if not h then
        return false
    end
    local today = Model.todayKey()
    if h.completedToday then
        Model.removeActivity(state, today, "habit:" .. h.id)
    end
    if type(h.steps) == "table" then
        for _, stp in ipairs(h.steps) do
            if stp.done then
                Model.removeActivity(state, today, "hstep:" .. h.id .. ":" .. stp.id)
            end
        end
    end
    table.remove(state.habits, idx)
    for i, item in ipairs(state.habits) do
        item.order = i
    end
    return true
end

-- Recompute habit streak cleanly from the activity log up to today (skipping scheduled off-days).
function Model.recomputeHabitStreak(state, habit)
    local todayNoon = Model.noonForTimestamp()
    local sourceKey = "habit:" .. habit.id
    local stepPrefix = "hstep:" .. habit.id .. ":"
    local requiredSteps = (type(habit.steps) == "table" and #habit.steps > 0) and #habit.steps or 0
    local function doneOn(dayKey)
        local bucket = state.activity and state.activity[dayKey]
        if not bucket or type(bucket.entries) ~= "table" then
            return false
        end
        local stepHits = 0
        for _, e in ipairs(bucket.entries) do
            if e.key == sourceKey then
                return true
            end
            if requiredSteps > 0 and type(e.key) == "string" and string.sub(e.key, 1, #stepPrefix) == stepPrefix then
                stepHits += 1
            end
        end
        return requiredSteps > 0 and stepHits >= requiredSteps
    end

    local streak = 0
    local todayKey = os.date("%Y-%m-%d", todayNoon)
    local todayDone = doneOn(todayKey)
    if todayDone then
        streak = 1
    end

    -- Walk backward day by day up to 365 days; off-days do not break streak.
    for offset = 1, 365 do
        local ts = todayNoon - (offset * 86400)
        local dk = os.date("%Y-%m-%d", ts)
        local iso = Model.isoWeekday(ts)
        if doneOn(dk) then
            streak += 1
        elseif Model.isHabitActiveOnDay(habit, iso) then
            break
        end
    end

    habit.streak = streak
    if streak > (habit.bestStreak or 0) then
        habit.bestStreak = streak
    end
    return streak
end

function Model.habitStepProgress(habit)
    local steps = habit and habit.steps
    if type(steps) ~= "table" or #steps == 0 then
        return 0, 0
    end
    local done = 0
    for i = 1, #steps do
        if steps[i].done then
            done += 1
        end
    end
    return done, #steps
end

local function setHabitCompletionOnly(state, h, nextVal)
    if h.completedToday == nextVal then
        return false
    end
    local now = Model.nowSec()
    local today = Model.todayKey(now)
    local sourceKey = "habit:" .. h.id
    h.completedToday = nextVal
    if nextVal then
        h.lastCompletedDay = today
        Model.recordActivity(state, today, {
            key = sourceKey,
            kind = "habit",
            title = h.title,
            weight = Model.HABIT_WEIGHT,
            at = now,
            habitId = h.id,
        })
    else
        Model.removeActivity(state, today, sourceKey)
    end
    Model.recomputeHabitStreak(state, h)
    return true
end

local function syncStepActivity(state, h, stp, now, today)
    local key = "hstep:" .. h.id .. ":" .. stp.id
    if stp.done then
        Model.recordActivity(state, today, {
            key = key,
            kind = "habit",
            title = h.title .. " — " .. stp.title,
            weight = Model.HABIT_WEIGHT,
            at = now,
            habitId = h.id,
        })
    else
        Model.removeActivity(state, today, key)
    end
end

function Model.toggleHabit(state, habitId, forceVal)
    local h = Model.getHabit(state, habitId)
    if not h then
        return false
    end
    local nextVal = (forceVal ~= nil) and (forceVal == true) or (not h.completedToday)
    local hasSteps = type(h.steps) == "table" and #h.steps > 0
    if not hasSteps then
        return setHabitCompletionOnly(state, h, nextVal)
    end

    local now = Model.nowSec()
    local today = Model.todayKey(now)
    Model.removeActivity(state, today, "habit:" .. h.id)
    local changed = (h.completedToday ~= nextVal)
    h.completedToday = nextVal
    if nextVal then
        h.lastCompletedDay = today
    end
    for _, stp in ipairs(h.steps) do
        if stp.done ~= nextVal then
            stp.done = nextVal
            changed = true
        end
        syncStepActivity(state, h, stp, now, today)
    end
    Model.recomputeHabitStreak(state, h)
    return changed
end

function Model.addHabitStep(state, habitId, title)
    local h = Model.getHabit(state, habitId)
    local clean = Model.trim(title)
    if not h or clean == "" then
        return nil
    end
    h.steps = h.steps or {}
    local wasSimple = #h.steps == 0
    local step = {
        id = Model.newId("hstep"),
        title = clean,
        done = false,
    }
    h.steps[#h.steps + 1] = step
    if wasSimple and h.completedToday then
        Model.removeActivity(state, Model.todayKey(), "habit:" .. h.id)
    end
    if h.completedToday then
        h.completedToday = false
        Model.recomputeHabitStreak(state, h)
    end
    return step
end

function Model.toggleHabitStep(state, habitId, stepId)
    local h = Model.getHabit(state, habitId)
    if not h or type(h.steps) ~= "table" then
        return false, false
    end
    local found = nil
    for _, stp in ipairs(h.steps) do
        if stp.id == stepId then
            found = stp
            break
        end
    end
    if not found then
        return false, false
    end
    local now = Model.nowSec()
    local today = Model.todayKey(now)
    found.done = not found.done
    Model.removeActivity(state, today, "habit:" .. h.id)
    syncStepActivity(state, h, found, now, today)

    local doneCount, totalCount = Model.habitStepProgress(h)
    local allDone = totalCount > 0 and doneCount == totalCount
    local wasDone = h.completedToday == true
    h.completedToday = allDone
    if allDone then
        h.lastCompletedDay = today
    end
    Model.recomputeHabitStreak(state, h)
    return true, (not wasDone and allDone)
end

function Model.deleteHabitStep(state, habitId, stepId)
    local h = Model.getHabit(state, habitId)
    if not h or type(h.steps) ~= "table" then
        return false, false
    end
    local today = Model.todayKey()
    for i, stp in ipairs(h.steps) do
        if stp.id == stepId then
            if stp.done then
                Model.removeActivity(state, today, "hstep:" .. h.id .. ":" .. stp.id)
            end
            table.remove(h.steps, i)
            local doneCount, totalCount = Model.habitStepProgress(h)
            local completedNow = false
            if totalCount > 0 then
                local allDone = doneCount == totalCount
                if allDone and not h.completedToday then
                    h.completedToday = true
                    h.lastCompletedDay = today
                    completedNow = true
                elseif not allDone and h.completedToday then
                    h.completedToday = false
                end
            else
                h.completedToday = false
            end
            Model.recomputeHabitStreak(state, h)
            return true, completedNow
        end
    end
    return false, false
end

function Model.findHabitByQuery(state, query)
    local q = string.lower(Model.trim(query))
    if q == "" then
        return nil
    end
    for _, h in ipairs(state.habits) do
        if h.id == query or string.lower(h.title) == q then
            return h
        end
    end
    for _, h in ipairs(state.habits) do
        if string.find(string.lower(h.title), q, 1, true) then
            return h
        end
    end
    return nil
end

function Model.dailyProgress(state)
    local done = 0
    local total = 0
    local todayIso = Model.isoWeekday()
    for _, h in ipairs(state.habits) do
        if Model.isHabitActiveOnDay(h, todayIso) then
            local stepDone, stepTotal = Model.habitStepProgress(h)
            if stepTotal > 0 then
                done += stepDone
                total += stepTotal
            else
                total += 1
                if h.completedToday then
                    done += 1
                end
            end
        end
    end
    return done, total
end

function Model.activeDoingCount(state)
    local n = 0
    for _, card in ipairs(state.cards) do
        if not card.archived and Model.isCardDoing(state, card) then
            n += 1
        end
    end
    return n
end

function Model.topDoingTitle(state)
    local best = nil
    for _, card in ipairs(state.cards) do
        if not card.archived and Model.isCardDoing(state, card) then
            if best == nil or (card.order or 0) < (best.order or 0) then
                best = card
            end
        end
    end
    return best and best.title or nil
end

-- Midnight rollover: resets habits, refreshes streaks, and auto-archives old DONE cards.
function Model.checkMidnightRollover(state, opts)
    local today = Model.todayKey()
    if state.lastDate == today then
        return false
    end

    opts = opts or {}
    local archiveMode = opts.autoArchive or "midnight"

    for _, h in ipairs(state.habits) do
        h.completedToday = false
        if type(h.steps) == "table" then
            for _, stp in ipairs(h.steps) do
                stp.done = false
            end
        end
        Model.recomputeHabitStreak(state, h)
    end

    if archiveMode == "midnight" then
        Model.archiveDoneCards(state, 1)
    elseif archiveMode == "week" then
        Model.archiveDoneCards(state, 7)
    end

    state.lastDate = today
    return true
end

return Model
