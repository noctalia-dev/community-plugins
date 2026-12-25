--!nonstrict
-- Shared state, atomic JSON persistence, midnight splitting, and duration formatters
-- for the Noctalia v5 daybar plugin.

local M = {}

M.MAX_ACTIVITIES = 8
M.DEFAULT_ACTIVITIES = { "anki", "reading", "listening", "passive listening" }
M.STATE_KEY = "daybar_snapshot"

local broadcastSeq = 0

local function trim(s)
    if type(s) ~= "string" then
        return ""
    end
    return (s:gsub("^%s+", ""):gsub("%s+$", ""))
end

function M.dayKey(ts)
    return os.date("%Y-%m-%d", ts or os.time())
end

function M.nextMidnightTs(ts)
    local t = os.date("*t", ts)
    return os.time({
        year = t.year,
        month = t.month,
        day = t.day + 1,
        hour = 0,
        min = 0,
        sec = 0,
        isdst = t.isdst,
    })
end

-- Iterates [startTs, endTs) split at local midnight boundaries.
local function forEachDaySegment(startTs, endTs, fn)
    local cur = math.floor(startTs)
    local finish = math.floor(endTs)
    while cur < finish do
        local day = M.dayKey(cur)
        local boundary = M.nextMidnightTs(cur)
        if boundary <= cur then
            boundary = cur + 86400
        end
        local segEnd = math.min(finish, boundary)
        local delta = segEnd - cur
        if delta > 0 then
            fn(day, delta)
        end
        cur = segEnd
    end
end

function M.formatClock(seconds)
    local s = math.max(0, math.floor(tonumber(seconds) or 0))
    local h = math.floor(s / 3600)
    local m = math.floor((s % 3600) / 60)
    local r = s % 60
    return string.format("%02d:%02d:%02d", h, m, r)
end

function M.formatHuman(seconds)
    local s = math.max(0, math.floor(tonumber(seconds) or 0))
    if s == 0 then
        return "0s"
    end
    local h = math.floor(s / 3600)
    local m = math.floor((s % 3600) / 60)
    local r = s % 60
    if h > 0 then
        if r > 0 then
            return string.format("%dhr %dm %ds", h, m, r)
        elseif m > 0 then
            return string.format("%dhr %dm", h, m)
        else
            return string.format("%dhr", h)
        end
    elseif m > 0 then
        if r > 0 then
            return string.format("%dm %ds", m, r)
        else
            return string.format("%dm", m)
        end
    else
        return string.format("%ds", r)
    end
end

function M.defaultData()
    local activities = {}
    for _, name in ipairs(M.DEFAULT_ACTIVITIES) do
        table.insert(activities, name)
    end
    return {
        activities = activities,
        selected_activity = activities[1],
        active_session = nil,
        daily_logs = {},
    }
end

local function normalizeData(raw)
    local data = M.defaultData()
    if type(raw) ~= "table" then
        return data
    end

    if type(raw.activities) == "table" then
        local cleaned = {}
        local seen = {}
        for _, item in ipairs(raw.activities) do
            if #cleaned >= M.MAX_ACTIVITIES then
                break
            end
            local name = trim(item)
            local key = name:lower()
            if name ~= "" and not seen[key] then
                seen[key] = true
                table.insert(cleaned, name)
            end
        end
        data.activities = cleaned
    end

    if type(raw.daily_logs) == "table" then
        data.daily_logs = {}
        for day, entries in pairs(raw.daily_logs) do
            if type(day) == "string" and type(entries) == "table" then
                data.daily_logs[day] = {}
                for act, sec in pairs(entries) do
                    local n = tonumber(sec)
                    if type(act) == "string" and n and n > 0 then
                        data.daily_logs[day][act] = math.floor(n)
                    end
                end
            end
        end
    end

    if type(raw.active_session) == "table" then
        local s = raw.active_session
        local act = trim(s.activity)
        local state = s.state
        if act ~= "" and (state == "running" or state == "paused") then
            data.active_session = {
                activity = act,
                state = state,
                started_at = (state == "running") and (math.floor(tonumber(s.started_at) or os.time())) or nil,
                accumulated_sec = math.max(0, math.floor(tonumber(s.accumulated_sec) or 0)),
            }
        else
            data.active_session = nil
        end
    else
        data.active_session = nil
    end

    local selected = trim(raw.selected_activity)
    if selected ~= "" then
        data.selected_activity = selected
    elseif data.active_session then
        data.selected_activity = data.active_session.activity
    elseif #data.activities > 0 then
        data.selected_activity = data.activities[1]
    else
        data.selected_activity = ""
    end

    return data
