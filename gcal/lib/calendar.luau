--!nonstrict
-- Calendar helpers for the Google Calendar plugin.
--
-- Google OAuth and synchronisation are owned by Noctalia itself (Settings ->
-- Calendar). This module only reads the merged, read-only event view exposed
-- by noctalia.calendarEvents(); it never touches credentials or the network.

local M = {}

local DAY_MS = 86400000

local function trim(value)
	if type(value) ~= "string" then
		return ""
	end
	-- Pure Lua on purpose: normalize() runs over the whole merged calendar on
	-- every render, and crossing into the host for each string is measurable
	-- when there are thousands of events.
	return (value:gsub("^%s+", ""):gsub("%s+$", ""))
end

local function tr(key, subst)
	if noctalia and noctalia.tr then
		return noctalia.tr(key, subst)
	end
	return key
end

local function clamp(value, low, high)
	if value < low then
		return low
	end
	if value > high then
		return high
	end
	return value
end

function M.nowMs()
	local ok, value = pcall(function()
		return noctalia.nowMs()
	end)
	if ok and type(value) == "number" then
		return value
	end
	return os.time() * 1000
end

function M.localDate(ms)
	return os.date("*t", math.floor((tonumber(ms) or M.nowMs()) / 1000))
end

function M.dayKey(ms)
	return os.date("%Y-%m-%d", math.floor((tonumber(ms) or M.nowMs()) / 1000))
end

function M.keyFromParts(year, month, day)
	return string.format("%04d-%02d-%02d", year, month, day)
end

-- Cheap monotonic ordering for calendar days. Used to test whether an event
-- covers a grid cell without formatting every day in between.
function M.dayNumber(year, month, day)
	return year * 372 + month * 31 + day
end

local function dayOfYear(year, month, day)
	local value = os.time({ year = year, month = month, day = day, hour = 12 })
	local first = os.time({ year = year, month = 1, day = 1, hour = 12 })
	return math.floor((value - first) / 86400) + 1
end

local function isoWeekForDate(year, month, day)
	local date = os.date("*t", os.time({ year = year, month = month, day = day, hour = 12 }))
	local isoWeekday = (date.wday + 5) % 7 + 1
	local week = math.floor((dayOfYear(year, month, day) - isoWeekday + 10) / 7)
	if week < 1 then
		return isoWeekForDate(year - 1, 12, 31)
	end
	if week == 53 then
		local first = os.date("*t", os.time({ year = year, month = 1, day = 1, hour = 12 }))
		local leap = (year % 4 == 0 and year % 100 ~= 0) or year % 400 == 0
		local has53 = first.wday == 5 or (leap and first.wday == 4)
		if not has53 then
			return 1
		end
	end
	return week
end

-- ISO-8601 week number. Luau's os.date does not implement %V, so compute it.
function M.isoWeek(ms)
	local date = os.date("*t", math.floor((tonumber(ms) or M.nowMs()) / 1000))
	return isoWeekForDate(date.year, date.month, date.day)
end

function M.parseKey(key)
	if type(key) ~= "string" then
		return nil
	end
	local year, month, day = key:match("^(%d%d%d%d)%-(%d%d)%-(%d%d)$")
	year, month, day = tonumber(year), tonumber(month), tonumber(day)
	if not year or not month or not day then
		return nil
	end
	if month < 1 or month > 12 or day < 1 or day > 31 then
		return nil
	end
	return year, month, day
end

function M.startOfDay(year, month, day)
	local stamp = os.time({
		year = year,
		month = month,
		day = day,
		hour = 0,
		min = 0,
		sec = 0,
	})
	-- Luau's os.time() treats a date table as UTC while os.date() renders in
	-- local time. Re-project the stamp so its local wall clock is midnight,
	-- whatever the host timezone is, without assuming which behaviour os.time()
	-- follows (the Lua 5.4 test harness uses local time).
	local wall = os.time(os.date("*t", stamp))
	return (stamp + (stamp - wall)) * 1000
end

function M.startOfDayMs(ms)
	local date = M.localDate(ms)
	return M.startOfDay(date.year, date.month, date.day)
end

function M.addDays(ms, days)
	local date = M.localDate(ms)
	-- Noon keeps the arithmetic away from DST transitions at midnight.
	local shifted = os.time({
		year = date.year,
		month = date.month,
		day = date.day + (tonumber(days) or 0),
		hour = 12,
		min = 0,
		sec = 0,
	})
	local result = os.date("*t", shifted)
	return M.startOfDay(result.year, result.month, result.day)
