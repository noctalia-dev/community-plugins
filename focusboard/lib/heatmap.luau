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

function Heatmap.build(state, numWeeks)
    local weeksCount = numWeeks or 30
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
            local entries, score = {}, 0
            local level = -1
            if not isFuture then
                entries, score = Heatmap.dayEntries(state, key)
                level = Heatmap.scoreToLevel(score)
                if #entries > 0 then
                    activeDays += 1
                    totalActions += #entries
                    if ts >= sevenDaysCutoff then
                        weekActions += #entries
                    end
                end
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
            elseif #entries == 0 then
                tooltip = string.format("%s · No activity", os.date("%a, %b %d", ts))
            else
                local word = (#entries == 1) and "action" or "actions"
                tooltip = string.format("%s · %d %s", os.date("%a, %b %d", ts), #entries, word)
            end

            colDays[#colDays + 1] = {
                dateKey = key,
                isFuture = isFuture,
                isToday = isToday,
                count = #entries,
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

    -- Overall current streak and best streak across the last 365 days
    local currentStreak = 0
    local bestStreak = 0
    local run = 0
    local streakOpen = true

    for offset = 0, 364 do
        local ts = todayNoon - (offset * 86400)
        local key = os.date("%Y-%m-%d", ts)
        local entries = Heatmap.dayEntries(state, key)
        local active = #entries > 0
        if offset == 0 then
            if active then
                currentStreak = 1
            end
        elseif streakOpen then
            if active then
                currentStreak += 1
            else
                streakOpen = false
            end
        end
    end

    -- Compute best streak forward across 365 days
    for offset = 364, 0, -1 do
        local ts = todayNoon - (offset * 86400)
        local key = os.date("%Y-%m-%d", ts)
        local entries = Heatmap.dayEntries(state, key)
        if #entries > 0 then
            run += 1
            if run > bestStreak then
                bestStreak = run
            end
        else
            run = 0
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