end

function M.dataPath()
    return noctalia.pluginDataDir() .. "/data.json"
end

function M.load()
    local path = M.dataPath()
    if not noctalia.fileExists(path) then
        return M.defaultData()
    end
    local content = noctalia.readFile(path)
    if not content or content == "" then
        return M.defaultData()
    end
    local decoded = noctalia.json.decode(content)
    return normalizeData(decoded)
end

function M.save(data)
    local path = M.dataPath()
    local tmp = path .. ".tmp"
    local encoded, err = noctalia.json.encode(data, true)
    if not encoded then
        return false, err or "encode failed"
    end
    local ok, werr = noctalia.writeFile(tmp, encoded)
    if not ok then
        return false, werr or "write failed"
    end
    local rok, rerr = noctalia.renameFile(tmp, path)
    if not rok then
        noctalia.writeFile(path, encoded)
        noctalia.removeFile(tmp)
        return true, rerr
    end
    return true
end

function M.broadcast()
    broadcastSeq = broadcastSeq + 1
    if type(noctalia) == "table" and type(noctalia.state) == "table" and type(noctalia.state.set) == "function" then
        noctalia.state.set(M.STATE_KEY, tostring(os.time()) .. ":" .. tostring(broadcastSeq))
    end
end

-- Single mutation seam: loads fresh data, runs mutator(data, now), atomically saves,
-- and broadcasts state changes to all plugin entries (widget + panel).
function M.apply(mutator, now)
    local ts = math.floor(now or os.time())
    local data = M.load()
    local ok, err = mutator(data, ts)
    if not ok then
        return false, err, data
    end
    local saved, saveErr = M.save(data)
    if not saved then
        return false, saveErr or "save failed", data
    end
    M.broadcast()
    return true, nil, data
end

-- Splits [startTs, endTs) across local midnight boundaries and adds seconds to daily_logs.
function M.commitInterval(data, activity, startTs, endTs)
    if not activity or activity == "" or not startTs or not endTs then
        return 0
    end
    local totalAdded = 0
    forEachDaySegment(startTs, endTs, function(day, delta)
        if type(data.daily_logs[day]) ~= "table" then
            data.daily_logs[day] = {}
        end
        data.daily_logs[day][activity] = (data.daily_logs[day][activity] or 0) + delta
        totalAdded = totalAdded + delta
    end)
    return totalAdded
end

-- Returns activity -> total seconds for `now`'s local day,
-- including any live uncommitted segment of the currently running session.
function M.todayTotals(data, now)
    local ts = math.floor(now or os.time())
    local today = M.dayKey(ts)
    local totals = {}

    local log = data.daily_logs[today]
    if type(log) == "table" then
        for act, sec in pairs(log) do
            if sec and sec > 0 then
                totals[act] = sec
            end
        end
    end

    local s = data.active_session
    if s and s.state == "running" and s.started_at and ts > s.started_at then
        forEachDaySegment(s.started_at, ts, function(day, delta)
            if day == today then
                totals[s.activity] = (totals[s.activity] or 0) + delta
            end
        end)
    end

    return totals
end

function M.sessionElapsed(data, now)
    local s = data.active_session
    if not s then
        return 0
    end
    local base = math.max(0, math.floor(s.accumulated_sec or 0))
    if s.state == "running" and s.started_at then
        local ts = math.floor(now or os.time())
        return base + math.max(0, ts - math.floor(s.started_at))
    end
    return base
end

function M.sessionState(data)
    if data.active_session then
        return data.active_session.state
    end
    return "idle"
end

function M.stop(data, now)
    local ts = math.floor(now or os.time())
    local s = data.active_session
    if not s then
        return false
    end
    if s.state == "running" and s.started_at then
        M.commitInterval(data, s.activity, s.started_at, ts)
    end
    data.selected_activity = s.activity
    data.active_session = nil
    return true
