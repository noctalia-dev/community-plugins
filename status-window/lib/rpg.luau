--!nonstrict
-- Core RPG engine: XP curve, E->SSS Ranks, customizable real-life stats,
-- Daily Quests, One-Off Quests, Quick Repeatable Habits, exact undo rollback,
-- weekly radar growth baseline, and optional Fatigue penalty.

local Rpg = {}

Rpg.STAT_KEYS = { "SPI", "MND", "SKL", "BDY", "DIS" }

Rpg.STAT_META = {
    SPI = { name = "Spirit",     hint = "Faith, mindfulness & reflection" },
    MND = { name = "Mind",       hint = "Learning, reading & clarity" },
    SKL = { name = "Skill",      hint = "Coding, craft & building" },
    BDY = { name = "Body",       hint = "Exercise, sleep & health" },
    DIS = { name = "Discipline", hint = "Focus, routines & willpower" },
}

Rpg.LEGACY_STAT_MAP = {
    STR = "BDY",
    VIT = "BDY",
    INT = "SKL",
    FOC = "DIS",
    CHA = "MND",
}

Rpg.DIFFICULTY_RANKS = { "E", "D", "C", "B", "A", "S", "SS", "SSS" }
Rpg.WEEKDAY_SHORT = { "Mon", "Tue", "Wed", "Thu", "Fri", "Sat", "Sun" }
Rpg.WEEKDAY_LETTER = { "M", "T", "W", "T", "F", "S", "S" }

Rpg.DIFFICULTY_XP = {
    E   = 10,
    D   = 20,
    C   = 35,
    B   = 60,
    A   = 100,
    S   = 150,
    SS  = 200,
    SSS = 300,
}

Rpg.VALID_THEMES = {
    manhwa_cyan = true,
    shadow_violet = true,
    emerald = true,
    crimson = true,
    noctalia = true,
}

Rpg.DAILY_CLEAR_BONUS_XP = 60
Rpg.SUB_STAT_RATIO = 0.30

function Rpg.defaultStatDefs()
    return {
        { key = "SPI", name = "Spirit" },
        { key = "MND", name = "Mind" },
        { key = "SKL", name = "Skill" },
        { key = "BDY", name = "Body" },
        { key = "DIS", name = "Discipline" },
    }
end

function Rpg.getStatDefs(state)
    if type(state) == "table" and type(state.statDefs) == "table" and #state.statDefs > 0 then
        return state.statDefs
    end
    return Rpg.defaultStatDefs()
end

function Rpg.hasStat(state, key)
    if not key or key == "" then return false end
    for _, def in ipairs(Rpg.getStatDefs(state)) do
        if def.key == key then return true end
    end
    return false
end

function Rpg.firstStatKey(state)
    local defs = Rpg.getStatDefs(state)
    return defs[1] and defs[1].key or "DIS"
end

function Rpg.sanitizeStatKey(rawKey, rawName)
    local cleaned = string.upper(string.gsub(tostring(rawKey or ""), "[^%w]", ""))
    if cleaned == "" then
        cleaned = string.upper(string.gsub(tostring(rawName or ""), "[^%w]", ""))
        cleaned = string.sub(cleaned, 1, 3)
    else
        cleaned = string.sub(cleaned, 1, 4)
    end
    return cleaned
end

function Rpg.xpForDifficulty(rank)
    return Rpg.DIFFICULTY_XP[rank] or Rpg.DIFFICULTY_XP.D
end

function Rpg.inferDifficultyFromXp(xp)
    local n = tonumber(xp) or 20
    if n >= 250 then return "SSS" end
    if n >= 175 then return "SS" end
    if n >= 125 then return "S" end
    if n >= 80  then return "A" end
    if n >= 48  then return "B" end
    if n >= 28  then return "C" end
    if n >= 15  then return "D" end
    return "E"
end

function Rpg.todayStr()
    return os.date("%Y-%m-%d")
end

function Rpg.weekStr()
    return os.date("%Y-W%W")
end

function Rpg.weekdayForTime(ts)
    local w = tonumber(os.date("%w", ts)) or 1 -- 0=Sun..6=Sat
    return (w == 0) and 7 or w -- 1=Mon..7=Sun
end

function Rpg.todayWeekday()
    return Rpg.weekdayForTime(os.time())
end

function Rpg.weekdayForDateStr(dateStr)
    if type(dateStr) ~= "string" then return Rpg.todayWeekday() end
    local y, m, d = string.match(dateStr, "^(%d%d%d%d)%-(%d%d)%-(%d%d)$")
    if not y then return Rpg.todayWeekday() end
    local ts = os.time({
        year = tonumber(y),
        month = tonumber(m),
        day = tonumber(d),
        hour = 12,
        min = 0,
        sec = 0,
    })
    return Rpg.weekdayForTime(ts)
end

function Rpg.normalizeDays(rawDays)
    local seen = {}
    if type(rawDays) == "table" then
        for _, v in ipairs(rawDays) do
            local n = math.floor(tonumber(v) or 0)
            if n >= 1 and n <= 7 then
                seen[n] = true
            end
        end
    end
    local out = {}
    for d = 1, 7 do
        if seen[d] then table.insert(out, d) end
    end
    if #out == 0 then
        return { 1, 2, 3, 4, 5, 6, 7 }
    end
    return out
end

function Rpg.isEveryDay(days)
    if type(days) ~= "table" or #days == 0 then return true end
    return #Rpg.normalizeDays(days) == 7
end

function Rpg.isQuestActiveOnDay(q, weekday)
    local wd = weekday or Rpg.todayWeekday()
    if type(q) ~= "table" or type(q.days) ~= "table" or #q.days == 0 then
        return true
    end
    for _, d in ipairs(q.days) do
        if d == wd then return true end
    end
    return false
end

function Rpg.formatDaysLabel(days, showEveryDay)
    local norm = Rpg.normalizeDays(days)
    if #norm == 7 then
        return showEveryDay and "Every Day" or ""
    end
    if #norm == 5 and norm[1] == 1 and norm[5] == 5 then
        return "Weekdays"
    end
    if #norm == 2 and norm[1] == 6 and norm[2] == 7 then
        return "Weekends"
    end
    local parts = {}
    for _, d in ipairs(norm) do
        table.insert(parts, Rpg.WEEKDAY_SHORT[d])
    end
    return table.concat(parts, "/")
end

function Rpg.xpNeeded(level)
    local lv = math.max(1, math.floor(level or 1))
    return math.floor(100 * (lv ^ 1.35))
end

function Rpg.rankForLevel(level)
    local lv = level or 1
    if lv >= 90 then return "SSS" end
    if lv >= 70 then return "SS" end
    if lv >= 50 then return "S" end
    if lv >= 35 then return "A" end
    if lv >= 20 then return "B" end
    if lv >= 10 then return "C" end
    if lv >= 5  then return "D" end
    return "E"
end

function Rpg.nextId(state, prefix)
    state.seq = (state.seq or 100) + 1
    return prefix .. "_" .. tostring(state.seq)
end

local function copyMap(tbl)
    local out = {}
    for k, v in pairs(tbl or {}) do
        out[k] = v
    end
    return out
end

