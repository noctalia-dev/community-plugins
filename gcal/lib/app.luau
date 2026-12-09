--!nonstrict
-- Shared view controller used by the desktop widget and the panel.
--
-- It owns the visible month, the selected day, layout loading and the action
-- table handed to the declarative renderer. Keeping this in one place means a
-- preset behaves identically on the desktop and in the pop-up panel.

local calendar = require("./calendar.luau")
local layout = require("./layout.luau")

local M = {}

M.PANEL_ID = "pietro/gcal:calendar_panel"

local FALLBACK_LAYOUT = {
	version = 1,
	width = 360,
	padding = 16,
	gap = 10,
	radius = 16,
	fill = "surface_container/0.55",
	border = "outline_variant/0.2",
	borderWidth = 1,
	items = {
		{ type = "monthNav", showToday = true },
		{ type = "monthGrid" },
		{ type = "separator" },
		{ type = "agenda", scope = "selected", limit = 4 },
	},
}

local function getConfig(key, fallback)
	local value = nil
	if noctalia and noctalia.getConfig then
		value = noctalia.getConfig(key)
	end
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
	local value = tonumber(getConfig(key, fallback))
	if value == nil then
		value = fallback
	end
	if low ~= nil and value < low then
		value = low
	end
	if high ~= nil and value > high then
		value = high
	end
	return value
end

local function trim(value)
	if type(value) ~= "string" then
		return ""
	end
	if noctalia and noctalia.string and noctalia.string.trim then
		return noctalia.string.trim(value)
	end
	return (value:gsub("^%s+", ""):gsub("%s+$", ""))
end

local function decodeLayout(raw)
	if type(raw) ~= "string" or trim(raw) == "" then
		return nil, "empty layout"
	end
	local decoded, decodeError = noctalia.json.decode(raw)
	if not decoded then
		return nil, "JSON: " .. tostring(decodeError)
	end
	return layout.normalize(decoded)
end