end

function M.pause(data, now)
    local ts = math.floor(now or os.time())
    local s = data.active_session
    if not s or s.state ~= "running" then
        return false
    end
    local delta = 0
    if s.started_at then
        delta = M.commitInterval(data, s.activity, s.started_at, ts)
    end
    s.accumulated_sec = math.max(0, (s.accumulated_sec or 0) + delta)
    s.started_at = nil
    s.state = "paused"
    return true
end

function M.start(data, activityName, now)
    local ts = math.floor(now or os.time())
    local target = trim(activityName or data.selected_activity)
    if target == "" and #data.activities > 0 then
        target = data.activities[1]
    end
    if target == "" then
        return false, "Select or add an activity first"
    end

    local s = data.active_session
    if s and s.activity == target then
        if s.state == "running" then
            return false
        end
        if s.state == "paused" then
            s.state = "running"
            s.started_at = ts
            data.selected_activity = target
            return true
        end
    end

    if s then
        M.stop(data, ts)
    end

    data.selected_activity = target
    data.active_session = {
        activity = target,
        state = "running",
        started_at = ts,
        accumulated_sec = 0,
    }
    return true
end

function M.selectOrSwitch(data, activityName, now)
    local ts = math.floor(now or os.time())
    local target = trim(activityName)
    if target == "" then
        return false
    end
    local s = data.active_session
    if s and s.activity ~= target then
        M.stop(data, ts)
        data.selected_activity = target
        return true
    end
    if data.selected_activity == target then
        return false
    end
    data.selected_activity = target
    return true
end

-- Parses manual duration input into seconds.
-- Supports: "45" (minutes), "45m", "2h", "2hr", "1h 30m", "1h30m", "1:30" (H:MM), "90s".
function M.parseDuration(raw)
    local s = trim(raw):lower()
    if s == "" then
        return nil, "Enter a duration (e.g. 45, 45m, 1h 30m, 1:30)"
    end
    if s:sub(1, 1) == "-" then
        return nil, "Duration must be positive"
    end

    -- Plain number defaults to minutes.
    local plainNum = s:match("^(%d+)$")
    if plainNum then
        local secs = tonumber(plainNum) * 60
        if secs <= 0 then
            return nil, "Duration must be greater than 0"
        end
        return secs
    end

    -- H:MM format (e.g. "1:30" -> 1h 30m).
    local hh, mm = s:match("^(%d+):(%d+)$")
    if hh and mm then
        local secs = tonumber(hh) * 3600 + tonumber(mm) * 60
        if secs <= 0 then
            return nil, "Duration must be greater than 0"
        end
        return secs
    end

    -- Unit tokens: h/hr/hrs/hour/hours, m/min/mins/minute/minutes, s/sec/secs/second/seconds.
    local total = 0
    local matchedAny = false
    local pos = 1
    while pos <= #s do
        local wsEnd = s:match("^%s*()", pos)
        pos = wsEnd
        if pos > #s then
            break
        end
        local numStr, unit, nextPos = s:match("^(%d+)%s*([a-z]+)()", pos)
        if not numStr then
            return nil, "Invalid format (e.g. 45, 45m, 1h 30m, 1:30)"
        end
        local n = tonumber(numStr)
        if unit == "h" or unit == "hr" or unit == "hrs" or unit == "hour" or unit == "hours" then
            total = total + n * 3600
        elseif unit == "m" or unit == "min" or unit == "mins" or unit == "minute" or unit == "minutes" then
            total = total + n * 60
        elseif unit == "s" or unit == "sec" or unit == "secs" or unit == "second" or unit == "seconds" then
            total = total + n
        else
            return nil, "Unknown unit '" .. unit .. "' (use h, m, or s)"
        end
        matchedAny = true
        pos = nextPos
    end

    if not matchedAny or total <= 0 then
        return nil, "Duration must be greater than 0"
    end
    return total
end

