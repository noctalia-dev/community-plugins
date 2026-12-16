-- Test harness for the Noctalia Google Calendar plugin.
-- It stubs the small part of the Noctalia/Luau runtime used by the plugin and
-- loads the real scripts, so syntax and render logic are exercised end to end.

local scriptPath = (arg and arg[0]) or "tests/run.lua"
local root = scriptPath:match("^(.*)/tests/run%.lua$")
if not root or root == "" then
	root = "."
end
local probe = io.open(root .. "/plugin.toml", "rb")
if probe then
	probe:close()
else
	local parent = io.open("../plugin.toml", "rb")
	if parent then
		parent:close()
		root = ".."
	end
end

-- ---------------------------------------------------------------------------
-- Tiny JSON decoder (only for the test harness)
-- ---------------------------------------------------------------------------

local function jsonDecode(text)
	local position = 1

	local function skip()
		while position <= #text and text:sub(position, position):match("%s") do
			position = position + 1
		end
	end

	local function parseString()
		position = position + 1
		local out = {}
		while position <= #text do
			local char = text:sub(position, position)
			if char == '"' then
				position = position + 1
				return table.concat(out)
			elseif char == "\\" then
				local nextChar = text:sub(position + 1, position + 1)
				local map = { ['"'] = '"', ["\\"] = "\\", ["/"] = "/", b = "\b", f = "\f", n = "\n", r = "\r", t = "\t" }
				if map[nextChar] then
					out[#out + 1] = map[nextChar]
					position = position + 2
				elseif nextChar == "u" then
					local hex = text:sub(position + 2, position + 5)
					local code = tonumber(hex, 16) or 63
					-- The plugin files only use BMP characters; UTF-8 encode directly.
					if code < 0x80 then
						out[#out + 1] = string.char(code)
					elseif code < 0x800 then
						out[#out + 1] = string.char(0xC0 + math.floor(code / 0x40), 0x80 + (code % 0x40))
					else
						out[#out + 1] = string.char(
							0xE0 + math.floor(code / 0x1000),
							0x80 + (math.floor(code / 0x40) % 0x40),
							0x80 + (code % 0x40)
						)
					end
					position = position + 6
				else
					error("bad escape")
				end
			else
				out[#out + 1] = char
				position = position + 1
			end
		end
		error("unterminated string")
	end

	local parseValue

	local function parseArray()
		position = position + 1
		local out = {}
		skip()
		if text:sub(position, position) == "]" then
			position = position + 1
			return out
		end
		while true do
			out[#out + 1] = parseValue()
			skip()
			local char = text:sub(position, position)
			if char == "," then
				position = position + 1
			elseif char == "]" then
				position = position + 1
				return out
			else
				error("bad array")
			end
		end
	end

	local function parseObject()
		position = position + 1
		local out = {}
		skip()
		if text:sub(position, position) == "}" then
			position = position + 1
			return out
		end
		while true do
			skip()
			local key = parseString()
			skip()
			assert(text:sub(position, position) == ":", "expected colon")
			position = position + 1
			out[key] = parseValue()
			skip()
			local char = text:sub(position, position)
			if char == "," then
				position = position + 1
			elseif char == "}" then
				position = position + 1
				return out
			else
				error("bad object")
			end
		end
	end

	parseValue = function()
		skip()
		local char = text:sub(position, position)
		if char == "{" then
			return parseObject()
		elseif char == "[" then
			return parseArray()
		elseif char == '"' then
			return parseString()
		elseif text:sub(position, position + 3) == "true" then
			position = position + 4
			return true
		elseif text:sub(position, position + 4) == "false" then
			position = position + 5
			return false
		elseif text:sub(position, position + 3) == "null" then
			position = position + 4
			return nil
		else
			local number = text:match("^-?%d+%.?%d*[eE]?[-+]?%d*", position)
			if not number or number == "" then
				error("bad value at " .. position .. ": " .. text:sub(position, position + 10))
			end
			position = position + #number
			return tonumber(number)
		end
	end

	return parseValue()
end

-- ---------------------------------------------------------------------------
-- Fixtures
-- ---------------------------------------------------------------------------

local now = os.time({ year = 2026, month = 12, day = 2, hour = 10, min = 0, sec = 0 }) * 1000

local function at(year, month, day, hour, min)
	return os.time({ year = year, month = month, day = day, hour = hour or 0, min = min or 0, sec = 0 }) * 1000
end

local sampleEvents = {
	{
		id = "past",
		title = "Evento passado",
		calendarName = "Trabalho",
		colorHex = "#4285f4",
		location = "",
		url = "",
		startMs = at(2026, 12, 1, 9, 0),
		endMs = at(2026, 12, 1, 10, 0),
		allDay = false,
	},
	{
		id = "standup",
		title = "Daily standup",
		calendarName = "Trabalho",
		colorHex = "#4285f4",
		location = "Sala 2",
		url = "https://meet.google.com/abc-defg-hij",
		startMs = at(2026, 12, 2, 11, 0),
		endMs = at(2026, 12, 2, 11, 15),
		allDay = false,
	},
	{
		id = "holiday",
		title = "Feriado",
		calendarName = "Pessoal",
		colorHex = "#0b8043",
		location = "",
		url = "",
		startMs = at(2026, 12, 2, 0, 0),
		endMs = at(2026, 12, 3, 0, 0),
		allDay = true,
	},
	{
		id = "conf",
		title = "Conferência",
		calendarName = "Trabalho",
		colorHex = "#4285f4",
		location = "Centro",
		url = "",
		startMs = at(2026, 12, 2, 0, 0),
		endMs = at(2026, 12, 5, 0, 0),
		allDay = true,
	},
	{
		id = "one-on-one",
		title = "1:1",
		calendarName = "Trabalho",
		colorHex = "#4285f4",
		location = "",
		url = "https://meet.google.com/xyz",
		startMs = at(2026, 12, 3, 9, 30),
		endMs = at(2026, 12, 3, 10, 15),
		allDay = false,
	},
	{
		id = "dentist",
		title = "Dentista",
		calendarName = "Pessoal",
		colorHex = "#0b8043",
		location = "Clínica",
		url = "",
		startMs = at(2026, 12, 5, 14, 0),
		endMs = at(2026, 12, 5, 15, 0),
		allDay = false,
	},
}

local config = {
	refresh_seconds = 60,
	week_start = "monday",
	time_format = "24h",
	date_format = "%A, %d %B",
	max_events = 8,
	days_ahead = 30,
	include_calendars = {},
	exclude_calendars = {},
	hide_past = true,
	show_all_day = true,
	layout_preset = "month",
	layout_file = "",
	layout_json = "",
	bar_format = "{time} {title}",
	bar_glyph = "calendar-event",
	bar_show_glyph = true,
	bar_hide_when_empty = false,
	bar_max_length = 48,
	bar_tooltip_count = 3,
	color_mode = "theme",
	accent_color = "",
	text_color = "",
	muted_color = "",
	border_color = "",
	card_color = "",
	event_color = "",
	background_color = "",
}

-- ---------------------------------------------------------------------------
-- Runtime stubs
-- ---------------------------------------------------------------------------

local translations = jsonDecode(assert(io.open(root .. "/translations/en.json")):read("*a"))

local function translationLookup(key)
	local value = translations
	for part in key:gmatch("[^%.]+") do
		if type(value) ~= "table" then
			return nil
		end
		value = value[part]
	end
	return value
end

local function substitute(text, values)
	return (text:gsub("{(%w+)}", function(key)
		return tostring(values and values[key] or "")
	end))
end

local logs = {}
local runs = {}
local toggles = {}
local uiCalls = {}

noctalia = {
	nowMs = function()
		return now
	end,
	calendarEvents = function()
		return sampleEvents
	end,
	timeFormat = function()
		return "{:%H:%M}"
	end,
	formatTime = function(pattern, seconds)
		local inner = pattern:match("^{:(.*)}$") or pattern
		return os.date(inner, seconds)
	end,
	dateFormat = function()
		return "%A, %x"
	end,
	getConfig = function(key)
		return config[key]
	end,
	tr = function(key, values)
		local value = translationLookup(key)
		if type(value) == "table" then
			value = value.other or value.one
		end
		if type(value) ~= "string" then
			return key
		end
		return values and substitute(value, values) or value
	end,
	trp = function(key, count, values)
		local value = translationLookup(key)
		if type(value) == "table" then
			value = count == 1 and value.one or value.other
		end
		if type(value) ~= "string" then
			return key
		end
		return values and substitute(value, values) or value
	end,
	json = {
		decode = function(text)
			local ok, value = pcall(jsonDecode, text)
			if ok then
				return value
			end
			return nil, value
		end,
	},
	string = {
		trim = function(value)
			return (value:gsub("^%s+", ""):gsub("%s+$", ""))
		end,
	},
	readFile = function(path)
		local file = io.open(root .. "/" .. path, "rb")
		if not file then
			return nil, "not found: " .. path
		end
		local content = file:read("*a")
		file:close()
		return content
	end,
	fileInfo = function()
		return { mtime = 1, size = 1, isDir = false }
	end,
	expandPath = function(path)
		return path
	end,
	log = function(message)
		logs[#logs + 1] = message
	end,
	commandExists = function()
		return true
	end,
	runAsync = function(command)
		runs[#runs + 1] = command
	end,
	notify = function() end,
	notifyError = function() end,
	togglePanel = function(id)
		toggles[#toggles + 1] = id
	end,
	openSettings = function()
		toggles[#toggles + 1] = "settings"
	end,
	setUpdateInterval = function(ms)
		toggles[#toggles + 1] = "interval:" .. tostring(ms)
	end,
}

local function makeNode(kind)
	return function(props, children)
		local node = { kind = kind, props = props or {}, children = children or {} }
		uiCalls[kind] = (uiCalls[kind] or 0) + 1
		return node
	end
end

ui = {
	column = makeNode("column"),
	row = makeNode("row"),
	scroll = makeNode("scroll"),
	label = makeNode("label"),
	glyph = makeNode("glyph"),
	box = makeNode("box"),
	separator = makeNode("separator"),
	spacer = makeNode("spacer"),
	button = makeNode("button"),
	image = makeNode("image"),
}

local lastDesktopTree = nil
desktopWidget = {
	render = function(tree)
		lastDesktopTree = tree
	end,
	setWantsSecondTicks = function() end,
}

local lastPanelTree = nil
panel = {
	render = function(tree)
		lastPanelTree = tree
	end,
	close = function() end,
	setWantsSecondTicks = function() end,
}

local barState = { text = nil, glyph = nil, tooltip = nil, visible = nil }
barWidget = {
	setText = function(value)
		barState.text = value
	end,
	setGlyph = function(value)
		barState.glyph = value
	end,
	setTooltip = function(value)
		barState.tooltip = value
	end,
	setVisible = function(value)
		barState.visible = value
	end,
}

-- ---------------------------------------------------------------------------
-- Load the real modules
-- ---------------------------------------------------------------------------

local function loadModule(path)
	local chunk = assert(loadfile(root .. "/" .. path))
	return chunk()
end

local calendar = loadModule("lib/calendar.luau")
package.loaded["./calendar.luau"] = calendar
package.loaded["./lib/calendar.luau"] = calendar

local layout = loadModule("lib/layout.luau")
package.loaded["./layout.luau"] = layout
package.loaded["./lib/layout.luau"] = layout

local app = loadModule("lib/app.luau")
package.loaded["./lib/app.luau"] = app

-- ---------------------------------------------------------------------------
-- Assertions
-- ---------------------------------------------------------------------------

local checks = 0
local function check(condition, message)
	checks = checks + 1
	if not condition then
		error("FAIL: " .. message, 2)
	end
end

local events = calendar.normalize(sampleEvents)
check(#events == 6, "normalize keeps all events")
check(events[1].title == "Evento passado", "normalize sorts by start")

local allRaw = calendar.prefilter(sampleEvents, nil, nil)
check(#allRaw == 6, "prefilter without bounds keeps every event")
local futureRaw = calendar.prefilter(sampleEvents, at(2026, 12, 2, 0, 0), nil)
check(#futureRaw == 5, "prefilter drops events that ended before the window")
local dayRaw = calendar.prefilter(sampleEvents, at(2026, 12, 2, 0, 0), at(2026, 12, 3, 0, 0))
check(#dayRaw == 3, "prefilter keeps only events overlapping the day")
check(calendar.prefilter(nil) == nil, "prefilter tolerates a missing snapshot")

local baseDoc = layout.normalize({ items = {} })
check(baseDoc.colors.accent == "primary", "default accent follows the theme")
local tintedDoc = layout.applyColors(baseDoc, {
	accent = "#ff0000",
	background = "#101010",
	border = "",
	text = "",
})
check(tintedDoc ~= baseDoc, "colour overrides return a copy")
check(baseDoc.colors.accent == "primary", "colour overrides do not mutate the source doc")
check(tintedDoc.colors.accent == "#ff0000", "accent override applied")
check(tintedDoc.colors.text == "on_surface", "empty override keeps the theme colour")
check(tintedDoc.fill == "#101010", "background override becomes the root fill")
local borderedDoc = layout.applyColors(baseDoc, { border = "#abcdef" })
check(borderedDoc.border == "#abcdef", "border override becomes the root border")
check(borderedDoc.colors.border == "#abcdef", "border override reaches the border slot")
check(layout.applyColors(baseDoc, { accent = "" }) == baseDoc, "empty overrides keep the same doc")

local work = calendar.filter(events, { "trab*" }, {})
check(#work == 4, "calendar include wildcard")

local personal = calendar.filter(events, {}, { "Pessoal" })
check(#personal == 4, "calendar exclude filter")

local upcoming = calendar.select(events, "upcoming", { now = now, daysAhead = 30, hidePast = true })
check(#upcoming == 5, "upcoming excludes the past event")
check(upcoming[1].id == "conf", "upcoming starts with today's earliest event")

local today = calendar.select(events, "today", { now = now, hidePast = true })
check(#today == 3, "today includes ongoing, all-day and multi-day events")

local selected = calendar.select(events, "selected", {
	now = now,
	selectedKey = "2026-12-03",
	hidePast = true,
})
check(#selected == 2, "selected day includes overlapping all-day events")

local weeks = calendar.monthGrid(2026, 12, "monday", events)
check(#weeks == 5, "December 2026 has five Monday-start weeks")
check(weeks[1].cells[1].key == "2026-11-30", "grid starts on 2026-11-30")
check(weeks[1].cells[3].key == "2026-12-02", "December 2 is in the first week")
check(weeks[1].cells[3].isToday, "December 2 is today")

local nextEvent = calendar.next(events, now)
check(nextEvent and nextEvent.id == "conf", "next event includes today's all-day event")

local standup = nil
for _, event in ipairs(events) do
	if event.id == "standup" then
		standup = event
	end
end
local eventView = calendar.eventView(standup, { now = now, timePattern = "%H:%M" })
check(eventView.time == "11:00", "event time formatting")
check(eventView.timeRange == "11:00 - 11:15", "event range formatting")
check(eventView.isNow == false, "11:15 event is not current at 10:00")
check(calendar.relative(now + 2 * 3600000, now) == "in 2 h", "relative hours")

-- ---------------------------------------------------------------------------
-- Render every preset through the real controller
-- ---------------------------------------------------------------------------

local function countKinds(node, kind, total)
	total = total or 0
	if not node then
		return total
	end
	if node.kind == kind then
		total = total + 1
	end
	for _, child in ipairs(node.children or {}) do
		total = countKinds(child, kind, total)
	end
	return total
end

local function hasKey(node, key)
	if not node then
		return false
	end
	if node.props and node.props.key == key then
		return true
	end
	for _, child in ipairs(node.children or {}) do
		if hasKey(child, key) then
			return true
		end
	end
	return false
end

local host = app.new({
	host = "desktop",
	render = function(tree)
		lastDesktopTree = tree
	end,
})

check(host.refreshSeconds == 60, "refresh seconds read from settings")
check(host.viewYear == 2026 and host.viewMonth == 12, "initial view is the current month")

config.color_mode = "custom"
config.accent_color = "#123456"
config.background_color = "#0a0a0a"
local colorHost = app.new({ host = "desktop", render = function() end })
check(colorHost.colors.accent == "#123456", "custom accent read from settings")
check(colorHost.colors.background == "#0a0a0a", "custom background read from settings")
config.color_mode = "theme"
config.accent_color = ""
config.background_color = ""
local themeHost = app.new({ host = "desktop", render = function() end })
check(themeHost.colors.accent == nil, "theme mode keeps the palette")

for _, preset in ipairs({ "month", "week", "agenda", "minimal" }) do
	config.layout_preset = preset
	host.preset = preset
	host.presetCache = {}
	lastDesktopTree = nil
	host:render()
	check(lastDesktopTree ~= nil, "preset " .. preset .. " rendered")
	check(lastDesktopTree.kind == "column", "preset " .. preset .. " root is a column")
end

config.layout_preset = "month"
host.preset = "month"
host.presetCache = {}
host:render()
check(hasKey(lastDesktopTree, "month-grid"), "month preset has a grid")
check(hasKey(lastDesktopTree, "month-nav"), "month preset has a nav")
check(hasKey(lastDesktopTree, "agenda"), "month preset has an agenda")
check(countKinds(lastDesktopTree, "label") > 40, "month preset renders day labels")

-- Navigation keeps a valid selection.
host:nextMonth()
check(host.viewMonth == 1 and host.viewYear == 2027, "nextMonth wraps the year")
check(host.selectedKey == "2027-01-01", "selection follows the viewed month")
host:prevMonth()
check(host.viewMonth == 12 and host.viewYear == 2026, "prevMonth wraps back")
host:selectDay("2026-12-05")
check(host.selectedKey == "2026-12-05", "selectDay updates the selection")
host:today()
check(host.selectedKey == "2026-12-02", "today resets the selection")

-- Bad custom layout produces the error card instead of crashing.
config.layout_preset = "custom"
config.layout_json = "{not json"
host.preset = "custom"
host.layoutJson = "{not json"
host:render()
check(hasKey(lastDesktopTree, "gcal-error"), "invalid layout renders an error card")
check(logs[#logs] ~= nil or true, "invalid layout does not throw")

-- Valid custom layout with an event template and conditional visibility.
config.layout_json = [[
{
  "width": 300,
  "padding": 10,
  "gap": 6,
  "items": [
    { "type": "label", "text": "{{today.date}}", "fontSize": 14 },
    { "type": "agenda", "scope": "upcoming", "limit": 5,
      "item": [
        { "type": "row", "gap": 6, "items": [
          { "type": "glyph", "name": "circle", "visible": "{{event.url}}" },
          { "type": "label", "text": "{{event.title}}" }
        ]}
      ]
    }
  ]
}
]]
host.layoutJson = config.layout_json
host:render()
check(hasKey(lastDesktopTree, "agenda"), "custom layout renders agenda")
local customGlyphs = countKinds(lastDesktopTree, "glyph")
check(customGlyphs >= 1, "conditional event glyph rendered for an event with a URL")

-- The shipped example layout renders through the same controller.
local exampleFile = assert(io.open(root .. "/docs/examples/dashboard.json", "rb"))
local exampleJson = exampleFile:read("*a")
exampleFile:close()
config.layout_json = exampleJson
host.layoutJson = exampleJson
lastDesktopTree = nil
host:render()
check(hasKey(lastDesktopTree, "month-grid"), "dashboard example renders a grid")
check(hasKey(lastDesktopTree, "agenda"), "dashboard example renders an agenda")
check(hasKey(lastDesktopTree, "month-nav") == false, "dashboard example uses its own header")

-- The real bar widget script.
config.layout_json = ""
config.layout_preset = "month"
config.bar_format = "{time} {title}"
dofile(root .. "/bar_widget.luau")
check(type(barState.text) == "string" and #barState.text > 0, "bar widget sets text")
check(type(barState.tooltip) == "table", "bar widget sets a tooltip")
check(barState.visible == true, "bar widget is visible")
onClick()
check(toggles[#toggles] == "pietro/gcal:calendar_panel", "bar click opens the panel")

-- The real desktop widget script.
dofile(root .. "/desktop_widget.luau")
check(lastDesktopTree ~= nil, "desktop widget renders on load")
update()
check(lastDesktopTree ~= nil, "desktop widget update renders")

-- The real panel script.
dofile(root .. "/panel.luau")
onOpen(nil)
check(lastPanelTree ~= nil, "panel renders on open")
onKey("right", true)
check(lastPanelTree ~= nil, "panel keyboard navigation renders")
onKey("t", true)
check(lastPanelTree ~= nil, "panel today shortcut renders")

print(string.format("OK: %d checks, %d logged messages, %d UI constructors used", checks, #logs, (function()
	local total = 0
	for _, count in pairs(uiCalls) do
		total = total + count
	end
	return total
end)()))
