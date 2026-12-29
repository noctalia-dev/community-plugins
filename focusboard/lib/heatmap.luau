--!nonstrict
-- GitHub-style consistency heatmap data builder and streak metrics.

local Model = require("./model.luau")

local Heatmap = {}

function Heatmap.dayEntries(state, dateKey)
    local bucket = state.activity and state.activity[dateKey]
    if not bucket or type(bucket.entries) ~= "table" then
        return {}, 0
    end
    local out = {}
    local score = 0
    for _, e in ipairs(bucket.entries) do
        out[#out + 1] = e
        score += (tonumber(e.weight) or 1)
    end
    table.sort(out, function(a, b)
        return (a.at or 0) > (b.at or 0)
    end)
    return out, score
end

function Heatmap.scoreToLevel(score)
    if score <= 0 then
        return 0
    elseif score <= 2 then
        return 1
    elseif score <= 4 then
        return 2
    elseif score <= 7 then
        return 3
    else
        return 4
    end
end

-- Native Noctalia semantic ramp (level 0..4)
Heatmap.LEVEL_FILLS = {
    "on_surface/0.07",
    "primary/0.28",
    "primary/0.48",
    "primary/0.72",
    "primary",
}

-- Fast O(streak) current streak calculation without copying/sorting entries or building the full grid.
function Heatmap.currentStreak(state)
    local act = state and state.activity
    if type(act) ~= "table" then
        return 0
    end
    local todayNoon = Model.noonForTimestamp()
    local streak = 0
    for offset = 0, 364 do
        local key = os.date("%Y-%m-%d", todayNoon - (offset * 86400))
        local bucket = act[key]
        local active = type(bucket) == "table" and type(bucket.entries) == "table" and #bucket.entries > 0
        if active then
            streak += 1
        elseif offset > 0 then
            break
        end
    end
    return streak
end

function Heatmap.build(state, numWeeks)
    local weeksCount = numWeeks or 30
    local act = (state and type(state.activity) == "table") and state.activity or {}
    local todayNoon = Model.noonForTimestamp()
    local todayKey = os.date("%Y-%m-%d", todayNoon)
    local nowT = os.date("*t", todayNoon)
    local monOffset = (nowT.wday + 5) % 7 -- Mon=0 .. Sun=6
    local thisWeekMon = todayNoon - (monOffset * 86400)
    local startMon = thisWeekMon - ((weeksCount - 1) * 7 * 86400)
    local sevenDaysCutoff = todayNoon - (6 * 86400)

    local weeks = {}
    local activeDays = 0
    local weekActions = 0
    local totalActions = 0
    local prevMonth = nil

    for w = 0, weeksCount - 1 do
        local colDays = {}
        local monthLabel = ""
        for d = 0, 6 do
            local ts = startMon + ((w * 7 + d) * 86400)
            local key = os.date("%Y-%m-%d", ts)
            local isFuture = ts > todayNoon
            local isToday = key == todayKey
            local count = 0
            local score = 0
            local level = -1
            if not isFuture then
                local bucket = act[key]
                local entries = (type(bucket) == "table" and type(bucket.entries) == "table") and bucket.entries or nil
                if entries and #entries > 0 then
                    count = #entries
                    for i = 1, count do
                        score += (tonumber(entries[i].weight) or 1)
                    end
                    activeDays += 1
                    totalActions += count
                    if ts >= sevenDaysCutoff then
                        weekActions += count
                    end
                end
                level = Heatmap.scoreToLevel(score)
            end

            if d == 0 then
                local m = os.date("%b", ts)
                if m ~= prevMonth then
                    monthLabel = m
                    prevMonth = m
                end
            end

            local tooltip
            if isFuture then
                tooltip = os.date("%b %d, %Y", ts)
            elseif count == 0 then
                tooltip = string.format("%s · No activity", os.date("%a, %b %d", ts))
            else
                local word = (count == 1) and "action" or "actions"
                tooltip = string.format("%s · %d %s", os.date("%a, %b %d", ts), count, word)
            end

            colDays[#colDays + 1] = {
                dateKey = key,
                isFuture = isFuture,
                isToday = isToday,
                count = count,
                score = score,
                level = level,
                tooltip = tooltip,
            }
        end
        weeks[#weeks + 1] = {
            monthLabel = monthLabel,
            days = colDays,
        }
    end

    -- Overall current streak and best streak across the last 365 days in a single pass
    local currentStreak = Heatmap.currentStreak(state)
    local bestStreak = currentStreak
    if next(act) ~= nil then
        local run = 0
        for offset = 364, 0, -1 do
            local key = os.date("%Y-%m-%d", todayNoon - (offset * 86400))
            local bucket = act[key]
            if type(bucket) == "table" and type(bucket.entries) == "table" and #bucket.entries > 0 then
                run += 1
                if run > bestStreak then
                    bestStreak = run
                end
            else
                run = 0
            end
        end
    end

    return {
        weeks = weeks,
        activeDays = activeDays,
        weekActions = weekActions,
        totalActions = totalActions,
        currentStreak = currentStreak,
        bestStreak = bestStreak,
        todayKey = todayKey,
    }
end

return Heatmap