end

function M.daysInMonth(year, month)
	local nextYear, nextMonth = year, month + 1
	if nextMonth > 12 then
		nextMonth = 1
		nextYear = year + 1
	end
	-- Day 0 of the following month is the last day of this one.
	return os.date("*t", os.time({
		year = nextYear,
		month = nextMonth,
		day = 0,
		hour = 12,
	})).day
end

function M.firstWeekday(year, month)
	return os.date("*t", os.time({
		year = year,
		month = month,
		day = 1,
		hour = 12,
	})).wday
end

function M.weekStartIndex(weekStart)
	if weekStart == "sunday" then
		return 1
	elseif weekStart == "saturday" then
		return 7
	end
	return 2 -- monday
end

function M.timePattern(style)
	if style == "24h" then
		return "%H:%M"
	end
	if style == "12h" then
		return "%I:%M %p"
	end

	local pattern = nil
	if noctalia and noctalia.timeFormat then
		pattern = noctalia.timeFormat()
	end
	if type(pattern) == "string" and pattern ~= "" then
		local inner = pattern:match("^{:(.*)}$")
		return inner or pattern
	end
	return "%H:%M"
end

function M.datePattern(value)
	local pattern = trim(value)
	if pattern ~= "" then
		return pattern
	end
	if noctalia and noctalia.dateFormat then
		local shellPattern = noctalia.dateFormat()
		if type(shellPattern) == "string" and trim(shellPattern) ~= "" then
			return shellPattern
		end
	end
	return "%A, %d %B"
end

function M.format(ms, pattern)
	pattern = pattern or "%H:%M"
	if pattern == "system" then
		pattern = M.timePattern("system")
	end
	local value = tonumber(ms)
	if not value then
		return ""
	end
	local seconds = math.floor(value / 1000)

	-- Noctalia's formatter honours the shell token set (including extensions
	-- such as %~a and %s) and the {:%H:%M} wrapper. Prefer it when available.
	if noctalia and noctalia.formatTime then
		local ok, result = pcall(noctalia.formatTime, pattern, seconds)
		if ok and type(result) == "string" and result ~= "" then
			return result
		end
	end

	local inner = pattern:match("^{:(.*)}$")
	if inner then
		pattern = inner
	end
	local ok, result = pcall(os.date, pattern, seconds)
	if ok and type(result) == "string" then
		return result
	end
	return ""
end

function M.duration(startMs, endMs)
	local minutes = math.floor((math.max(endMs, startMs) - startMs) / 60000)
	if minutes < 60 then
		return string.format("%dm", minutes)
	end
	local hours = math.floor(minutes / 60)
	local rest = minutes % 60
	if rest == 0 then
		return string.format("%dh", hours)
	end
	return string.format("%dh %02dm", hours, rest)
end

function M.relative(ms, now)
	local diff = (tonumber(ms) or now) - now
	if diff <= 0 then
		return tr("relative.now")
	end
	local minutes = math.floor(diff / 60000)
	if minutes < 1 then
		return tr("relative.now")
	elseif minutes < 60 then
		return tr("relative.minutes", { n = minutes })
	end
	local hours = math.floor(minutes / 60)
	if hours < 24 then
		local rest = minutes % 60
		if rest == 0 then
			return tr("relative.hours", { n = hours })
		end
		return tr("relative.hours_minutes", { n = hours, m = rest })
	end
	return tr("relative.days", { n = math.floor(hours / 24) })
end

