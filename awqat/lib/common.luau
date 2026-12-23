--!nonstrict
-- Helpers shared by the bar widget, panel, and desktop widget: prayer names,
-- the next-prayer lookup, and time formatting. All of them read the snapshot the
-- service publishes under STATE_KEY.

local M = {}

M.PLUGIN_ID = "2ve2/awqat"
M.PANEL_ID = "2ve2/awqat:panel"
M.STATE_KEY = "awqat.data"

-- Display order. Sunrise is listed but is not a prayer, so it never becomes "next".
M.ORDER = { "fajr", "sunrise", "dhuhr", "asr", "maghrib", "isha" }
M.PRAYERS = { "fajr", "dhuhr", "asr", "maghrib", "isha" }

M.GLYPHS = {
	fajr = "moon-stars",
	sunrise = "sunrise",
	dhuhr = "sun-high",
	asr = "sun-low",
	maghrib = "sunset",
	isha = "moon",
}

function M.name(id: string, friday: boolean?): string
	if id == "dhuhr" and friday then
		return noctalia.tr("prayer.jumuah")
	end
	return noctalia.tr("prayer." .. id)
end

-- Returns the next prayer after `now` as { id, at, clock, friday } plus the
-- seconds left, or nil when the snapshot has no upcoming prayer.
function M.nextPrayer(data, now: number)
	if type(data) ~= "table" or type(data.days) ~= "table" then
		return nil, nil
	end
	for _, day in ipairs(data.days) do
		for _, id in ipairs(M.PRAYERS) do
			local at = day.times and day.times[id]
			if type(at) == "number" and at > now then
				return { id = id, at = at, clock = day.clocks[id], friday = day.friday == true }, at - now
			end
		end
	end
	return nil, nil
end

-- The day to list: today, or tomorrow once today's Isha has passed, so the
-- list always holds the next prayer. Falls back to the snapshot's first day.
function M.today(data)
	if type(data) ~= "table" or type(data.days) ~= "table" then
		return nil
	end
	local date = os.date("%Y-%m-%d")
	for index, day in ipairs(data.days) do
		if day.date == date then
			local tomorrow = data.days[index + 1]
			if tomorrow and day.times.isha <= os.time() then
				return tomorrow
			end
			return day
		end
	end
	return data.days[1]
end

-- Formats the time left with unit labels ("1h 20m 08s"), so it cannot be
-- mistaken for a clock time.
function M.formatCountdown(seconds: number, withSeconds: boolean): string
	seconds = math.max(0, math.floor(seconds))
	if not withSeconds then
		-- Round up so "0m" only shows once the time has come.
		local totalMinutes = (seconds + 59) // 60
		local h, m = totalMinutes // 60, totalMinutes % 60
		if h > 0 then
			return noctalia.tr("countdown.hm", { h = tostring(h), m = string.format("%02d", m) })
		end
		return noctalia.tr("countdown.m", { m = tostring(m) })
	end
	local h = seconds // 3600
	local m = (seconds % 3600) // 60
	local s = seconds % 60
	if h > 0 then
		return noctalia.tr("countdown.hms", {
			h = tostring(h),
			m = string.format("%02d", m),
			s = string.format("%02d", s),
		})
	end
	return noctalia.tr("countdown.ms", { m = tostring(m), s = string.format("%02d", s) })
end

local function wantsTwelveHour(): boolean
	local setting = noctalia.getConfig("clock_format")
	if setting == "12h" then
		return true
	elseif setting == "24h" then
		return false
	end
	-- Follow the bar clock when it sets its own format, else the shell's.
	local clockWidget = noctalia.getSetting("widget.clock")
	local format = if type(clockWidget) == "table" and type(clockWidget.format) == "string"
		then clockWidget.format
		else noctalia.timeFormat() or ""
	return format:find("%%I") ~= nil or format:find("%%l") ~= nil or format:find("%%p") ~= nil
end

-- Formats an "HH:MM" clock string in the user's 12- or 24-hour style.
function M.formatClock(clock: string?): string
	if type(clock) ~= "string" then
		return ""
	end
	local h, m = clock:match("^(%d+):(%d+)")
	if not h then
		return clock
	end
	local hour = tonumber(h)
	if not wantsTwelveHour() then
		return string.format("%02d:%s", hour, m)
	end
	local suffix = noctalia.tr(hour < 12 and "time.am" or "time.pm")
	local twelve = hour % 12
	if twelve == 0 then
		twelve = 12
	end
	return string.format("%d:%s %s", twelve, m, suffix)
end

function M.hijriLabel(day): string
	local h = day and day.hijri
	if type(h) ~= "table" or not h.day or not h.month or not h.year then
		return ""
	end
	return noctalia.tr("hijri.format", {
		day = tostring(h.day),
		month = noctalia.tr("hijri.month." .. tostring(h.month)),
		year = tostring(h.year),
	})
end

function M.methodLabel(method): string
	if method == nil then
		return ""
	end
	return noctalia.tr("method." .. tostring(method))
end

-- The error message for a snapshot that has no usable times, or nil.
function M.problem(data): string?
	if type(data) ~= "table" then
		return noctalia.tr("status.loading")
	end
	if data.error and data.error ~= "" and (type(data.days) ~= "table" or #data.days == 0) then
		return noctalia.tr(data.error)
	end
	if type(data.days) ~= "table" or #data.days == 0 then
		return noctalia.tr("status.loading")
	end
	return nil
end

return M