function Rpg.snapshotWeekBaseline(state)
    state.weekStart = Rpg.weekStr()
    state.weekBaseline = {
        stats = copyMap(state.stats),
        statProgress = copyMap(state.statProgress),
    }
end

function Rpg.defaultState()
    local today = Rpg.todayStr()
    local baseStats = { SPI = 1, MND = 1, SKL = 1, BDY = 1, DIS = 1 }
    local baseProg  = { SPI = 0, MND = 0, SKL = 0, BDY = 0, DIS = 0 }
    return {
        version = 1,
        statSchemaVersion = 2,
        rev = 1,
        seq = 100,
        playerName = "Player",
        customNameSet = false,
        avatarPath = "",
        avatarRawPath = "",
        avatarOrigPath = "",
        avatarShape = "square",
        avatarAlign = "center",
        theme = "manhwa_cyan",
        statsView = "bars",
        barDisplay = "text",
        barIcon = "swords",
        showBanners = true,
        penaltyEnabled = true,
        soundsEnabled = true,
        settingsTipSeen = false,
        level = 1,
        xp = 0,
        totalXp = 0,
        todayXp = 0,
        statDefs = Rpg.defaultStatDefs(),
        stats = copyMap(baseStats),
        statProgress = copyMap(baseProg),
        weekStart = Rpg.weekStr(),
        weekBaseline = {
            stats = copyMap(baseStats),
            statProgress = copyMap(baseProg),
        },
        activityLog = {},
        fatigued = false,
        lastResetDate = today,
        dailyBonusClaimed = false,
        dailyQuests = {
            { id = "dq_1", title = "Physical Training (20m)",   stats = { "BDY" },        rank = "C", xp = 35, done = false },
            { id = "dq_2", title = "Deep Study / Coding (45m)", stats = { "MND", "SKL" }, rank = "C", xp = 35, done = false },
            { id = "dq_3", title = "Hydrate & Sleep on Time",   stats = { "BDY" },        rank = "D", xp = 20, done = false },
        },
        oneOffQuests = {},
        habits = {
            { id = "hb_1", title = "+10 Pushups",     stats = { "BDY" }, rank = "E", xp = 10, todayCount = 0, totalCount = 0 },
            { id = "hb_2", title = "+25m Focus",      stats = { "DIS" }, rank = "D", xp = 20, todayCount = 0, totalCount = 0 },
            { id = "hb_3", title = "+1 Glass Water",  stats = { "BDY" }, rank = "E", xp = 10, todayCount = 0, totalCount = 0 },
            { id = "hb_4", title = "+15m Reading",    stats = { "MND" }, rank = "E", xp = 10, todayCount = 0, totalCount = 0 },
        },
    }
end

