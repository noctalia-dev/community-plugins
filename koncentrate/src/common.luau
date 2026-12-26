--!nonstrict
-- Shared constants, color helpers, time/deadline formatters, and task-tree utilities
-- for Koncentrate (1:1 port of the KDE Plasma 6 Koncentrate widget).

local M = {}

M.PLUGIN_ID = "ram-gold/koncentrate"
M.PANEL_ID = "ram-gold/koncentrate:panel"

M.STATE_TIMER = "koncentrate.timer"
M.STATE_TASKS = "koncentrate.tasks"
M.STATE_CMD = "koncentrate.cmd"
M.STATE_PANEL_INTENT = "koncentrate.panel_intent"
M.STATE_PANEL_OPEN = "koncentrate.panel_open"

-- Exact 12 color tags from Plasma Koncentrate (Default + 11 palette colors).
M.COLORS = {
    { id = "",       labelKey = "colors.default", hex = ""        },
    { id = "red",    labelKey = "colors.red",     hex = "#ff6b6b" },
    { id = "green",  labelKey = "colors.green",   hex = "#51cf66" },
    { id = "blue",   labelKey = "colors.blue",    hex = "#339af0" },
    { id = "yellow", labelKey = "colors.yellow",  hex = "#fcc419" },
    { id = "purple", labelKey = "colors.purple",  hex = "#ae3ec9" },
    { id = "orange", labelKey = "colors.orange",  hex = "#f76707" },
    { id = "teal",   labelKey = "colors.teal",    hex = "#08979c" },
    { id = "pink",   labelKey = "colors.pink",    hex = "#d6336c" },
    { id = "indigo", labelKey = "colors.indigo",  hex = "#4263eb" },
    { id = "brown",  labelKey = "colors.brown",   hex = "#8d6e63" },
    { id = "gray",   labelKey = "colors.gray",    hex = "#495057" },
}

local COLOR_HEX_BY_ID = {}
for _, entry in ipairs(M.COLORS) do
    if entry.id ~= "" then
        COLOR_HEX_BY_ID[entry.id] = entry.hex
    end
end

function M.resolveColorHex(raw: string?): string
    if type(raw) ~= "string" or raw == "" then
        return ""
    end
    if COLOR_HEX_BY_ID[raw] then
        return COLOR_HEX_BY_ID[raw]
    end
    if string.sub(raw, 1, 1) == "#" then
        if #raw == 9 then
            return "#" .. string.sub(raw, 4, 9)
        elseif #raw == 7 then
            return raw
        end
    end
    return ""
end

function M.colorIdFromHex(raw: string?): string
    local hex = string.lower(M.resolveColorHex(raw))
    if hex == "" then
        return ""
    end
    for _, entry in ipairs(M.COLORS) do
        if entry.hex ~= "" and string.lower(entry.hex) == hex then
            return entry.id
        end
    end
    return ""
end

function M.isBreak(stateVal: number): boolean
    return (stateVal % 2) == 0
end

function M.isLongBreak(stateVal: number, numberOfSessions: number): boolean
    return stateVal == (numberOfSessions * 2)
end

function M.phaseColors(stateVal: number, numberOfSessions: number): (string, string)
    if M.isLongBreak(stateVal, numberOfSessions) then
        return "secondary", "on_secondary"
    elseif M.isBreak(stateVal) then
        return "primary", "on_primary"
    else
        return "error", "on_error"
    end
end

function M.phaseStatusKey(stateVal: number, numberOfSessions: number): string
    if M.isLongBreak(stateVal, numberOfSessions) then
        return "timer.resting"
    elseif M.isBreak(stateVal) then
        return "timer.break"
    else
        return "timer.focusing"
    end
end

function M.formatTime(totalSeconds: number): string
    local secs = math.max(0, math.floor(totalSeconds or 0))
    local hours = math.floor(secs / 3600)
    local minutes = math.floor((secs % 3600) / 60)
    local seconds = secs % 60
    local base = string.format("%02d:%02d", minutes, seconds)
    if hours > 0 then
        return tostring(hours) .. ":" .. base
    end
    return base
end

-- Overlay each UTF-8 character with U+0336 (combining long stroke overlay)
-- because ui.label has no strikethrough prop.
function M.strike(text: string): string
    if type(text) ~= "string" or text == "" then
        return ""
    end
    if utf8.len(text) == nil then
        return text
    end
    local out = {}
    for _, code in utf8.codes(text) do
        table.insert(out, utf8.char(code))
        table.insert(out, "\u{0336}")
    end
    return table.concat(out)
end

function M.getTaskStats(taskTree: any): (number, number)
    if type(taskTree) ~= "table" then
        return 0, 0
    end
    local done = 0
    local total = 0
    for _, item in ipairs(taskTree) do
        if item.type == "task" then
            total += 1
            if item.done then
                done += 1
            end
        elseif item.type == "group" and type(item.children) == "table" then
            for _, child in ipairs(item.children) do
                total += 1
                if child.done then
                    done += 1
                end
            end
        end
    end
    return done, total
end

function M.getGroupStats(group: any): (number, number)
    if type(group) ~= "table" or group.type ~= "group" or type(group.children) ~= "table" then
        return 0, 0
    end
    local done = 0
    local total = #group.children
    for _, child in ipairs(group.children) do
        if child.done then
            done += 1
        end
    end
    return done, total
end

-- ── Date & Calendar Helpers (date-only: YYYY-MM-DD, compatible with legacy MM/DD) ──

M.MONTH_SHORT = { "Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec" }
M.MONTH_FULL = {
    "January", "February", "March", "April", "May", "June",
    "July", "August", "September", "October", "November", "December",
}
M.WEEKDAY_SHORT = { "Su", "Mo", "Tu", "We", "Th", "Fr", "Sa" }
M.DAY_NAMES = { "Sun", "Mon", "Tue", "Wed", "Thu", "Fri", "Sat" }

