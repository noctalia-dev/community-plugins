--!nonstrict
-- Compact bar widget: next Google Calendar event, with the panel on click.

local calendar = require("./lib/calendar.luau")
local app = require("./lib/app.luau")

local function getConfig(key, fallback)
	local value = noctalia.getConfig(key)
	if value == nil then
		return fallback
	end
	return value
end

local function getBool(key, fallback)
	local value = getConfig(key, fallback)
	if type(value) == "boolean" then
		return value
	end
	if value == "true" then
		return true
	elseif value == "false" then
		return false
	end
	return fallback
end

local function getNumber(key, fallback, low, high)
	local value = tonumber(getConfig(key, fallback)) or fallback
	if low ~= nil and value < low then
		value = low
	end
	if high ~= nil and value > high then
		value = high
	end
	return value
end

local function utf8Truncate(text, maximum)
	if maximum <= 0 or #text <= maximum then
		return text
	end
	local cut = maximum
	while cut > 0 do
		local byte = text:byte(cut + 1)
		if not byte or byte < 128 or byte >= 192 then
			break
		end
		cut = cut - 1
	end
	if cut <= 0 then
		return ""
	end
	return text:sub(1, cut) .. "..."
end

local function replaceFields(pattern, values)
	return (pattern:gsub("{(%w+)}", function(key)
		local value = values[key]
		if value == nil then
			return ""
		end
		return tostring(value)
	end))
end

local function currentEvents(now)
	local raw = noctalia.calendarEvents()
	if raw == nil then
		return nil
	end
	local daysAhead = getNumber("days_ahead", 30, 1, 365)
	-- The host builds one Lua table per event on every call and the callback
	-- budget is 25 ms, so keep only what the bar can show before normalizing.
	local visible = calendar.prefilter(raw, now - 86400000, now + daysAhead * 86400000)
	local events = calendar.normalize(visible)
	if events == nil then
		return {}
	end
	return calendar.filter(
		events,
		getConfig("include_calendars", {}),
		getConfig("exclude_calendars", {})
	) or {}
end

local function render()
	local showGlyph = getBool("bar_show_glyph", true)
	local hideWhenEmpty = getBool("bar_hide_when_empty", false)
	local maximum = getNumber("bar_max_length", 48, 1, 200)
	local tooltipCount = getNumber("bar_tooltip_count", 3, 1, 10)
	local format = tostring(getConfig("bar_format", "{time} {title}"))
	local glyph = tostring(getConfig("bar_glyph", "calendar-event"))

	local now = calendar.nowMs()
	local events = currentEvents(now)
	local nextEvent = events and calendar.next(events, now) or nil

	if not nextEvent then
		if hideWhenEmpty then
			barWidget.setVisible(false)
			return
		end
		barWidget.setVisible(true)
		if showGlyph then
			barWidget.setGlyph(events == nil and "cloud-off" or "calendar")
		end
		barWidget.setText(calendar.format(now, "%a %d"))
		barWidget.setTooltip(noctalia.tr(events == nil and "calendar.syncing" or "calendar.no_events"))
		return
	end

	local timePattern = calendar.timePattern(tostring(getConfig("time_format", "system")))
	local datePattern = calendar.datePattern(getConfig("date_format", ""))
	local event = calendar.eventView(nextEvent, {
		now = now,
		timePattern = timePattern,
		datePattern = datePattern,
		fallbackColor = "primary",
	})

	local upcoming = calendar.select(events, "upcoming", {
		now = now,
		daysAhead = getNumber("days_ahead", 30, 1, 365),
		hidePast = true,
		showAllDay = getBool("show_all_day", true),
	})

	local title = utf8Truncate(event.title, maximum)
	local text = replaceFields(format, {
		time = event.time,
		time_range = event.timeRange,
		title = title,
		calendar = event.calendar,
		["in"] = calendar.relative(nextEvent.startMs, now),
		count = #upcoming,
		date = calendar.format(now, datePattern),
	})

	barWidget.setVisible(true)
	barWidget.setText(utf8Truncate(text, maximum))
	if showGlyph then
		barWidget.setGlyph(glyph)
	end

	local rows = {}
	local limit = math.min(tooltipCount, #upcoming)
	for index = 1, limit do
		local item = calendar.eventView(upcoming[index], {
			now = now,
			timePattern = timePattern,
			datePattern = datePattern,
			fallbackColor = "primary",
		})
		rows[#rows + 1] = { key = item.time, value = item.title }
	end
	if #rows == 0 then
		rows[1] = { key = noctalia.tr("calendar.no_events"), value = "" }
	end
	barWidget.setTooltip(rows)
end

function update()
	render()
end

function onClick()
	noctalia.togglePanel(app.PANEL_ID)
end

noctalia.setUpdateInterval(getNumber("refresh_seconds", 60, 15, 3600) * 1000)
render()