function Rpg.ensureSchema(state)
    local def = Rpg.defaultState()
    if type(state) ~= "table" then
        return def, true
    end
    local migrated = false

    -- Migrate legacy RPG stats (STR/INT/VIT/FOC/CHA starting at 10) -> real-life stats starting at 1
    if state.statSchemaVersion ~= 2 then
        migrated = true
        local oldStats = type(state.stats) == "table" and state.stats or {}
        local oldProg = type(state.statProgress) == "table" and state.statProgress or {}
        local newStats = { SPI = 1, MND = 1, SKL = 1, BDY = 1, DIS = 1 }
        local newProg  = { SPI = 0, MND = 0, SKL = 0, BDY = 0, DIS = 0 }

        for oldKey, newKey in pairs(Rpg.LEGACY_STAT_MAP) do
            local gained = math.max(0, (tonumber(oldStats[oldKey]) or 10) - 10)
            newStats[newKey] = newStats[newKey] + gained
            newProg[newKey] = newProg[newKey] + math.max(0, tonumber(oldProg[oldKey]) or 0)
        end
        for _, key in ipairs(Rpg.STAT_KEYS) do
            while newProg[key] >= 30 do
                newProg[key] = newProg[key] - 30
                newStats[key] = newStats[key] + 1
            end
        end

        state.stats = newStats
        state.statProgress = newProg
        state.statSchemaVersion = 2
    end

    for k, v in pairs(def) do
        if state[k] == nil then
            state[k] = v
            migrated = true
        end
    end

    if type(state.avatarPath) ~= "string" then
        state.avatarPath = ""
        migrated = true
    end
    if type(state.avatarRawPath) ~= "string" then
        state.avatarRawPath = ""
        migrated = true
    end
    if type(state.avatarOrigPath) ~= "string" then
        state.avatarOrigPath = ""
        migrated = true
    end
    if state.avatarShape ~= "square" and state.avatarShape ~= "circle" then
        state.avatarShape = "square"
        migrated = true
    end
    if state.avatarAlign ~= "top" and state.avatarAlign ~= "center" and state.avatarAlign ~= "bottom" then
        state.avatarAlign = "center"
        migrated = true
    end
    if not Rpg.VALID_THEMES[state.theme] then
        state.theme = "manhwa_cyan"
        migrated = true
    end
    if state.statsView ~= "bars" and state.statsView ~= "radar" then
        state.statsView = "bars"
        migrated = true
    end
    if state.barDisplay ~= "text" and state.barDisplay ~= "icon" and state.barDisplay ~= "both" then
        state.barDisplay = "text"
        migrated = true
    end
    if type(state.barIcon) ~= "string" or state.barIcon == "" then
        state.barIcon = "swords"
        migrated = true
    end
    if type(state.todayXp) ~= "number" then state.todayXp = 0 end

    if type(state.statDefs) ~= "table" or #state.statDefs == 0 then
        state.statDefs = Rpg.defaultStatDefs()
        migrated = true
    end
    if type(state.stats) ~= "table" then state.stats = def.stats end
    if type(state.statProgress) ~= "table" then state.statProgress = def.statProgress end
    for _, sd in ipairs(state.statDefs) do
        if type(state.stats[sd.key]) ~= "number" then state.stats[sd.key] = 1 end
        if type(state.statProgress[sd.key]) ~= "number" then state.statProgress[sd.key] = 0 end
    end

    -- Ensure weekly baseline exists and rolls over on new ISO week
    local curWeek = Rpg.weekStr()
    if type(state.weekBaseline) ~= "table" or type(state.weekBaseline.stats) ~= "table" or state.weekStart ~= curWeek then
        Rpg.snapshotWeekBaseline(state)
        migrated = true
    end

    local fallbackKey = Rpg.firstStatKey(state)
    if type(state.activityLog) ~= "table" then
        state.activityLog = {}
        migrated = true
    end
    local today = Rpg.todayStr()
    if (state.todayXp or 0) > 0 and state.activityLog[today] == nil then
        state.activityLog[today] = {
            xp = state.todayXp,
            tasks = 1,
            dailyCleared = state.dailyBonusClaimed == true,
        }
        migrated = true
    end
    if type(state.dailyQuests) ~= "table" then state.dailyQuests = {} end
    if type(state.oneOffQuests) ~= "table" then state.oneOffQuests = {} end
    if type(state.habits) ~= "table" then state.habits = {} end

    local function normalizeStatList(rawStats, legacyStat)
        local out = {}
        local seen = {}
        local source = {}
        if type(rawStats) == "table" and #rawStats > 0 then
            source = rawStats
        elseif type(legacyStat) == "string" and legacyStat ~= "" then
            source = { legacyStat }
        end
        for _, k in ipairs(source) do
            local mapped = k
            if Rpg.LEGACY_STAT_MAP[mapped] and Rpg.hasStat(state, Rpg.LEGACY_STAT_MAP[mapped]) then
                mapped = Rpg.LEGACY_STAT_MAP[mapped]
                migrated = true
            end
            if Rpg.hasStat(state, mapped) and not seen[mapped] then
                seen[mapped] = true
                table.insert(out, mapped)
            end
        end
        if #out == 0 then
            table.insert(out, fallbackKey)
            migrated = true
        end
        return out
    end

    local function normalizeList(list)
        for _, item in ipairs(list) do
            local hadStatsTable = (type(item.stats) == "table" and #item.stats > 0)
            item.stats = normalizeStatList(item.stats, item.stat)
            item.stat = item.stats[1]
            if not hadStatsTable then
                migrated = true
            end
            if not item.rank or not Rpg.DIFFICULTY_XP[item.rank] then
                item.rank = Rpg.inferDifficultyFromXp(item.xp)
                migrated = true
            end
            item.xp = Rpg.xpForDifficulty(item.rank)
        end
    end

    normalizeList(state.dailyQuests)
    for _, q in ipairs(state.dailyQuests) do
        if q.days ~= nil then
            local norm = Rpg.normalizeDays(q.days)
            if #norm == 7 then
                q.days = nil
                migrated = true
            else
                q.days = norm
            end
        end
    end
    normalizeList(state.oneOffQuests)
    normalizeList(state.habits)

    -- Backfill today's detailed activity items & per-stat XP from already-completed quests/habits
    -- when upgrading from an older state.json that only stored { xp, tasks, dailyCleared }.
    if state.lastResetDate == today then
        local todayEntry = state.activityLog[today]
        local needsItems = (type(todayEntry) == "table") and (type(todayEntry.items) ~= "table" or #todayEntry.items == 0)
        local needsStats = (type(todayEntry) == "table") and (type(todayEntry.stats) ~= "table" or next(todayEntry.stats) == nil)
        if needsItems or needsStats then
            local builtItems = {}
            local builtStats = {}
            local function addBackfill(kind, item, count)
                local c = math.max(1, math.floor(count or 1))
                local unitXp = item.awardedXp or Rpg.xpForDifficulty(item.rank)
                local stList = item.awardedStats or item.stats or { fallbackKey }
                local copyS = {}
                for _, sk in ipairs(stList) do table.insert(copyS, sk) end
                table.insert(builtItems, {
                    id = item.id,
                    kind = kind,
                    title = item.title,
                    rank = item.rank,
                    xp = unitXp * c,
                    stats = copyS,
                    count = c,
                })
                if kind ~= "habit_fail" then
                    if type(item.awardedStatXpMap) == "table" then
                        for sk, v in pairs(item.awardedStatXpMap) do
                            builtStats[sk] = (builtStats[sk] or 0) + (math.floor(tonumber(v) or 0) * c)
                        end
                    elseif type(item.awardedStatXp) == "number" then
                        for _, sk in ipairs(copyS) do
                            builtStats[sk] = (builtStats[sk] or 0) + (item.awardedStatXp * c)
                        end
                    else
                        local xpMap = Rpg.statXpMap(unitXp, copyS)
                        for sk, v in pairs(xpMap) do
                            builtStats[sk] = (builtStats[sk] or 0) + (v * c)
                        end
                    end
                end
            end

            for _, q in ipairs(state.dailyQuests) do
                if q.done then addBackfill("daily", q, 1) end
            end
            for _, q in ipairs(state.oneOffQuests) do
                if q.done then addBackfill("oneoff", q, 1) end
            end
            for _, h in ipairs(state.habits) do
                local tc = h.todayCount or 0
                if tc > 0 then
                    addBackfill("habit", h, tc)
                elseif tc < 0 then
                    addBackfill("habit_fail", h, -tc)
                end
            end
            if state.dailyBonusClaimed then
                local bStat = state.dailyBonusStat or (Rpg.hasStat(state, "DIS") and "DIS" or fallbackKey)
                builtStats[bStat] = (builtStats[bStat] or 0) + 30
            end

            if #builtItems > 0 then
                if needsItems then
                    todayEntry.items = builtItems
                    migrated = true
                end
                if needsStats and next(builtStats) ~= nil then
                    todayEntry.stats = builtStats
                    migrated = true
                end
            end
        end
    end

    return state, migrated
end

function Rpg.dailyProgress(state, weekday)
    local wd = weekday or Rpg.todayWeekday()
    local total = 0
    local done = 0
    for _, q in ipairs(state.dailyQuests or {}) do
        if Rpg.isQuestActiveOnDay(q, wd) then
            total = total + 1
            if q.done then done = done + 1 end
        end
    end
    return done, total
end

local function pruneActivityEntry(state, dateKey, entry)
    local hasItems = type(entry.items) == "table" and #entry.items > 0
    local hasStats = false
    if type(entry.stats) == "table" then
        for _, v in pairs(entry.stats) do
            if (tonumber(v) or 0) > 0 then
                hasStats = true
                break
            end
        end
    end
    if (entry.xp or 0) <= 0 and (entry.tasks or 0) <= 0 and not entry.dailyCleared and not hasItems and not hasStats then
        state.activityLog[dateKey] = nil
    else
        state.activityLog[dateKey] = entry
    end
end

function Rpg.recordActivity(state, deltaXp, deltaTasks, dailyClearedFlag)
    if type(state.activityLog) ~= "table" then
        state.activityLog = {}
    end
    local today = Rpg.todayStr()
    local entry = state.activityLog[today]
    if type(entry) ~= "table" then
        entry = { xp = 0, tasks = 0, dailyCleared = false }
    end
    entry.xp = math.max(0, (entry.xp or 0) + math.floor(deltaXp or 0))
    entry.tasks = math.max(0, (entry.tasks or 0) + math.floor(deltaTasks or 0))
    if dailyClearedFlag ~= nil then
        entry.dailyCleared = dailyClearedFlag == true
    end
    pruneActivityEntry(state, today, entry)
end

function Rpg.recordActivityStats(state, statDeltas)
    if type(statDeltas) ~= "table" then return end
    if type(state.activityLog) ~= "table" then
        state.activityLog = {}
    end
    local today = Rpg.todayStr()
    local entry = state.activityLog[today]
    if type(entry) ~= "table" then
        entry = { xp = 0, tasks = 0, dailyCleared = false }
    end
    if type(entry.stats) ~= "table" then
        entry.stats = {}
    end
    for k, delta in pairs(statDeltas) do
        local cur = (tonumber(entry.stats[k]) or 0) + math.floor(delta or 0)
        if cur <= 0 then
            entry.stats[k] = nil
        else
            entry.stats[k] = cur
        end
    end
    pruneActivityEntry(state, today, entry)
end

function Rpg.recordActivityItem(state, kind, title, xpPerUnit, statsList, deltaCount, itemId, rank)
    local delta = math.floor(deltaCount or 0)
    if delta == 0 or not title or title == "" then return end
    if type(state.activityLog) ~= "table" then
        state.activityLog = {}
    end
    local today = Rpg.todayStr()
    local entry = state.activityLog[today]
    if type(entry) ~= "table" then
        entry = { xp = 0, tasks = 0, dailyCleared = false }
    end
    if type(entry.items) ~= "table" then
        entry.items = {}
    end

    local foundIdx = nil
    for i, it in ipairs(entry.items) do
        if it.kind == kind and ((itemId and it.id == itemId) or it.title == title) then
            foundIdx = i
            break
        end
    end

    local unitXp = math.max(0, math.floor(xpPerUnit or 0))
    if foundIdx then
        local it = entry.items[foundIdx]
        local newCount = (it.count or 1) + delta
        if newCount <= 0 then
            table.remove(entry.items, foundIdx)
        else
            it.count = newCount
            it.title = title
            if itemId then it.id = itemId end
            if rank then it.rank = rank end
            it.xp = math.max(0, (it.xp or 0) + (unitXp * delta))
            if type(statsList) == "table" and #statsList > 0 then
                local copyS = {}
                for _, s in ipairs(statsList) do table.insert(copyS, s) end
                it.stats = copyS
            end
        end
    elseif delta > 0 then
        local copyS = {}
        for _, s in ipairs(statsList or {}) do table.insert(copyS, s) end
        table.insert(entry.items, {
            id = itemId,
            kind = kind,
            title = title,
            rank = rank,
            xp = unitXp * delta,
            stats = copyS,
            count = delta,
        })
    end

    pruneActivityEntry(state, today, entry)
end

function Rpg.activityLevel(entry)
    if type(entry) ~= "table" then return 0 end
    local xp = entry.xp or 0
    if xp <= 0 and (entry.tasks or 0) <= 0 then return 0 end
    if xp >= 140 or (entry.dailyCleared and xp >= 90) then return 4 end
    if xp >= 70 then return 3 end
    if xp >= 30 then return 2 end
    return 1
end

-- Build 16-week (112-day) Monday-aligned calendar grid ending with the current week.
function Rpg.buildHeatmapData(state, numWeeks)
    local weeksCount = numWeeks or 16
    local log = type(state.activityLog) == "table" and state.activityLog or {}

    local nowT = os.date("*t")
    local todayNoon = os.time({
        year = nowT.year,
        month = nowT.month,
        day = nowT.day,
        hour = 12,
        min = 0,
        sec = 0,
    })
    local todayKey = os.date("%Y-%m-%d", todayNoon)
    local monOffset = (nowT.wday + 5) % 7 -- Mon=0 .. Sun=6
    local thisWeekMon = todayNoon - (monOffset * 86400)
    local startMon = thisWeekMon - ((weeksCount - 1) * 7 * 86400)

    local weeks = {}
    local daysByKey = {}
    local activeDays = 0
    local bestDayXp = 0
    local dailyClears = 0
    local recentActive = {}
    local weekStatTotals = {}
    local sevenDaysCutoff = todayNoon - (6 * 86400)

    local prevMonth = nil
    for w = 0, weeksCount - 1 do
        local colDays = {}
        local colMonthLabel = ""
        for d = 0, 6 do
            local ts = startMon + ((w * 7 + d) * 86400)
            local key = os.date("%Y-%m-%d", ts)
            local isFuture = (ts > todayNoon)
            local isToday = (key == todayKey)
            local entry = (not isFuture) and log[key] or nil
            local level = isFuture and -1 or Rpg.activityLevel(entry)

            if d == 0 then
                local m = os.date("%b", ts)
                if m ~= prevMonth then
                    colMonthLabel = m
                    prevMonth = m
                end
            end

            local xp = entry and (entry.xp or 0) or 0
            local tasks = entry and (entry.tasks or 0) or 0
            local cleared = entry and (entry.dailyCleared == true) or false
            local entryStats = (entry and type(entry.stats) == "table") and entry.stats or {}
            local entryItems = (entry and type(entry.items) == "table") and entry.items or {}

            if not isFuture and ts >= sevenDaysCutoff then
                for sk, sxp in pairs(entryStats) do
                    local n = tonumber(sxp) or 0
                    if n > 0 then
                        weekStatTotals[sk] = (weekStatTotals[sk] or 0) + n
                    end
                end
            end

            if not isFuture then
                local sortedStats = {}
                for sk, sxp in pairs(entryStats) do
                    local n = tonumber(sxp) or 0
                    if n > 0 then
                        table.insert(sortedStats, { key = sk, xp = n, levels = math.floor(n / 30) })
                    end
                end
                table.sort(sortedStats, function(a, b)
                    if a.xp ~= b.xp then return a.xp > b.xp end
                    return a.key < b.key
                end)

                daysByKey[key] = {
                    dateKey = key,
                    label = isToday and (os.date("%b %d", ts) .. " (Today)") or os.date("%b %d", ts),
                    fullLabel = isToday and (os.date("%a, %b %d", ts) .. " (Today)") or os.date("%a, %b %d", ts),
                    xp = xp,
                    tasks = tasks,
                    cleared = cleared,
                    stats = sortedStats,
                    items = entryItems,
                }
            end

            if not isFuture and (xp > 0 or tasks > 0) then
                activeDays = activeDays + 1
                if xp > bestDayXp then bestDayXp = xp end
                if cleared then dailyClears = dailyClears + 1 end
                table.insert(recentActive, {
                    dateKey = key,
                    label = isToday and (os.date("%b %d", ts) .. " (Today)") or os.date("%b %d", ts),
                    xp = xp,
                    tasks = tasks,
                    cleared = cleared,
                })
            end

            local tip
            if isFuture then
                tip = os.date("%b %d", ts) .. " (Upcoming)"
            elseif xp > 0 or tasks > 0 then
                tip = os.date("%b %d", ts) .. "  •  +" .. tostring(xp) .. " XP  •  " .. tostring(tasks) .. (tasks == 1 and " task" or " tasks")
                if cleared then tip = tip .. "  •  Daily Clear" end
            else
                tip = os.date("%b %d", ts) .. "  •  No activity"
            end

            table.insert(colDays, {
                dateKey = key,
                level = level,
                isToday = isToday,
                isFuture = isFuture,
                tooltip = tip,
            })
        end
        table.insert(weeks, {
            monthLabel = colMonthLabel,
            days = colDays,
        })
    end

    -- Reverse recentActive so newest is first, cap at 5
    local recent = {}
    for i = #recentActive, math.max(1, #recentActive - 4), -1 do
        table.insert(recent, recentActive[i])
    end

    local weekStats = {}
    for sk, sxp in pairs(weekStatTotals) do
        table.insert(weekStats, { key = sk, xp = sxp, levels = math.floor(sxp / 30) })
    end
    table.sort(weekStats, function(a, b)
        if a.levels ~= b.levels then return a.levels > b.levels end
        if a.xp ~= b.xp then return a.xp > b.xp end
        return a.key < b.key
    end)

    return {
        weeks = weeks,
        daysByKey = daysByKey,
        weekStats = weekStats,
        activeDays = activeDays,
        bestDayXp = bestDayXp,
        dailyClears = dailyClears,
        recent = recent,
    }
end

function Rpg.itemStats(state, item)
    local out = {}
    local seen = {}
    if type(item) == "table" then
        local src = (type(item.stats) == "table" and #item.stats > 0) and item.stats or (item.stat and { item.stat } or {})
        for _, k in ipairs(src) do
            if Rpg.hasStat(state, k) and not seen[k] then
                seen[k] = true
                table.insert(out, k)
            end
        end
    end
    if #out == 0 then
        table.insert(out, Rpg.firstStatKey(state))
    end
    return out
end

function Rpg.statShareXp(totalXp, statCount)
    local n = math.max(1, statCount or 1)
    return math.max(1, math.floor((totalXp / n) + 0.5))
end

-- Main + Sub stat XP distribution:
-- 1st selected stat (Main) receives 100% of Rank XP; each additional stat (Sub) receives 30% bonus stat XP.
function Rpg.statXpMap(totalXp, statKeys)
    local out = {}
    local xp = math.max(0, math.floor(totalXp or 0))
    if xp <= 0 then return out end
    if type(statKeys) == "string" and statKeys ~= "" then
        out[statKeys] = xp
        return out
    end
    if type(statKeys) ~= "table" or #statKeys == 0 then
        return out
    end
    local subXp = math.max(1, math.floor((xp * Rpg.SUB_STAT_RATIO) + 0.5))
    for i, k in ipairs(statKeys) do
        if type(k) == "string" and k ~= "" and out[k] == nil then
            out[k] = (i == 1) and xp or subXp
        end
    end
    return out
end

-- Award XP and direct stat growth from completed tasks/habits.
-- statKeys may be a single stat string OR an ordered array (1st = Main 100%, rest = Sub 30% each).
-- perStatXpOverride may be a per-stat table { [key] = xp }, a legacy scalar number, or nil.
-- Every 30 stat-XP earned on a stat raises that stat by +1 automatically.
function Rpg.grantReward(state, xpAmount, statKeys, directStatPoints, perStatXpOverride)
    local events = {}
    local gainedXp = math.max(0, math.floor(xpAmount or 0))

    local keys = {}
    if type(statKeys) == "table" then
        for _, k in ipairs(statKeys) do
            if state.stats[k] ~= nil then table.insert(keys, k) end
        end
    elseif type(statKeys) == "string" and state.stats[statKeys] ~= nil then
        table.insert(keys, statKeys)
    end

    local statDeltas = {}
    if #keys > 0 then
        if directStatPoints and directStatPoints > 0 then
            for _, k in ipairs(keys) do
                state.stats[k] = state.stats[k] + directStatPoints
                statDeltas[k] = (statDeltas[k] or 0) + (directStatPoints * 30)
            end
        elseif gainedXp > 0 then
            local xpMap = (type(perStatXpOverride) == "table") and perStatXpOverride or nil
            local scalar = (type(perStatXpOverride) == "number") and perStatXpOverride or nil
            if not xpMap and not scalar then
                xpMap = Rpg.statXpMap(gainedXp, keys)
            end
            for _, k in ipairs(keys) do
                local gainForStat = scalar or (xpMap and xpMap[k]) or 0
                if gainForStat > 0 then
                    state.statProgress[k] = (state.statProgress[k] or 0) + gainForStat
                    statDeltas[k] = (statDeltas[k] or 0) + gainForStat
                    while state.statProgress[k] >= 30 do
                        state.statProgress[k] = state.statProgress[k] - 30
                        state.stats[k] = state.stats[k] + 1
                    end
                end
            end
        end
    end

    state.xp = (state.xp or 0) + gainedXp
    state.totalXp = (state.totalXp or 0) + gainedXp
    state.todayXp = (state.todayXp or 0) + gainedXp
    if gainedXp > 0 then
        Rpg.recordActivity(state, gainedXp, 0, nil)
    end
    if next(statDeltas) ~= nil then
        Rpg.recordActivityStats(state, statDeltas)
    end

    local leveledUp = false
    local oldRank = Rpg.rankForLevel(state.level)

    while state.xp >= Rpg.xpNeeded(state.level) do
        state.xp = state.xp - Rpg.xpNeeded(state.level)
        state.level = state.level + 1
        leveledUp = true
    end

    local newRank = Rpg.rankForLevel(state.level)
    if leveledUp then
        local subtitle = "Reached Level " .. tostring(state.level)
        if newRank ~= oldRank then
            subtitle = subtitle .. "  •  " .. newRank .. "-RANK!"
        end
        table.insert(events, {
            kind = "level_up",
            rank = newRank,
            title = "[ LEVEL UP! ]",
            subtitle = subtitle,
        })
    end

    return events
end

-- Exact mathematical inverse of grantReward: cleanly subtracts XP, rolls back level-ups,
-- and subtracts stat XP / stat points across Main + Sub stats down to baseline (Level 1, Stat 1).
function Rpg.revokeReward(state, xpAmount, statKeys, directStatPoints, perStatXpOverride)
    local lostXp = math.max(0, math.floor(xpAmount or 0))

    local keys = {}
    if type(statKeys) == "table" then
        for _, k in ipairs(statKeys) do
            if state.stats[k] ~= nil then table.insert(keys, k) end
        end
    elseif type(statKeys) == "string" and state.stats[statKeys] ~= nil then
        table.insert(keys, statKeys)
    end

    local statDeltas = {}
    if #keys > 0 then
        if directStatPoints and directStatPoints > 0 then
            for _, k in ipairs(keys) do
                state.stats[k] = math.max(1, (state.stats[k] or 1) - directStatPoints)
                statDeltas[k] = (statDeltas[k] or 0) - (directStatPoints * 30)
            end
        elseif lostXp > 0 then
            local xpMap = (type(perStatXpOverride) == "table") and perStatXpOverride or nil
            local scalar = (type(perStatXpOverride) == "number") and perStatXpOverride or nil
            if not xpMap and not scalar then
                xpMap = Rpg.statXpMap(lostXp, keys)
            end
            for _, k in ipairs(keys) do
                local lossForStat = scalar or (xpMap and xpMap[k]) or 0
                if lossForStat > 0 then
                    state.statProgress[k] = (state.statProgress[k] or 0) - lossForStat
                    statDeltas[k] = (statDeltas[k] or 0) - lossForStat
                    while state.statProgress[k] < 0 and (state.stats[k] or 1) > 1 do
                        state.stats[k] = state.stats[k] - 1
                        state.statProgress[k] = state.statProgress[k] + 30
                    end
                    if state.statProgress[k] < 0 then
                        state.statProgress[k] = 0
                    end
                end
            end
        end
    end

    state.totalXp = math.max(0, (state.totalXp or 0) - lostXp)
    state.todayXp = math.max(0, (state.todayXp or 0) - lostXp)
    if lostXp > 0 then
        Rpg.recordActivity(state, -lostXp, 0, nil)
    end
    if next(statDeltas) ~= nil then
        Rpg.recordActivityStats(state, statDeltas)
    end
    state.xp = (state.xp or 0) - lostXp
    while state.xp < 0 and (state.level or 1) > 1 do
        state.level = state.level - 1
        state.xp = state.xp + Rpg.xpNeeded(state.level)
    end
    if state.xp < 0 then
        state.xp = 0
    end
end

function Rpg.toggleDailyQuest(state, questId)
    local events = {}
    for _, q in ipairs(state.dailyQuests) do
        if q.id == questId then
            if q.done then
                q.done = false
                if state.dailyBonusClaimed then
                    state.dailyBonusClaimed = false
                    local bStat = state.dailyBonusStat or (Rpg.hasStat(state, "DIS") and "DIS" or Rpg.firstStatKey(state))
                    Rpg.revokeReward(state, Rpg.DAILY_CLEAR_BONUS_XP, bStat, 1)
                    Rpg.recordActivity(state, 0, 0, false)
                    state.dailyBonusStat = nil
                end
                if q.claimedToday ~= false then
                    local revXp = q.awardedXp or Rpg.xpForDifficulty(q.rank)
                    local revStats = q.awardedStats or Rpg.itemStats(state, q)
                    local revOverride = q.awardedStatXpMap or q.awardedStatXp
                    Rpg.revokeReward(state, revXp, revStats, nil, revOverride)
                    Rpg.recordActivity(state, 0, -1, nil)
                    Rpg.recordActivityItem(state, "daily", q.title, revXp, revStats, -1, q.id, q.rank)
                end
                q.claimedToday = false
                q.awardedXp = nil
                q.awardedStat = nil
                q.awardedStats = nil
                q.awardedStatXp = nil
                q.awardedStatXpMap = nil
                return events, false
            end

            q.done = true
            local xpGain = Rpg.xpForDifficulty(q.rank)
            local targetStats = Rpg.itemStats(state, q)
            local xpMap = Rpg.statXpMap(xpGain, targetStats)
            q.claimedToday = true
            q.awardedXp = xpGain
            q.awardedStats = targetStats
            q.awardedStatXp = nil
            q.awardedStatXpMap = xpMap
            local evs = Rpg.grantReward(state, xpGain, targetStats, nil, xpMap)
            Rpg.recordActivity(state, 0, 1, nil)
            Rpg.recordActivityItem(state, "daily", q.title, xpGain, targetStats, 1, q.id, q.rank)
            for _, e in ipairs(evs) do table.insert(events, e) end

            local done, total = Rpg.dailyProgress(state)
            if total > 0 and done == total and not state.dailyBonusClaimed then
                state.dailyBonusClaimed = true
                state.fatigued = false
                local bonusStat = Rpg.hasStat(state, "DIS") and "DIS" or Rpg.firstStatKey(state)
                state.dailyBonusStat = bonusStat
                local bonusEvs = Rpg.grantReward(state, Rpg.DAILY_CLEAR_BONUS_XP, bonusStat, 1)
                Rpg.recordActivity(state, 0, 0, true)
                for _, e in ipairs(bonusEvs) do table.insert(events, e) end

                local bonusNote = "Daily Bonus +" .. tostring(Rpg.DAILY_CLEAR_BONUS_XP) .. " XP (+" .. "1 " .. tostring(bonusStat) .. ")"
                local attachedToLevelUp = false
                for _, e in ipairs(events) do
                    if e.kind == "level_up" then
                        e.subtitle = e.subtitle .. "  •  " .. bonusNote
                        attachedToLevelUp = true
                    end
                end
                if not attachedToLevelUp then
                    table.insert(events, {
                        kind = "daily_clear",
                        title = "[ DAILY QUEST CLEAR ]",
                        subtitle = bonusNote,
                    })
                end
            end
            return events, true
        end
    end
    return events, false
end

function Rpg.toggleOneOffQuest(state, questId)
    local events = {}
    for _, q in ipairs(state.oneOffQuests) do
        if q.id == questId then
            if q.done then
                q.done = false
                if q.claimedToday ~= false then
                    local revXp = q.awardedXp or Rpg.xpForDifficulty(q.rank)
                    local revStats = q.awardedStats or Rpg.itemStats(state, q)
                    local revOverride = q.awardedStatXpMap or q.awardedStatXp
                    Rpg.revokeReward(state, revXp, revStats, nil, revOverride)
                    Rpg.recordActivity(state, 0, -1, nil)
                    Rpg.recordActivityItem(state, "oneoff", q.title, revXp, revStats, -1, q.id, q.rank)
                end
                q.claimedToday = false
                q.awardedXp = nil
                q.awardedStat = nil
                q.awardedStats = nil
                q.awardedStatXp = nil
                q.awardedStatXpMap = nil
                return events, false
            end
            q.done = true
            local xpGain = Rpg.xpForDifficulty(q.rank)
            local targetStats = Rpg.itemStats(state, q)
            local xpMap = Rpg.statXpMap(xpGain, targetStats)
            q.claimedToday = true
            q.awardedXp = xpGain
            q.awardedStats = targetStats
            q.awardedStatXp = nil
            q.awardedStatXpMap = xpMap
            local evs = Rpg.grantReward(state, xpGain, targetStats, nil, xpMap)
            Rpg.recordActivity(state, 0, 1, nil)
            Rpg.recordActivityItem(state, "oneoff", q.title, xpGain, targetStats, 1, q.id, q.rank)
            for _, e in ipairs(evs) do table.insert(events, e) end
            return events, true
        end
    end
    return events, false
end

function Rpg.triggerHabit(state, habitId)
    local events = {}
    for _, h in ipairs(state.habits) do
        if h.id == habitId then
            local prevCount = h.todayCount or 0
            h.todayCount = prevCount + 1
            if prevCount >= 0 then
                h.totalCount = (h.totalCount or 0) + 1
            end
            local xpGain = Rpg.xpForDifficulty(h.rank)
            local targetStats = Rpg.itemStats(state, h)
            local xpMap = Rpg.statXpMap(xpGain, targetStats)
            local evs = Rpg.grantReward(state, xpGain, targetStats, nil, xpMap)
            if prevCount < 0 then
                -- Recovering from a failed habit logged earlier today
                Rpg.recordActivityItem(state, "habit_fail", h.title, xpGain, targetStats, -1, h.id, h.rank)
            else
                Rpg.recordActivity(state, 0, 1, nil)
                Rpg.recordActivityItem(state, "habit", h.title, xpGain, targetStats, 1, h.id, h.rank)
            end
            for _, e in ipairs(evs) do table.insert(events, e) end
            return events, (prevCount >= 0)
        end
    end
    return events, false
end

function Rpg.failHabit(state, habitId)
    for _, h in ipairs(state.habits) do
        if h.id == habitId then
            local prevCount = h.todayCount or 0
            h.todayCount = prevCount - 1
            if prevCount > 0 then
                h.totalCount = math.max(0, (h.totalCount or 0) - 1)
            end
            local xpLoss = Rpg.xpForDifficulty(h.rank)
            local targetStats = Rpg.itemStats(state, h)
            local xpMap = Rpg.statXpMap(xpLoss, targetStats)
            Rpg.revokeReward(state, xpLoss, targetStats, nil, xpMap)
            if prevCount > 0 then
                -- Undoing a completed habit rep from earlier today
                Rpg.recordActivity(state, 0, -1, nil)
                Rpg.recordActivityItem(state, "habit", h.title, xpLoss, targetStats, -1, h.id, h.rank)
            else
                -- Logging a failed habit penalty (even at Today: 0)
                Rpg.recordActivityItem(state, "habit_fail", h.title, xpLoss, targetStats, 1, h.id, h.rank)
            end
            return true
        end
    end
    return false
end

Rpg.undoHabit = Rpg.failHabit

local function trimStr(s)
    return string.gsub(tostring(s or ""), "^%s*(.-)%s*$", "%1")
end

local function cleanStatSelection(state, statInput)
    local out = {}
    local seen = {}
    local src = type(statInput) == "table" and statInput or (statInput and { statInput } or {})
    for _, k in ipairs(src) do
        if Rpg.hasStat(state, k) and not seen[k] then
            seen[k] = true
            table.insert(out, k)
        end
    end
    if #out == 0 then
        table.insert(out, Rpg.firstStatKey(state))
    end
    return out
end

function Rpg.addDailyQuest(state, title, statInput, rank, daysInput)
    local clean = trimStr(title)
    if clean == "" then return false end
    local r = Rpg.DIFFICULTY_XP[rank] and rank or "C"
    local chosen = cleanStatSelection(state, statInput)
    local normDays = Rpg.normalizeDays(daysInput)
    table.insert(state.dailyQuests, {
        id = Rpg.nextId(state, "dq"),
        title = clean,
        stats = chosen,
        stat = chosen[1],
        rank = r,
        xp = Rpg.xpForDifficulty(r),
        days = (#normDays < 7) and normDays or nil,
        done = false,
    })
    return true
end

function Rpg.updateDailyQuest(state, questId, title, statInput, rank, daysInput)
    local clean = trimStr(title)
    if clean == "" then return false end
    local r = Rpg.DIFFICULTY_XP[rank] and rank or "C"
    local chosen = cleanStatSelection(state, statInput)
    local normDays = (daysInput ~= nil) and Rpg.normalizeDays(daysInput) or nil
    for _, q in ipairs(state.dailyQuests) do
        if q.id == questId then
            q.title = clean
            q.stats = chosen
            q.stat = chosen[1]
            q.rank = r
            q.xp = Rpg.xpForDifficulty(r)
            if normDays ~= nil then
                q.days = (#normDays < 7) and normDays or nil
            end
            return true
        end
    end
    return false
end

function Rpg.removeDailyQuest(state, questId)
    for i, q in ipairs(state.dailyQuests) do
        if q.id == questId then
            table.remove(state.dailyQuests, i)
            return true
        end
    end
    return false
end

function Rpg.addOneOffQuest(state, title, statInput, rank)
    local clean = trimStr(title)
    if clean == "" then return false end
    local r = Rpg.DIFFICULTY_XP[rank] and rank or "C"
    local chosen = cleanStatSelection(state, statInput)
    table.insert(state.oneOffQuests, {
        id = Rpg.nextId(state, "oq"),
        title = clean,
        stats = chosen,
        stat = chosen[1],
        rank = r,
        xp = Rpg.xpForDifficulty(r),
        done = false,
    })
    return true
end

function Rpg.updateOneOffQuest(state, questId, title, statInput, rank)
    local clean = trimStr(title)
    if clean == "" then return false end
    local r = Rpg.DIFFICULTY_XP[rank] and rank or "C"
    local chosen = cleanStatSelection(state, statInput)
    for _, q in ipairs(state.oneOffQuests) do
        if q.id == questId then
            q.title = clean
            q.stats = chosen
            q.stat = chosen[1]
            q.rank = r
            q.xp = Rpg.xpForDifficulty(r)
            return true
        end
    end
    return false
end

function Rpg.removeOneOffQuest(state, questId)
    for i, q in ipairs(state.oneOffQuests) do
        if q.id == questId then
            table.remove(state.oneOffQuests, i)
            return true
        end
    end
    return false
end

function Rpg.clearCompletedOneOffs(state)
    local kept = {}
    local removed = 0
    for _, q in ipairs(state.oneOffQuests or {}) do
        if q.done then
            removed = removed + 1
        else
            table.insert(kept, q)
        end
    end
    state.oneOffQuests = kept
    return removed
end

function Rpg.addHabit(state, title, statInput, rank)
    local clean = trimStr(title)
    if clean == "" then return false end
    local r = Rpg.DIFFICULTY_XP[rank] and rank or "E"
    local chosen = cleanStatSelection(state, statInput)
    table.insert(state.habits, {
        id = Rpg.nextId(state, "hb"),
        title = clean,
        stats = chosen,
        stat = chosen[1],
        rank = r,
        xp = Rpg.xpForDifficulty(r),
        todayCount = 0,
        totalCount = 0,
    })
    return true
end

function Rpg.updateHabit(state, habitId, title, statInput, rank)
    local clean = trimStr(title)
    if clean == "" then return false end
    local r = Rpg.DIFFICULTY_XP[rank] and rank or "E"
    local chosen = cleanStatSelection(state, statInput)
    for _, h in ipairs(state.habits) do
        if h.id == habitId then
            h.title = clean
            h.stats = chosen
            h.stat = chosen[1]
            h.rank = r
            h.xp = Rpg.xpForDifficulty(r)
            return true
        end
    end
    return false
end

function Rpg.removeHabit(state, habitId)
    for i, h in ipairs(state.habits) do
        if h.id == habitId then
            table.remove(state.habits, i)
            return true
        end
    end
    return false
end

local function moveItemToSlot(list, idField, targetId, targetSlot)
    if type(list) ~= "table" then return false end
    local dest = tonumber(targetSlot)
    if not dest then return false end
    local fromIdx = nil
    for i, item in ipairs(list) do
        if item[idField] == targetId then
            fromIdx = i
            break
        end
    end
    if not fromIdx then return false end
    if dest == fromIdx or dest == fromIdx + 1 then
        return false
    end
    local moved = table.remove(list, fromIdx)
    if dest > fromIdx then
        dest = dest - 1
    end
    dest = math.max(1, math.min(#list + 1, dest))
    table.insert(list, dest, moved)
    return true
end

function Rpg.reorderDailyQuest(state, questId, targetSlot)
    return moveItemToSlot(state.dailyQuests, "id", questId, targetSlot)
end

function Rpg.reorderOneOffQuest(state, questId, targetSlot)
    return moveItemToSlot(state.oneOffQuests, "id", questId, targetSlot)
end

function Rpg.reorderHabit(state, habitId, targetSlot)
    return moveItemToSlot(state.habits, "id", habitId, targetSlot)
end

function Rpg.reorderStat(state, statKey, targetSlot)
    return moveItemToSlot(state.statDefs, "key", statKey, targetSlot)
end

function Rpg.addStat(state, rawKey, rawName)
    local name = trimStr(rawName)
    if name == "" then return false, "Enter a stat name first." end
    local key = Rpg.sanitizeStatKey(rawKey, name)
    if key == "" then return false, "Code must contain letters or digits." end
    if Rpg.hasStat(state, key) then
        return false, "Stat [" .. key .. "] already exists."
    end
    table.insert(state.statDefs, { key = key, name = name })
    state.stats[key] = 1
    state.statProgress[key] = 0
    if state.weekBaseline and state.weekBaseline.stats then
        state.weekBaseline.stats[key] = 1
        state.weekBaseline.statProgress[key] = 0
    end
    return true, "Added " .. key .. " — " .. name
end

function Rpg.updateStat(state, oldKey, newRawKey, newRawName)
    local name = trimStr(newRawName)
    if name == "" then return false, "Stat name cannot be empty." end
    local newKey = Rpg.sanitizeStatKey(newRawKey, name)
    if newKey == "" then return false, "Code must contain letters or digits." end

    local targetIdx = nil
    for i, sd in ipairs(state.statDefs) do
        if sd.key == oldKey then
            targetIdx = i
        elseif sd.key == newKey then
            return false, "Stat [" .. newKey .. "] already exists."
        end
    end
    if not targetIdx then return false, "Stat not found." end

    state.statDefs[targetIdx].key = newKey
    state.statDefs[targetIdx].name = name

    if newKey ~= oldKey then
        state.stats[newKey] = state.stats[oldKey] or 1
        state.statProgress[newKey] = state.statProgress[oldKey] or 0
        state.stats[oldKey] = nil
        state.statProgress[oldKey] = nil
        if state.weekBaseline and state.weekBaseline.stats then
            state.weekBaseline.stats[newKey] = state.weekBaseline.stats[oldKey] or 1
            state.weekBaseline.statProgress[newKey] = state.weekBaseline.statProgress[oldKey] or 0
            state.weekBaseline.stats[oldKey] = nil
            state.weekBaseline.statProgress[oldKey] = nil
        end
        for _, list in ipairs({ state.dailyQuests, state.oneOffQuests, state.habits }) do
            for _, item in ipairs(list or {}) do
                local rawStats = (type(item.stats) == "table" and #item.stats > 0) and item.stats or (item.stat and { item.stat } or {})
                local updated = {}
                local seen = {}
                for _, k in ipairs(rawStats) do
                    local nk = (k == oldKey) and newKey or k
                    if Rpg.hasStat(state, nk) and not seen[nk] then
                        seen[nk] = true
                        table.insert(updated, nk)
                    end
                end
                if #updated == 0 then table.insert(updated, newKey) end
                item.stats = updated
                item.stat = updated[1]
            end
        end
        for _, entry in pairs(state.activityLog or {}) do
            if type(entry) == "table" and type(entry.stats) == "table" and entry.stats[oldKey] then
                entry.stats[newKey] = (entry.stats[newKey] or 0) + entry.stats[oldKey]
                entry.stats[oldKey] = nil
            end
        end
    end
    return true, "Updated " .. newKey .. " — " .. name
end

function Rpg.removeStat(state, key)
    if #state.statDefs <= 1 then
        return false, "Must keep at least 1 stat."
    end
    local removed = false
    for i, sd in ipairs(state.statDefs) do
        if sd.key == key then
            table.remove(state.statDefs, i)
            removed = true
            break
        end
    end
    if not removed then return false, "Stat not found." end

    state.stats[key] = nil
    state.statProgress[key] = nil
    local fallback = Rpg.firstStatKey(state)
    for _, list in ipairs({ state.dailyQuests, state.oneOffQuests, state.habits }) do
        for _, item in ipairs(list or {}) do
            local kept = {}
            for _, k in ipairs(item.stats or { item.stat }) do
                if k ~= key and Rpg.hasStat(state, k) then
                    table.insert(kept, k)
                end
            end
            if #kept == 0 then table.insert(kept, fallback) end
            item.stats = kept
            item.stat = kept[1]
        end
    end
    return true, "Removed [" .. key .. "]"
end

function Rpg.resetDefaultStats(state)
    local defaults = Rpg.defaultStatDefs()
    local oldStats = state.stats or {}
    local oldProg = state.statProgress or {}
    state.statDefs = defaults
    state.stats = {}
    state.statProgress = {}
    for _, sd in ipairs(defaults) do
        state.stats[sd.key] = oldStats[sd.key] or 1
        state.statProgress[sd.key] = oldProg[sd.key] or 0
    end
    local fallback = Rpg.firstStatKey(state)
    for _, list in ipairs({ state.dailyQuests, state.oneOffQuests, state.habits }) do
        for _, item in ipairs(list or {}) do
            local kept = {}
            for _, k in ipairs(item.stats or { item.stat }) do
                if Rpg.hasStat(state, k) then
                    table.insert(kept, k)
                end
            end
            if #kept == 0 then table.insert(kept, fallback) end
            item.stats = kept
            item.stat = kept[1]
        end
    end
    Rpg.snapshotWeekBaseline(state)
    return true, "Restored default stats"
end

-- Reset Level, XP, Stats, and today's checks while keeping custom stats, quests, habits, & settings.
function Rpg.resetProgress(state)
    state.level = 1
    state.xp = 0
    state.totalXp = 0
    state.todayXp = 0
    state.activityLog = {}
    state.fatigued = false
    state.dailyBonusClaimed = false
    state.dailyBonusStat = nil
    for _, sd in ipairs(Rpg.getStatDefs(state)) do
        state.stats[sd.key] = 1
        state.statProgress[sd.key] = 0
    end
    for _, q in ipairs(state.dailyQuests or {}) do
        q.done = false
        q.claimedToday = false
        q.awardedXp = nil
        q.awardedStat = nil
        q.awardedStats = nil
        q.awardedStatXp = nil
        q.awardedStatXpMap = nil
    end
    Rpg.clearCompletedOneOffs(state)
    for _, h in ipairs(state.habits or {}) do
        h.todayCount = 0
        h.totalCount = 0
    end
    Rpg.snapshotWeekBaseline(state)
    return true
end

-- Check if calendar date rolled over -> reset Daily Quests, daily habit counters,
-- archive completed One-Off Quests, update weekly baseline if new week, and apply optional Fatigue.
function Rpg.checkDailyReset(state)
    local today = Rpg.todayStr()
    if state.lastResetDate == today then
        return false, {}
    end

    local events = {}
    local penaltyOn = (state.penaltyEnabled ~= false)

    local prevWd = Rpg.weekdayForDateStr(state.lastResetDate)
    local done, total = Rpg.dailyProgress(state, prevWd)
    if total > 0 and done < total and not state.dailyBonusClaimed then
        if penaltyOn then
            state.fatigued = true
            table.insert(events, {
                kind = "fatigued",
                title = "[ STATUS: FATIGUED ]",
                subtitle = "Daily Quests missed yesterday. Complete today's set to recover.",
            })
        end
    end

    for _, q in ipairs(state.dailyQuests) do
        q.done = false
        q.claimedToday = false
        q.awardedXp = nil
        q.awardedStat = nil
        q.awardedStats = nil
        q.awardedStatXp = nil
        q.awardedStatXpMap = nil
    end
    Rpg.clearCompletedOneOffs(state)
    for _, h in ipairs(state.habits) do
        h.todayCount = 0
    end
    state.todayXp = 0
    state.dailyBonusClaimed = false
    state.dailyBonusStat = nil
    state.lastResetDate = today

    if state.weekStart ~= Rpg.weekStr() then
        Rpg.snapshotWeekBaseline(state)
    end

    return true, events
end

return Rpg