function M.todayYMD(): (number, number, number)
    local now = os.date("*t")
    return now.year, now.month, now.day
end

function M.daysInMonth(year: number, month: number): number
    local t = os.time({ year = year, month = month + 1, day = 0, hour = 12 })
    local d = os.date("*t", t)
    return d and d.day or 31
end

-- Returns 1-based weekday (1 = Sunday, ..., 7 = Saturday) for the 1st of (year, month)
function M.firstWeekdayOfMonth(year: number, month: number): number
    local t = os.time({ year = year, month = month, day = 1, hour = 12 })
    local d = os.date("*t", t)
    return d and d.wday or 1
end

function M.formatYMD(year: number, month: number, day: number): string
    return string.format("%04d-%02d-%02d", year, month, day)
end

-- Shift today by `deltaDays` (or `deltaMonths` clamped to month length) -> "YYYY-MM-DD"
function M.addDaysFromToday(deltaDays: number): string
    local y, m, d = M.todayYMD()
    local t = os.time({ year = y, month = m, day = d + deltaDays, hour = 12 })
    local dt = os.date("*t", t)
    return M.formatYMD(dt.year, dt.month, dt.day)
end

function M.addMonthsFromToday(deltaMonths: number): string
    local y, m, d = M.todayYMD()
    local totalMonths = (y * 12 + (m - 1)) + deltaMonths
    local ny = math.floor(totalMonths / 12)
    local nm = (totalMonths % 12) + 1
    local nd = math.min(d, M.daysInMonth(ny, nm))
    return M.formatYMD(ny, nm, nd)
end

-- Parse "YYYY-MM-DD" or legacy "MM/DD" / "MM/DD HH:MM" -> { year, month, day } or nil
function M.parseDeadlineDate(deadline: string?): { year: number, month: number, day: number }?
    if type(deadline) ~= "string" or deadline == "" then
        return nil
    end
    local yStr, mStr, dStr = string.match(deadline, "^(%d%d%d%d)%-(%d%d)%-(%d%d)")
    if yStr then
        return {
            year = tonumber(yStr) or 0,
            month = tonumber(mStr) or 0,
            day = tonumber(dStr) or 0,
        }
    end
    local lmStr, ldStr = string.match(deadline, "^(%d+)/(%d+)")
    if lmStr then
        local ty, tm, _ = M.todayYMD()
        local lm = tonumber(lmStr) or 1
        local ld = tonumber(ldStr) or 1
        local ly = (lm < tm) and (ty + 1) or ty
        return { year = ly, month = lm, day = ld }
    end
    return nil
end

function M.compareYMD(y1: number, m1: number, d1: number, y2: number, m2: number, d2: number): number
    if y1 ~= y2 then
        return y1 < y2 and -1 or 1
    end
    if m1 ~= m2 then
        return m1 < m2 and -1 or 1
    end
    if d1 ~= d2 then
        return d1 < d2 and -1 or 1
    end
    return 0
end

-- Format deadline badge (date-only: Today, Tomorrow, Weekday within 7 days, or "Mon DD")
function M.formatDeadlineBadge(deadline: string?): string
    local parsed = M.parseDeadlineDate(deadline)
    if not parsed or parsed.month < 1 or parsed.month > 12 or parsed.day < 1 or parsed.day > 31 then
        return ""
    end

    local ty, tm, td = M.todayYMD()
    local todayNoon = os.time({ year = ty, month = tm, day = td, hour = 12, min = 0, sec = 0 })
    local targetNoon = os.time({ year = parsed.year, month = parsed.month, day = parsed.day, hour = 12, min = 0, sec = 0 })
    local dayDiff = math.floor(((targetNoon - todayNoon) / 86400) + 0.5)

    if dayDiff == 0 then
        return noctalia.tr("deadline.today")
    elseif dayDiff == 1 then
        return noctalia.tr("deadline.tomorrow")
    elseif dayDiff > 1 and dayDiff <= 7 then
        local targetDate = os.date("*t", targetNoon)
        local wday = targetDate and targetDate.wday or 1
        return M.DAY_NAMES[wday] or ""
    end

    local monthLabel = M.MONTH_SHORT[parsed.month] or tostring(parsed.month)
    if parsed.year ~= ty and math.abs(dayDiff) > 330 then
        return string.format("%s %d, %d", monthLabel, parsed.day, parsed.year)
    end
    return string.format("%s %d", monthLabel, parsed.day)
end

-- Send a command to the service with a unique nonce so identical consecutive commands fire.
local cmdSeq = 0
function M.sendCmd(op: string, payload: { [string]: any }?)
    cmdSeq += 1
    local msg: { [string]: any } = {
        op = op,
        nonce = tostring(math.floor(noctalia.nowMs())) .. "-" .. tostring(cmdSeq),
    }
    if type(payload) == "table" then
        for k, v in pairs(payload) do
            msg[k] = v
        end
    end
    noctalia.state.set(M.STATE_CMD, msg)
end

-- Send an intent to the panel (e.g. from desktop widget to open panel and start creating/editing)
local intentSeq = 0
function M.sendPanelIntent(action: string, payload: { [string]: any }?)
    intentSeq += 1
    local nowMs = math.floor(noctalia.nowMs())
    local msg: { [string]: any } = {
        action = action,
        nonce = tostring(nowMs) .. "-" .. tostring(intentSeq),
        sentAtMs = nowMs,
    }
    if type(payload) == "table" then
        for k, v in pairs(payload) do
            msg[k] = v
        end
    end
    noctalia.state.set(M.STATE_PANEL_INTENT, msg)
end

return M