function M.addTime(data, activityName, rawDuration, now)
    local target = trim(activityName or data.selected_activity)
    if target == "" then
        return false, "Select an activity first"
    end
    local secs, err = M.parseDuration(rawDuration)
    if not secs then
        return false, err
    end
    local ts = math.floor(now or os.time())
    local day = M.dayKey(ts)
    if type(data.daily_logs[day]) ~= "table" then
        data.daily_logs[day] = {}
    end
    data.daily_logs[day][target] = (data.daily_logs[day][target] or 0) + secs
    return true
end

function M.addActivity(data, rawName)
    local name = trim(rawName)
    if name == "" then
        return false, "Activity name cannot be empty"
    end
    if #data.activities >= M.MAX_ACTIVITIES then
        return false, "Maximum of " .. tostring(M.MAX_ACTIVITIES) .. " activities reached"
    end
    local lower = name:lower()
    for _, existing in ipairs(data.activities) do
        if existing:lower() == lower then
            return false, "Activity already exists"
        end
    end
    table.insert(data.activities, name)
    if not data.selected_activity or data.selected_activity == "" then
        data.selected_activity = name
    end
    return true
end

function M.removeActivity(data, rawName, now)
    local target = trim(rawName)
    local idx = nil
    for i, existing in ipairs(data.activities) do
        if existing == target then
            idx = i
            break
        end
    end
    if not idx then
        return false, "Activity not found"
    end
    if data.active_session and data.active_session.activity == target then
        M.stop(data, now)
    end
    table.remove(data.activities, idx)
    if data.selected_activity == target then
        data.selected_activity = data.activities[1] or ""
    end
    return true
end

local function safeColor(role, fallback)
    if type(noctalia) == "table" and type(noctalia.getColor) == "function" then
        local c = noctalia.getColor(role)
        if type(c) == "string" and c:match("^#%x%x%x%x%x%x$") then
            return c
        end
    end
    return fallback
end

function M.palette()
    local primary = safeColor("primary", "#7aa2f7")
    local surface = safeColor("surface", "#1e1e2e")
    local surfaceVar = safeColor("surface_container", "#313244")
    local onSurface = safeColor("on_surface", "#cdd6f4")
    local isDark = true
    if type(noctalia) == "table" and type(noctalia.isDarkMode) == "function" then
        isDark = noctalia.isDarkMode()
    end

    local colors
    if isDark then
        colors = {
            primary,
            "#73daca", -- teal
            "#e0af68", -- amber
            "#f7768e", -- rose
            "#9ece6a", -- green
            "#bb9af7", -- lavender
            "#7dcfff", -- sky
            "#ff9e64", -- peach
        }
    else
        colors = {
            primary,
            "#179299", -- teal
            "#df8e1d", -- amber
            "#d20f39", -- rose
            "#40a02b", -- green
            "#8839ef", -- violet
            "#04a5e5", -- sky
            "#fe640b", -- orange
        }
    end

    return colors, surface, surfaceVar, onSurface
end

-- Returns ordered slice records for today (activities list order first, then logged-only activities).
function M.buildSlices(data, now)
    local totals = M.todayTotals(data, now)
    local colors = M.palette()
    local slices = {}
    local seen = {}
    local grandTotal = 0

    for idx, act in ipairs(data.activities) do
        local sec = totals[act] or 0
        seen[act] = true
        if sec > 0 then
            grandTotal = grandTotal + sec
            table.insert(slices, {
                name = act,
                seconds = sec,
                color = colors[((idx - 1) % #colors) + 1],
            })
        end
    end

    local extras = {}
    for act, sec in pairs(totals) do
        if not seen[act] and sec > 0 then
            table.insert(extras, act)
        end
    end
    table.sort(extras)

    for j, act in ipairs(extras) do
        local sec = totals[act] or 0
        grandTotal = grandTotal + sec
        table.insert(slices, {
            name = act,
            seconds = sec,
            color = colors[((#data.activities + j - 1) % #colors) + 1],
        })
    end

    for _, slice in ipairs(slices) do
        slice.ratio = (grandTotal > 0) and (slice.seconds / grandTotal) or 0
    end

    return slices, grandTotal
end

function M.colorForActivity(data, name)
    local colors = M.palette()
    for idx, act in ipairs(data.activities) do
        if act == name then
            return colors[((idx - 1) % #colors) + 1]
        end
    end
    return colors[1]
end

return M