-- Keep only the raw entries that overlap [fromMs, toMs). The host rebuilds the
-- whole snapshot (1000+ tables) on every calendarEvents() call and gives each
-- plugin callback a 25 ms CPU budget, so callers must avoid normalizing the
-- entire merged calendar. This pass touches only the numeric fields and is
-- cheap enough to run over thousands of entries; `nil` bounds mean unbounded.
function M.prefilter(raw, fromMs, toMs)
	if type(raw) ~= "table" then
		return nil
	end
	local out = {}
	for _, event in ipairs(raw) do
		local startMs = tonumber(event.startMs)
		if startMs ~= nil then
			local endMs = tonumber(event.endMs) or startMs
			if endMs <= startMs then
				endMs = startMs + 1000
			end
			if (fromMs == nil or endMs > fromMs) and (toMs == nil or startMs < toMs) then
				out[#out + 1] = event
			end
		end
	end
	return out
end

function M.normalize(raw)
	if type(raw) ~= "table" then
		return nil
	end

	local events = {}
	local untitled = nil
	for index, event in ipairs(raw) do
		if type(event) == "table" and type(event.title) == "string" then
			local startMs = tonumber(event.startMs) or 0
			local endMs = tonumber(event.endMs) or startMs
			if endMs <= startMs then
				endMs = startMs + 1000
			end
			local title = trim(event.title)
			if title == "" then
				if untitled == nil then
					untitled = tr("calendar.untitled")
				end
				title = untitled
			end
			local id = event.id
			if type(id) ~= "string" then
				id = tostring(id or index)
			end
			local calendarName = event.calendarName
			if type(calendarName) ~= "string" then
				calendarName = calendarName ~= nil and tostring(calendarName) or ""
			end
			local colorHex = event.colorHex
			if type(colorHex) ~= "string" then
				colorHex = colorHex ~= nil and tostring(colorHex) or ""
			end
			local location = event.location
			if type(location) ~= "string" then
				location = location ~= nil and tostring(location) or ""
			end
			local url = event.url
			if type(url) ~= "string" then
				url = url ~= nil and tostring(url) or ""
			end
			events[#events + 1] = {
				id = id,
				title = title,
				calendarName = calendarName,
				colorHex = colorHex,
				location = location,
				url = url,
				startMs = startMs,
				endMs = endMs,
				allDay = event.allDay == true,
			}
		end
	end

	table.sort(events, function(a, b)
		if a.startMs == b.startMs then
			return a.title < b.title
		end
		return a.startMs < b.startMs
	end)
	return events
end

local function globToPattern(pattern)
	local out = { "^" }
	for index = 1, #pattern do
		local char = pattern:sub(index, index)
		if char == "*" then
			out[#out + 1] = ".*"
		elseif char:match("[%w%s_%-]") then
			out[#out + 1] = char
		else
			out[#out + 1] = "%" .. char
		end
	end
	out[#out + 1] = "$"
	return table.concat(out)
end

function M.matchesCalendar(name, pattern)
	name = tostring(name or ""):lower()
	pattern = trim(tostring(pattern or "")):lower()
	if pattern == "" then
		return false
	end
	local ok, matched = pcall(string.match, name, globToPattern(pattern))
	return ok and matched ~= nil
end

function M.filter(events, include, exclude)
	if type(events) ~= "table" then
		return nil
	end

	local includeList = type(include) == "table" and include or {}
	local excludeList = type(exclude) == "table" and exclude or {}
	local out = {}

	for _, event in ipairs(events) do
		local keep = #includeList == 0
		if not keep then
			for _, pattern in ipairs(includeList) do
				if M.matchesCalendar(event.calendarName, pattern) then
					keep = true
					break
				end
			end
		end
		if keep then
			for _, pattern in ipairs(excludeList) do
				if M.matchesCalendar(event.calendarName, pattern) then
					keep = false
					break
				end
			end
		end
		if keep then
			out[#out + 1] = event
		end
	end
	return out
end

local function effectiveEnd(event)
	if event.endMs <= event.startMs then
		return event.startMs + 1000
	end
	return event.endMs
end

function M.overlaps(event, fromMs, toMs)
	return event.startMs < toMs and effectiveEnd(event) > fromMs
end

-- Day keys touched by an event, optionally clamped to a [fromMs, toMs) window.
--
-- The shell can hand us more than a thousand events, some all-day entries
-- spanning months or years. Walking every day of every event is far too
-- expensive for the per-callback CPU budget, so callers that only need the
-- visible month pass a window and anything outside it is skipped before any
-- date arithmetic happens.
function M.eventDayKeys(event, fromMs, toMs)
	local eventEnd = effectiveEnd(event)
	if fromMs and eventEnd <= fromMs then
		return {}
	end
	if toMs and event.startMs >= toMs then
		return {}
	end

	local rangeStart = fromMs and math.max(event.startMs, fromMs) or event.startMs
	local rangeEnd = toMs and math.min(eventEnd, toMs) or eventEnd
	if rangeEnd <= rangeStart then
		rangeEnd = rangeStart + 1000
	end

	local first = M.startOfDayMs(rangeStart)
	local last = M.startOfDayMs(rangeEnd - 1)
	local keys = {}
	local cursor = first
	local guard = 0
	while cursor <= last and guard < 370 do
		keys[#keys + 1] = M.dayKey(cursor)
		cursor = M.addDays(cursor, 1)
		guard = guard + 1
	end
	if #keys == 0 then
		keys[1] = M.dayKey(rangeStart)
	end
	return keys
end

function M.eventsByDay(events, fromMs, toMs)
	local map = {}
	for _, event in ipairs(events or {}) do
		for _, key in ipairs(M.eventDayKeys(event, fromMs, toMs)) do
			map[key] = map[key] or {}
			map[key][#map[key] + 1] = event
		end
	end
	return map
end

local function sortEvents(events)
	table.sort(events, function(a, b)
		if a.startMs == b.startMs then
			if a.allDay ~= b.allDay then
				return a.allDay
			end
			return a.title < b.title
		end
		return a.startMs < b.startMs
	end)
end

function M.select(events, scope, options)
	options = options or {}
	local now = tonumber(options.now) or M.nowMs()
	local list = events or {}
	local fromMs, toMs = nil, nil
	local exactEnd = false

	if scope == "today" then
		fromMs = M.startOfDayMs(now)
		toMs = M.addDays(fromMs, 1)
	elseif scope == "selected" then
		local year, month, day = M.parseKey(options.selectedKey)
		if year then
			fromMs = M.startOfDay(year, month, day)
		else
			fromMs = M.startOfDayMs(now)
		end
		toMs = M.addDays(fromMs, 1)
	elseif scope == "week" then
		fromMs = M.startOfDayMs(now)
		toMs = M.addDays(fromMs, 7)
	elseif scope == "month" then
		fromMs = M.startOfDay(options.viewYear, options.viewMonth, 1)
		local nextYear, nextMonth = options.viewYear, options.viewMonth + 1
		if nextMonth > 12 then
			nextMonth = 1
			nextYear = nextYear + 1
		end
		toMs = M.startOfDay(nextYear, nextMonth, 1)
	elseif scope == "allDay" then
		fromMs = now
		toMs = M.addDays(now, options.daysAhead or 30)
	elseif scope == "all" then
		fromMs = nil
		toMs = nil
	elseif scope == "next" then
		fromMs = now
		toMs = nil
		exactEnd = true
	else
		scope = "upcoming"
		fromMs = now
		toMs = M.addDays(now, options.daysAhead or 30)
	end

	local out = {}
	for _, event in ipairs(list) do
		local include = true
		if options.showAllDay == false and event.allDay then
			include = false
		end
		if include and scope == "allDay" and not event.allDay then
			include = false
		end

		if include then
			if fromMs and toMs then
				include = M.overlaps(event, fromMs, toMs)
			elseif exactEnd and fromMs then
				include = effectiveEnd(event) > fromMs
			end
		end
		if include and options.hidePast ~= false then
			include = effectiveEnd(event) > now
		end
		if include then
			out[#out + 1] = event
		end
	end

	sortEvents(out)

	local limit = tonumber(options.limit)
	if limit and limit > 0 then
		for index = #out, limit + 1, -1 do
			table.remove(out, index)
		end
	end
	return out
end

function M.next(events, now)
	now = tonumber(now) or M.nowMs()
	for _, event in ipairs(events or {}) do
		if effectiveEnd(event) > now then
			return event
		end
	end
	return nil
end

function M.monthEventCount(events, year, month)
	local fromMs = M.startOfDay(year, month, 1)
	local nextYear, nextMonth = year, month + 1
	if nextMonth > 12 then
		nextMonth = 1
		nextYear = nextYear + 1
	end
	local toMs = M.startOfDay(nextYear, nextMonth, 1)
	local seen = {}
	local count = 0
	for _, event in ipairs(events or {}) do
		if M.overlaps(event, fromMs, toMs) then
			local id = event.id
			if type(id) == "string" or type(id) == "number" then
				if not seen[id] then
					seen[id] = true
					count = count + 1
				end
			else
				count = count + 1
			end
		end
	end
	return count
end

function M.monthGrid(year, month, weekStart, events)
	local startIndex = M.weekStartIndex(weekStart)
	local offset = (M.firstWeekday(year, month) - startIndex) % 7
	local total = M.daysInMonth(year, month)

	local previousYear, previousMonth = year, month - 1
	if previousMonth < 1 then
		previousMonth = 12
		previousYear = year - 1
	end
	local previousTotal = M.daysInMonth(previousYear, previousMonth)

	local cellCount = math.ceil((offset + total) / 7) * 7
	local todayKey = M.dayKey(M.nowMs())
	local weeks = {}
	local week = nil
	local cells = {}
	local firstMs, lastMs = nil, nil

	for index = 0, cellCount - 1 do
		local day, cellYear, cellMonth, inMonth
		if index < offset then
			day = previousTotal - offset + 1 + index
			cellYear, cellMonth, inMonth = previousYear, previousMonth, false
		elseif index >= offset + total then
			day = index - offset - total + 1
			cellYear, cellMonth = year, month + 1
			if cellMonth > 12 then
				cellMonth = 1
				cellYear = cellYear + 1
			end
			inMonth = false
		else
			day = index - offset + 1
			cellYear, cellMonth, inMonth = year, month, true
		end

		local key = M.keyFromParts(cellYear, cellMonth, day)
		local cellMs = os.time({
			year = cellYear,
			month = cellMonth,
			day = day,
			hour = 12,
		}) * 1000
		local date = os.date("*t", math.floor(cellMs / 1000))
		firstMs = firstMs or cellMs
		lastMs = cellMs

		local cell = {
			key = key,
			day = day,
			month = cellMonth,
			year = cellYear,
			inMonth = inMonth,
			isToday = key == todayKey,
			wday = date.wday,
			weekday = os.date("%A", math.floor(cellMs / 1000)),
			events = {},
			dayNum = M.dayNumber(cellYear, cellMonth, day),
		}
		cells[#cells + 1] = cell

		if not week then
			week = { cells = {} }
		end
		week.cells[#week.cells + 1] = cell
		if #week.cells == 7 then
			week.key = key
			week.weekNumber = tostring(M.isoWeek(cellMs))
			weeks[#weeks + 1] = week
			week = nil
		end
	end

	-- Distribute events into the visible cells without walking every day of
	-- every event. Each event only does date arithmetic once and is then
	-- matched against the ~42 cell numbers.
	local gridFrom = firstMs or 0
	local gridTo = (lastMs or 0) + 12 * 3600 * 1000
	for _, event in ipairs(events or {}) do
		local eventStart = event.startMs
		local eventEnd = effectiveEnd(event)
		if eventEnd > gridFrom and eventStart < gridTo then
			local startDate = M.localDate(eventStart)
			local endDate = M.localDate(eventEnd - 1)
			local startNum = M.dayNumber(startDate.year, startDate.month, startDate.day)
			local endNum = M.dayNumber(endDate.year, endDate.month, endDate.day)
			for _, cell in ipairs(cells) do
				if cell.dayNum >= startNum and cell.dayNum <= endNum then
					cell.events[#cell.events + 1] = event
				end
			end
		end
	end

	for _, cell in ipairs(cells) do
		cell.dayNum = nil
	end

	return weeks
end

function M.eventView(event, options)
	options = options or {}
	local now = tonumber(options.now) or M.nowMs()
	local allDay = event.allDay == true
	local timePattern = options.timePattern or "%H:%M"
	local datePattern = options.datePattern or "%A, %d %B"
	local allDayText = tr("calendar.all_day")

	local startTime = allDay and allDayText or M.format(event.startMs, timePattern)
	local endTime = allDay and "" or M.format(event.endMs, timePattern)
	local timeRange = startTime
	if not allDay and endTime ~= "" and endTime ~= startTime then
		timeRange = startTime .. " - " .. endTime
	end

	local color = event.colorHex
	if color == "" then
		color = options.fallbackColor or "primary"
	end

	return {
		id = event.id,
		title = event.title,
		time = startTime,
		endTime = endTime,
		timeRange = timeRange,
		date = M.format(event.startMs, datePattern),
		location = event.location,
		calendar = event.calendarName,
		color = color,
		url = event.url,
		allDay = allDay,
		isNow = (not allDay) and now >= event.startMs and now < effectiveEnd(event),
		isSoon = (not allDay) and event.startMs >= now and event.startMs - now <= 15 * 60000,
		duration = allDay and "" or M.duration(event.startMs, event.endMs),
		startMs = event.startMs,
		endMs = event.endMs,
	}
end

function M.openUrl(url)
	if type(url) ~= "string" or url == "" then
		return false
	end
	if not (url:match("^https?://") or url:match("^mailto:")) then
		return false
	end

	if noctalia.commandExists and noctalia.commandExists("xdg-open") then
		noctalia.runAsync({ "xdg-open", url })
		return true
	end
	if noctalia.commandExists and noctalia.commandExists("gio") then
		noctalia.runAsync({ "gio", "open", url })
		return true
	end
	return false
end

M.DAY_MS = DAY_MS
M.clamp = clamp

return M