function M.new(options)
	options = options or {}
	local self = {
		host = options.host or "desktop",
		renderTree = options.render,
		close = options.close,
	}

	self.refreshSeconds = getNumber("refresh_seconds", 60, 15, 3600)
	self.weekStart = tostring(getConfig("week_start", "monday"))
	self.timeStyle = tostring(getConfig("time_format", "system"))
	self.timePattern = calendar.timePattern(self.timeStyle)
	self.datePattern = calendar.datePattern(getConfig("date_format", ""))
	self.maxEvents = getNumber("max_events", 8, 1, 50)
	self.daysAhead = getNumber("days_ahead", 30, 1, 365)
	self.include = getConfig("include_calendars", {})
	self.exclude = getConfig("exclude_calendars", {})
	self.hidePast = getBool("hide_past", true)
	self.showAllDay = getBool("show_all_day", true)
	self.preset = tostring(getConfig("layout_preset", "month"))
	self.layoutFile = tostring(getConfig("layout_file", ""))
	self.layoutJson = tostring(getConfig("layout_json", ""))

	-- Optional colour overrides. "theme" keeps the palette roles declared by
	-- the layout; "custom" lets the settings replace individual slots while
	-- empty fields keep the theme value.
	self.colors = {}
	if tostring(getConfig("color_mode", "theme")) == "custom" then
		self.colors = {
			accent = tostring(getConfig("accent_color", "")),
			text = tostring(getConfig("text_color", "")),
			muted = tostring(getConfig("muted_color", "")),
			border = tostring(getConfig("border_color", "")),
			card = tostring(getConfig("card_color", "")),
			event = tostring(getConfig("event_color", "")),
			background = tostring(getConfig("background_color", "")),
		}
	end

	local now = calendar.nowMs()
	local date = calendar.localDate(now)
	self.viewYear = date.year
	self.viewMonth = date.month
	self.selectedKey = calendar.dayKey(now)

	self.presetCache = {}
	local eventCache = {
		ready = false,
		at = 0,
		events = nil,
		raw = nil,
		rawAt = 0,
		fromMs = nil,
		toMs = nil,
	}
	local fileCache = { path = nil, stamp = nil, doc = nil, err = nil }
	local inlineCache = { raw = nil, doc = nil, err = nil }
	local scanDoc = nil
	local scanUnbounded = false

	local DAY_MS = 86400000

	-- A layout that asks for the "all" or "next" agenda scope needs every
	-- future event, not just the visible window. Scan once per document.
	local function docHasUnboundedAgenda(doc)
		if doc == nil then
			return false
		end
		if doc == scanDoc then
			return scanUnbounded
		end
		local unbounded = false
		local function walk(node)
			if type(node) ~= "table" then
				return
			end
			if (node.type == "agenda" or node.type == "events") and (node.scope == "all" or node.scope == "next") then
				unbounded = true
				return
			end
			for _, child in ipairs(node.items or {}) do
				walk(child)
			end
		end
		for _, node in ipairs(doc.items or {}) do
			walk(node)
		end
		scanDoc = doc
		scanUnbounded = unbounded
		return unbounded
	end

	-- Events the rendered document can actually show: the visible month plus a
	-- week of grid padding, the upcoming window from settings, and (for the
	-- selected day) the current day. Everything else is dropped before
	-- normalize() so the callback stays inside the host's CPU budget.
	local function eventWindow(now, doc)
		local fromMs = calendar.startOfDay(self.viewYear, self.viewMonth, 1) - 7 * DAY_MS
		local todayStart = calendar.startOfDayMs(now)
		if todayStart - DAY_MS < fromMs then
			fromMs = todayStart - DAY_MS
		end

		local nextYear, nextMonth = self.viewYear, self.viewMonth + 1
		if nextMonth > 12 then
			nextMonth = 1
			nextYear = nextYear + 1
		end
		local toMs = calendar.startOfDay(nextYear, nextMonth, 1) + 7 * DAY_MS
		local upcomingTo = todayStart + (self.daysAhead + 1) * DAY_MS
		if upcomingTo > toMs then
			toMs = upcomingTo
		end
		if docHasUnboundedAgenda(doc) then
			toMs = nil
		end
		return fromMs, toMs
	end

	local function currentFileStamp(path)
		if not noctalia.fileInfo then
			return "unknown"
		end
		local info = noctalia.fileInfo(path)
		if not info then
			return "missing"
		end
		return tostring(info.mtime) .. ":" .. tostring(info.size)
	end

	local function loadPreset(name)
		if self.presetCache[name] ~= nil then
			return self.presetCache[name].doc, self.presetCache[name].err
		end

		local raw, readError = noctalia.readFile("presets/" .. name .. ".json")
		if not raw then
			local fallback = layout.normalize(FALLBACK_LAYOUT)
			self.presetCache[name] = { doc = fallback, err = nil }
			if noctalia.log then
				noctalia.log("gcal: could not read preset '" .. name .. "': " .. tostring(readError))
			end
			return fallback, nil
		end

		local doc, layoutError = decodeLayout(raw)
		if not doc then
			local fallback = layout.normalize(FALLBACK_LAYOUT)
			self.presetCache[name] = { doc = fallback, err = nil }
			if noctalia.log then
				noctalia.log("gcal: invalid preset '" .. name .. "': " .. tostring(layoutError))
			end
			return fallback, nil
		end

		self.presetCache[name] = { doc = doc, err = nil }
		return doc, nil
	end

	function self:loadDoc()
		if trim(self.layoutJson) ~= "" then
			if inlineCache.raw ~= self.layoutJson then
				inlineCache.raw = self.layoutJson
				inlineCache.doc, inlineCache.err = decodeLayout(self.layoutJson)
			end
			return inlineCache.doc, inlineCache.err
		end

		if trim(self.layoutFile) ~= "" then
			local path = self.layoutFile
			if path:sub(1, 1) == "~" and noctalia.expandPath then
				path = noctalia.expandPath(path)
			end
			local stamp = currentFileStamp(path)
			if fileCache.path ~= path or fileCache.stamp ~= stamp then
				fileCache.path = path
				fileCache.stamp = stamp
				local raw, readError = noctalia.readFile(path)
				if not raw then
					fileCache.doc = nil
					fileCache.err = "Could not read layout file: " .. tostring(readError)
				else
					fileCache.doc, fileCache.err = decodeLayout(raw)
				end
			end
			return fileCache.doc, fileCache.err
		end

		if self.preset == "custom" then
			return nil, "Custom layout needs layout_file or layout_json."
		end

		local name = self.preset
		if name == "" then
			name = "month"
		end
		return loadPreset(name)
	end

	local function collectEvents(force, doc)
		local now = calendar.nowMs()
		local refreshMs = self.refreshSeconds * 1000
		local fromMs, toMs = eventWindow(now, doc)
		local sameWindow = eventCache.fromMs == fromMs and eventCache.toMs == toMs
		if not force and eventCache.ready and sameWindow and (now - eventCache.at) < refreshMs then
			return eventCache.events
		end

		local raw
		if not force and eventCache.raw ~= nil and (now - eventCache.rawAt) < refreshMs then
			raw = eventCache.raw
		else
			-- The host rebuilds one Lua table per event on every call, so keep
			-- the snapshot for refreshSeconds instead of fetching per render.
			raw = noctalia.calendarEvents()
			eventCache.raw = raw
			eventCache.rawAt = now
		end

		if raw == nil then
			-- Not synced yet: don't cache "unknown", retry on the next render.
			eventCache.ready = false
			eventCache.events = nil
			return nil
		end

		eventCache.at = now
		eventCache.ready = true
		eventCache.fromMs = fromMs
		eventCache.toMs = toMs
		local visible = calendar.prefilter(raw, fromMs, toMs)
		local events = calendar.normalize(visible)
		if events == nil then
			eventCache.events = {}
			return eventCache.events
		end
		eventCache.events = calendar.filter(events, self.include, self.exclude) or {}
		return eventCache.events
	end

	local function syncSelectionToView()
		local today = calendar.localDate(calendar.nowMs())
		if today.year == self.viewYear and today.month == self.viewMonth then
			self.selectedKey = calendar.keyFromParts(today.year, today.month, today.day)
		else
			self.selectedKey = calendar.keyFromParts(self.viewYear, self.viewMonth, 1)
		end
	end

	function self:prevMonth()
		self.viewMonth = self.viewMonth - 1
		if self.viewMonth < 1 then
			self.viewMonth = 12
			self.viewYear = self.viewYear - 1
		end
		syncSelectionToView()
		self:render()
	end

	function self:nextMonth()
		self.viewMonth = self.viewMonth + 1
		if self.viewMonth > 12 then
			self.viewMonth = 1
			self.viewYear = self.viewYear + 1
		end
		syncSelectionToView()
		self:render()
	end

	function self:today(force)
		local date = calendar.localDate(calendar.nowMs())
		self.viewYear = date.year
		self.viewMonth = date.month
		self.selectedKey = calendar.keyFromParts(date.year, date.month, date.day)
		self:render(force)
	end

	function self:selectDay(key)
		local year, month = calendar.parseKey(key)
		if not year then
			return
		end
		self.viewYear = year
		self.viewMonth = month
		self.selectedKey = key
		self:render()
	end

	function self:buildActions()
		local actions = {}

		actions.prevMonth = function()
			self:prevMonth()
		end
		actions.nextMonth = function()
			self:nextMonth()
		end
		actions.today = function()
			self:today()
		end
		actions.selectDay = function(key)
			self:selectDay(key)
		end
		actions.refresh = function()
			self:render(true)
		end
		actions.openSettings = function()
			if noctalia.openSettings then
				noctalia.openSettings()
			end
		end
		actions.openPanel = function()
			noctalia.togglePanel(M.PANEL_ID)
		end
		actions.closePanel = function()
			if self.close then
				self.close()
			end
		end
		actions.openEvent = function(url, context)
			if type(url) ~= "string" or url == "" then
				url = context and context.event and context.event.url or ""
			end
			calendar.openUrl(url)
		end

		return actions
	end

	function self:render(force)
		local doc, layoutError = self:loadDoc()
		local events = collectEvents(force, doc)
		local actions = self:buildActions()

		if not doc then
			local errorContext = layout.context({
				host = self.host,
				now = calendar.nowMs(),
				events = events,
				viewYear = self.viewYear,
				viewMonth = self.viewMonth,
				selectedKey = self.selectedKey,
				weekStart = self.weekStart,
				daysAhead = self.daysAhead,
				hidePast = self.hidePast,
				showAllDay = self.showAllDay,
				maxEvents = self.maxEvents,
				timePattern = self.timePattern,
				datePattern = self.datePattern,
				doc = layout.applyColors(layout.defaultDoc(), self.colors),
				actions = actions,
			})
			if self.renderTree then
				self.renderTree(layout.errorTree(layoutError or "Invalid layout", errorContext))
			end
			return
		end

		local renderDoc = layout.applyColors(doc, self.colors)
		local context = layout.context({
			host = self.host,
			now = calendar.nowMs(),
			events = events,
			viewYear = self.viewYear,
			viewMonth = self.viewMonth,
			selectedKey = self.selectedKey,
			weekStart = self.weekStart,
			daysAhead = self.daysAhead,
			hidePast = self.hidePast,
			showAllDay = self.showAllDay,
			maxEvents = self.maxEvents,
			timePattern = self.timePattern,
			datePattern = self.datePattern,
			doc = renderDoc,
			actions = actions,
		})

		local ok, tree = pcall(layout.render, renderDoc, context)
		if not ok then
			if noctalia.log then
				noctalia.log("gcal: layout render failed: " .. tostring(tree))
			end
			tree = layout.errorTree(tostring(tree), context)
		end

		if self.renderTree then
			self.renderTree(tree)
		end
	end

	return self
end

return M
