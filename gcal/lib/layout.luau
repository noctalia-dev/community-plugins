--!nonstrict
-- Declarative layout engine for the Google Calendar plugin.
--
-- A layout document is plain JSON (or a Luau table) that is translated into a
-- Noctalia ui.* tree. Everything the user sees is composed from the nodes in
-- this file, which is what makes the widget fully re-arrangeable from settings.

local calendar = require("./calendar.luau")

local M = {}

local DEFAULT_COLORS = {
	text = "on_surface",
	muted = "on_surface_variant",
	accent = "primary",
	event = "primary",
	border = "outline_variant/0.25",
	card = "surface_container/0.55",
}

local function tr(key, subst)
	if noctalia and noctalia.tr then
		return noctalia.tr(key, subst)
	end
	return key
end

local function trp(key, count, subst)
	if noctalia and noctalia.trp then
		return noctalia.trp(key, count, subst)
	end
	return tr(key, subst)
end

local function copyTable(source)
	local out = {}
	for key, value in pairs(source or {}) do
		out[key] = value
	end
	return out
end

local function numeric(value, fallback)
	local number = tonumber(value)
	if number == nil then
		return fallback
	end
	return number
end

local function setNumber(out, source, key)
	local value = numeric(source[key], nil)
	if value ~= nil then
		out[key] = value
	end
end

local function setValue(out, source, key)
	if source[key] ~= nil then
		out[key] = source[key]
	end
end

function M.lookup(context, path)
	local value = context
	for part in tostring(path or ""):gmatch("[^%.]+") do
		if type(value) ~= "table" then
			return nil
		end
		value = value[part]
	end
	return value
end

function M.interpolate(text, context)
	if type(text) ~= "string" then
		return text
	end
	return (text:gsub("{{%s*([%w_%.%-]+)%s*}}", function(path)
		local value = M.lookup(context, path)
		if value == nil then
			return ""
		end
		if type(value) == "table" then
			return ""
		end
		return tostring(value)
	end))
end

function M.truthy(value, context)
	if type(value) == "string" then
		local resolved = M.interpolate(value, context)
		return resolved ~= "" and resolved ~= "false" and resolved ~= "0" and resolved ~= "nil"
	end
	return value == true
end

function M.colorByName(name, context)
	local colors = (context.doc and context.doc.colors) or {}
	local value = colors[name]
	if type(value) == "string" and value ~= "" then
		return value
	end
	if name == "accent" then
		return "primary"
	elseif name == "text" then
		return "on_surface"
	elseif name == "muted" then
		return "on_surface_variant"
	elseif name == "border" then
		return "outline_variant/0.25"
	elseif name == "card" then
		return "surface_container/0.55"
	elseif name == "event" then
		return "primary"
	end
	return "on_surface"
end

function M.resolveColor(value, context)
	if type(value) ~= "string" or value == "" then
		return nil
	end
	if value:find("{{", 1, true) then
		value = M.interpolate(value, context)
	end
	if value == "" or value == "none" or value == "transparent" then
		return nil
	end

	local name, alpha = value:match("^%$(%w+)/(.+)$")
	if name then
		return M.colorByName(name, context) .. "/" .. alpha
	end
	name = value:match("^%$(%w+)$")
	if name then
		return M.colorByName(name, context)
	end
	return value
end

function M.defaultDoc()
	return {
		version = 1,
		width = 380,
		padding = 16,
		gap = 12,
		radius = 18,
		colors = copyTable(DEFAULT_COLORS),
		items = {},
	}
end

-- Apply the user's colour settings on top of a layout document without
-- mutating the cached source document. Empty values keep the theme/preset.
-- `overrides` uses the layout slot names (accent, text, muted, border, card,
-- event) plus `background` for the root surface.
function M.applyColors(doc, overrides)
	if type(doc) ~= "table" or type(overrides) ~= "table" then
		return doc
	end

	local hasOverride = false
	for _, value in pairs(overrides) do
		if type(value) == "string" and value ~= "" then
			hasOverride = true
			break
		end
	end
	if not hasOverride then
		return doc
	end

	local out = copyTable(doc)
	out.colors = copyTable(doc.colors or DEFAULT_COLORS)
	for _, slot in ipairs({ "accent", "text", "muted", "border", "card", "event" }) do
		local value = overrides[slot]
		if type(value) == "string" and value ~= "" then
			out.colors[slot] = value
		end
	end
	if type(overrides.background) == "string" and overrides.background ~= "" then
		out.fill = overrides.background
	end
	if type(overrides.border) == "string" and overrides.border ~= "" then
		out.border = overrides.border
	end
	return out
end

function M.normalize(doc)
	if type(doc) ~= "table" then
		return nil, "layout must be a JSON object"
	end
	if type(doc.items) ~= "table" then
		return nil, "layout.items must be an array of nodes"
	end

	local out = copyTable(doc)
	out.colors = copyTable(DEFAULT_COLORS)
	for key, value in pairs(doc.colors or {}) do
		out.colors[key] = value
	end
	out.width = numeric(doc.width, 380)
	out.padding = numeric(doc.padding, 16)
	out.gap = numeric(doc.gap, 12)
	out.radius = numeric(doc.radius, 18)
	if doc.fill == "none" or doc.fill == "transparent" then
		out.fill = nil
	end
	return out
end

function M.eventCountText(count)
	return trp("calendar.event_count", count, { n = count })
end

local function baseProps(node, context)
	local props = {}
	for _, key in ipairs({
		"width",
		"height",
		"minWidth",
		"minHeight",
		"flexGrow",
		"opacity",
		"translateX",
		"translateY",
		"scale",
		"scaleX",
		"scaleY",
		"rotation",
	}) do
		setNumber(props, node, key)
	end
	if node.key ~= nil then
		props.key = tostring(node.key)
	end
	if node.tooltip ~= nil then
		props.tooltip = M.interpolate(tostring(node.tooltip), context)
	end
	return props
end

local function makeClick(node, context)
	if node.action == nil or tostring(node.action) == "" then
		return nil
	end
	local action = tostring(node.action)
	local argument = node.actionArg
	return function()
		local handler = context.actions and context.actions[action]
		if not handler then
			return
		end
		local resolved = argument
		if type(argument) == "string" then
			resolved = M.interpolate(argument, context)
		end
		handler(resolved, context)
	end
end

local function containerProps(node, context)
	local props = baseProps(node, context)
	for _, key in ipairs({
		"gap",
		"padding",
		"paddingH",
		"paddingV",
		"align",
		"justify",
		"radius",
		"borderWidth",
		"clip",
	}) do
		setValue(props, node, key)
	end
	setNumber(props, node, "gap")
	setNumber(props, node, "padding")
	setNumber(props, node, "paddingH")
	setNumber(props, node, "paddingV")
	setNumber(props, node, "radius")
	setNumber(props, node, "borderWidth")
	props.fill = M.resolveColor(node.fill, context)
	props.border = M.resolveColor(node.border, context)
	props.onClick = makeClick(node, context)
	return props
end

function M.children(node, context)
	local out = {}
	for _, child in ipairs(node.items or {}) do
		local built = M.node(child, context)
		if built then
			out[#out + 1] = built
		end
	end
	return out
end

local function buildLabel(node, context)
	local props = baseProps(node, context)
	props.text = M.interpolate(node.text or "", context)
	setValue(props, node, "fontWeight")
	setValue(props, node, "fontFamily")
	setValue(props, node, "baseline")
	setValue(props, node, "textAlign")
	setNumber(props, node, "fontSize")
	setNumber(props, node, "maxWidth")
	setNumber(props, node, "maxLines")
	props.color = M.resolveColor(node.color, context) or M.resolveColor("$text", context)
	return ui.label(props)
end

local function buildGlyph(node, context)
	local props = baseProps(node, context)
	props.name = node.name or "circle"
	props.size = numeric(node.size, 14)
	props.color = M.resolveColor(node.color, context) or M.resolveColor("$text", context)
	return ui.glyph(props)
end

local function buildSeparator(node, context)
	local props = baseProps(node, context)
	props.thickness = numeric(node.thickness, 1)
	props.spacing = numeric(node.spacing, 8)
	props.orientation = node.orientation or "horizontal"
	props.color = M.resolveColor(node.color, context) or M.resolveColor("$border", context)
	return ui.separator(props)
end

local function buildBox(node, context)
	local props = baseProps(node, context)
	setValue(props, node, "softness")
	setNumber(props, node, "radius")
	setNumber(props, node, "borderWidth")
	props.fill = M.resolveColor(node.fill, context) or M.resolveColor("$card", context)
	props.border = M.resolveColor(node.border, context)
	props.onClick = makeClick(node, context)
	return ui.box(props, M.children(node, context))
end

local function buildButton(node, context)
	local props = baseProps(node, context)
	if node.text ~= nil then
		props.text = M.interpolate(tostring(node.text), context)
	elseif node.label ~= nil then
		props.text = M.interpolate(tostring(node.label), context)
	end
	if node.glyph ~= nil and node.glyph ~= "" then
		props.glyph = node.glyph
	end
	setValue(props, node, "variant")
	setValue(props, node, "contentAlign")
	setValue(props, node, "controlSize")
	setValue(props, node, "enabled")
	setValue(props, node, "selected")
	setNumber(props, node, "fontSize")
	setNumber(props, node, "glyphSize")
	if node.tooltip ~= nil then
		props.tooltip = M.interpolate(tostring(node.tooltip), context)
	end
	props.onClick = makeClick(node, context)
	return ui.button(props)
end

local function buildImage(node, context)
	if node.path == nil or node.path == "" then
		return nil
	end
	local props = baseProps(node, context)
	props.path = node.path
	setValue(props, node, "fit")
	setNumber(props, node, "radius")
	setNumber(props, node, "borderWidth")
	props.border = M.resolveColor(node.border, context)
	props.onClick = makeClick(node, context)
	return ui.image(props)
end

local function buildEventDots(node, context)
	local count = numeric(M.interpolate(tostring(node.count or 0), context), 0)
	local maximum = numeric(node.max, 3)
	local size = numeric(node.size, 4)
	local gap = numeric(node.gap, 3)
	local color = M.resolveColor(node.color or "$accent", context)
	local children = {}
	local total = math.max(0, math.min(count, maximum))
	for index = 1, total do
		children[#children + 1] = ui.box({
			key = "dot-" .. index,
			width = size,
			height = size,
			radius = size,
			fill = color,
		})
	end
	return ui.row({
		key = node.key and tostring(node.key) or "event-dots",
		gap = gap,
		height = size,
		align = "center",
		justify = "center",
	}, children)
end

local function buildMonthNav(node, context)
	local view = context.view
	local title
	if node.title ~= nil then
		title = M.interpolate(tostring(node.title), context)
	else
		title = calendar.format(view.startMs, node.titleFormat or "%B %Y")
	end

	local subtitle = nil
	if node.subtitle ~= nil then
		subtitle = M.interpolate(tostring(node.subtitle), context)
	elseif node.subtitleFormat ~= nil and tostring(node.subtitleFormat) ~= "" then
		subtitle = calendar.format(view.startMs, tostring(node.subtitleFormat))
	elseif node.showEventCount == true then
		subtitle = M.eventCountText(view.event_count)
	end

	local children = {}
	if node.showPrev ~= false then
		children[#children + 1] = ui.button({
			key = "month-prev",
			glyph = node.prevGlyph or "chevron-left",
			variant = node.buttonVariant or "ghost",
			controlSize = "sm",
			tooltip = context.tr.prev_month,
			onClick = function()
				if context.actions.prevMonth then
					context.actions.prevMonth()
				end
			end,
		})
	end

	local textChildren = {
		ui.label({
			key = "month-title",
			text = title,
			fontSize = numeric(node.titleFontSize, 17),
			fontWeight = node.titleWeight or "bold",
			color = M.resolveColor(node.titleColor, context) or M.resolveColor("$text", context),
			textAlign = "center",
			maxLines = 1,
		}),
	}
	if subtitle and subtitle ~= "" then
		textChildren[#textChildren + 1] = ui.label({
			key = "month-subtitle",
			text = subtitle,
			fontSize = numeric(node.subtitleFontSize, 11),
			color = M.resolveColor(node.subtitleColor, context) or M.resolveColor("$muted", context),
			textAlign = "center",
			maxLines = 1,
		})
	end
	children[#children + 1] = ui.column({
		key = "month-heading",
		flexGrow = 1,
		gap = numeric(node.titleGap, 1),
		align = "center",
		justify = "center",
	}, textChildren)

	if node.showNext ~= false then
		children[#children + 1] = ui.button({
			key = "month-next",
			glyph = node.nextGlyph or "chevron-right",
			variant = node.buttonVariant or "ghost",
			controlSize = "sm",
			tooltip = context.tr.next_month,
			onClick = function()
				if context.actions.nextMonth then
					context.actions.nextMonth()
				end
			end,
		})
	end

	if node.showToday ~= false then
		local todayButton = {
			key = "month-today",
			variant = node.todayVariant or "outline",
			controlSize = "sm",
			tooltip = context.tr.today,
			onClick = function()
				if context.actions.today then
					context.actions.today()
				end
			end,
		}
		if node.todayGlyph ~= nil and node.todayGlyph ~= "" then
			todayButton.glyph = node.todayGlyph
		else
			todayButton.text = M.interpolate(node.todayText or context.tr.today, context)
		end
		children[#children + 1] = ui.button(todayButton)
	end

	return ui.row({
		key = node.key and tostring(node.key) or "month-nav",
		gap = numeric(node.gap, 4),
		align = "center",
		justify = "space_between",
	}, children)
end

local function dayContext(context, day)
	local dateText = calendar.format(calendar.startOfDay(day.year, day.month, day.day), context.datePattern)
	local child = copyTable(context)
	child.day = {
		key = day.key,
		number = day.day,
		day = day.day,
		month = day.month,
		year = day.year,
		date = dateText,
		weekday = day.weekday,
		wday = day.wday,
		inMonth = day.inMonth,
		isToday = day.isToday,
		isSelected = day.key == context.selectedKey,
		events = #(day.events or {}),
		hasEvents = #(day.events or {}) > 0,
	}
	return child
end

local function buildDayCell(day, node, context)
	local cellContext = dayContext(context, day)
	local selected = cellContext.day.isSelected
	local isWeekend = day.wday == 1 or day.wday == 7

	local fill = nil
	if selected then
		fill = node.selectedFill or "$accent/0.28"
	elseif day.isToday then
		fill = node.todayFill or "$accent/0.16"
	elseif node.cellFillColor ~= nil then
		fill = M.resolveColor(node.cellFillColor, cellContext)
	end

	local color
	if not day.inMonth then
		color = node.otherMonthColor or "$muted/0.5"
	elseif selected or day.isToday then
		color = node.todayColor or "$accent"
	elseif isWeekend and node.weekendColor ~= nil then
		color = node.weekendColor
	else
		color = node.dayColor or "$text"
	end

	local border = nil
	if node.cellBorderColor ~= nil then
		border = M.resolveColor(node.cellBorderColor, cellContext)
	end

	local content = {}
	if type(node.cellItems) == "table" then
		content = M.children({ items = node.cellItems }, cellContext)
	else
		content[#content + 1] = ui.label({
			key = "day-number",
			text = tostring(day.day),
			fontSize = numeric(node.dayFontSize, 13),
			fontWeight = (selected or day.isToday) and "bold" or (node.dayWeight or "regular"),
			color = M.resolveColor(color, cellContext),
			textAlign = "center",
			maxLines = 1,
		})
		if node.showEventDots ~= false then
			local dots = {}
			local count = math.min(#(day.events or {}), numeric(node.maxDots, 3))
			local dotSize = numeric(node.eventDotSize, 4)
			for index = 1, count do
				dots[#dots + 1] = ui.box({
					key = "dot-" .. index,
					width = dotSize,
					height = dotSize,
					radius = dotSize,
					fill = M.resolveColor(node.eventDotColor or "$accent", cellContext),
				})
			end
			content[#content + 1] = ui.row({
				key = "day-dots",
				gap = numeric(node.eventDotGap, 2),
				height = dotSize,
				align = "center",
				justify = "center",
			}, dots)
		end
	end

	local cellHeight = numeric(node.cellHeight, 38)
	local props = {
		key = day.key,
		flexGrow = 1,
		minHeight = cellHeight,
		gap = numeric(node.cellGapInside, 2),
		paddingV = numeric(node.cellPaddingV, 3),
		align = "center",
		justify = "center",
		radius = numeric(node.cellRadius, 8),
		fill = M.resolveColor(fill, cellContext),
		opacity = day.inMonth and 1 or numeric(node.otherMonthOpacity, 0.55),
	}
	-- Uniform cells by default: the day number and dots must not change the
	-- cell size when a day has more events. `cellHeightFixed: false` restores
	-- content-driven growth for custom `cellItems`.
	if node.cellHeightFixed ~= false then
		props.height = cellHeight
	end

	if border then
		props.border = border
		props.borderWidth = numeric(node.cellBorderWidth, 1)
	end

	if not day.inMonth and node.showOtherDays == false then
		props.onClick = nil
	else
		props.onClick = function()
			if context.actions.selectDay then
				context.actions.selectDay(day.key)
			end
		end
	end

	if node.cellTooltip ~= nil then
		props.tooltip = M.interpolate(tostring(node.cellTooltip), cellContext)
	end

	return ui.column(props, content)
end

local function buildMonthGrid(node, context)
	local weekStart = node.weekStart or context.weekStart or "monday"
	local startIndex = calendar.weekStartIndex(weekStart)
	local showWeekNumbers = node.showWeekNumbers == true

	local rows = {}

	if node.showWeekdays ~= false then
		local header = {}
		if showWeekNumbers then
			header[#header + 1] = ui.column({
				key = "week-number-spacer",
				width = numeric(node.weekNumberWidth, 22),
			}, {})
		end
		for index = 0, 6 do
			local weekdayIndex = ((startIndex - 1 + index) % 7) + 1
			local label
			if type(node.weekdayLabels) == "table" and node.weekdayLabels[index + 1] ~= nil then
				label = tostring(node.weekdayLabels[index + 1])
			else
				label = calendar.format(os.time({
					year = 2024,
					month = 1,
					day = 7 + (weekdayIndex - 1),
					hour = 12,
				}) * 1000, node.weekdayFormat or "%a")
			end
			header[#header + 1] = ui.column({
				key = "weekday-" .. index,
				flexGrow = 1,
				align = "center",
			}, {
				ui.label({
					text = label,
					fontSize = numeric(node.weekdayFontSize, 10),
					fontWeight = node.weekdayWeight or "medium",
					color = M.resolveColor(node.weekdayColor or "$muted", context),
					textAlign = "center",
					maxLines = 1,
				}),
			})
		end
		rows[#rows + 1] = ui.row({
			key = "weekday-row",
			gap = numeric(node.cellGap, 2),
			align = "center",
		}, header)
	end

	local weeks = calendar.monthGrid(context.view.year, context.view.month, weekStart, context.events)
	for weekIndex, week in ipairs(weeks) do
		local cells = {}
		if showWeekNumbers then
			cells[#cells + 1] = ui.label({
				key = "week-" .. weekIndex .. "-number",
				text = week.weekNumber or "",
				width = numeric(node.weekNumberWidth, 22),
				fontSize = numeric(node.weekNumberFontSize, 9),
				color = M.resolveColor(node.weekNumberColor or "$muted", context),
				textAlign = "center",
			})
		end
		for _, day in ipairs(week.cells) do
			cells[#cells + 1] = buildDayCell(day, node, context)
		end
		rows[#rows + 1] = ui.row({
			key = "week-" .. weekIndex,
			gap = numeric(node.cellGap, 2),
			align = "stretch",
		}, cells)
	end

	return ui.column({
		key = node.key and tostring(node.key) or "month-grid",
		gap = numeric(node.rowGap, 2),
		align = "stretch",
	}, rows)
end

local function defaultAgendaItem(event, eventContext, node)
	local eventView = eventContext.event
	local children = {}

	if node.showColorBar ~= false then
		children[#children + 1] = ui.box({
			key = "event-color",
			width = numeric(node.colorBarWidth, 4),
			height = numeric(node.colorBarHeight, 30),
			radius = numeric(node.colorBarRadius, 2),
			fill = eventView.color,
		})
	end

	local lines = {
		ui.label({
			key = "event-title",
			text = eventView.title,
			fontSize = numeric(node.titleFontSize, 13),
			fontWeight = node.titleWeight or "medium",
			color = eventView.isNow and M.resolveColor("$accent", eventContext) or M.resolveColor(node.titleColor, eventContext),
			maxLines = numeric(node.titleMaxLines, 1),
		}),
	}

	local meta = {}
	if node.showTime ~= false then
		meta[#meta + 1] = ui.label({
			key = "event-time",
			text = eventView.timeRange,
			fontSize = numeric(node.metaFontSize, 10),
			color = M.resolveColor(node.metaColor or "$muted", eventContext),
			maxLines = 1,
		})
	end
	if node.showCalendar ~= false and eventView.calendar ~= "" then
		meta[#meta + 1] = ui.label({
			key = "event-calendar",
			text = eventView.calendar,
			fontSize = numeric(node.metaFontSize, 10),
			color = M.resolveColor(node.metaColor or "$muted", eventContext),
			maxLines = 1,
		})
	end
	if #meta > 0 then
		lines[#lines + 1] = ui.row({
			key = "event-meta",
			gap = numeric(node.metaGap, 6),
			align = "center",
		}, meta)
	end

	if node.showLocation == true and eventView.location ~= "" then
		lines[#lines + 1] = ui.label({
			key = "event-location",
			text = eventView.location,
			fontSize = numeric(node.locationFontSize, 10),
			color = M.resolveColor(node.locationColor or "$muted", eventContext),
			maxLines = 1,
		})
	end

	children[#children + 1] = ui.column({
		key = "event-body",
		flexGrow = 1,
		gap = numeric(node.lineGap, 1),
		align = "stretch",
	}, lines)

	if node.showUrlGlyph ~= false and eventView.url ~= "" then
		children[#children + 1] = ui.glyph({
			key = "event-link",
			name = "external-link",
			size = numeric(node.urlGlyphSize, 12),
			color = M.resolveColor("$muted", eventContext),
		})
	end

	local props = {
		key = "event-" .. tostring(eventContext.index),
		gap = numeric(node.itemGap, 8),
		paddingV = numeric(node.itemPaddingV, 3),
		paddingH = numeric(node.itemPaddingH, 4),
		radius = numeric(node.itemRadius, 6),
		align = "center",
	}
	if node.itemFill ~= nil then
		props.fill = M.resolveColor(node.itemFill, eventContext)
	end
	if eventView.url ~= "" then
		props.onClick = function()
			calendar.openUrl(eventView.url)
		end
		props.tooltip = eventContext.tr.open_event
	end

	return ui.row(props, children)
end

local function buildAgenda(node, context)
	local scope = node.scope or "upcoming"
	local hidePast = context.hidePast
	if node.hidePast ~= nil then
		hidePast = node.hidePast == true
	end
	local showAllDay = context.showAllDay
	if node.showAllDay ~= nil then
		showAllDay = node.showAllDay == true
	end
	local events = calendar.select(context.events, scope, {
		now = context.nowMs,
		viewYear = context.view.year,
		viewMonth = context.view.month,
		selectedKey = context.selectedKey,
		daysAhead = numeric(node.daysAhead, context.daysAhead),
		hidePast = hidePast,
		showAllDay = showAllDay,
		limit = numeric(node.limit, context.maxEvents),
	})

	local items = {}
	if context.events == nil then
		items[#items + 1] = ui.label({
			key = "agenda-pending",
			text = M.interpolate(node.pendingText or context.tr.syncing, context),
			fontSize = numeric(node.emptyFontSize, 11),
			color = M.resolveColor(node.emptyColor or "$muted", context),
			textAlign = "center",
			maxLines = 2,
		})
	elseif #events == 0 then
		items[#items + 1] = ui.label({
			key = "agenda-empty",
			text = M.interpolate(node.emptyText or context.tr.no_events, context),
			fontSize = numeric(node.emptyFontSize, 11),
			color = M.resolveColor(node.emptyColor or "$muted", context),
			textAlign = "center",
			maxLines = 2,
		})
	else
		local previousDay = nil
		for index, event in ipairs(events) do
			local dayKey = calendar.dayKey(event.startMs)
			if node.groupByDay == true and node.showDayHeaders ~= false and dayKey ~= previousDay then
				previousDay = dayKey
				if index > 1 and node.separatorBetweenDays == true then
					items[#items + 1] = ui.separator({
						key = "day-separator-" .. index,
						spacing = numeric(node.separatorSpacing, 5),
						color = M.resolveColor(node.separatorColor or "$border", context),
					})
				end
				items[#items + 1] = ui.label({
					key = "day-header-" .. dayKey,
					text = calendar.format(event.startMs, node.dayHeaderFormat or context.datePattern),
					fontSize = numeric(node.dayHeaderFontSize, 11),
					fontWeight = node.dayHeaderWeight or "bold",
					color = M.resolveColor(node.dayHeaderColor or "$text", context),
					maxLines = 1,
				})
			end

			local eventContext = copyTable(context)
			eventContext.index = index
			eventContext.event = calendar.eventView(event, {
				now = context.nowMs,
				timePattern = context.timePattern,
				datePattern = context.datePattern,
				fallbackColor = context.doc and context.doc.colors and context.doc.colors.event or "primary",
			})

			local item
			if type(node.item) == "table" then
				item = M.node({
					type = "column",
					key = "event-wrapper-" .. index,
					items = node.item,
					action = event.url ~= "" and "openEvent" or nil,
					tooltip = event.url ~= "" and context.tr.open_event or nil,
				}, eventContext)
			else
				item = defaultAgendaItem(event, eventContext, node)
			end
			if item then
				items[#items + 1] = item
			end
		end
	end

	if node.scroll == true then
		return ui.scroll({
			key = node.key and tostring(node.key) or "agenda-scroll",
			height = numeric(node.height, 240),
			gap = numeric(node.gap, 4),
			flexGrow = numeric(node.flexGrow, 1),
		}, items)
	end

	local props = {
		key = node.key and tostring(node.key) or "agenda",
		gap = numeric(node.gap, 4),
		align = "stretch",
	}
	if numeric(node.height, 0) > 0 then
		props.height = numeric(node.height)
	end
	props.flexGrow = numeric(node.flexGrow, nil)

	return ui.column(props, items)
end

function M.node(node, context)
	if type(node) ~= "table" then
		return nil
	end
	if node.visible ~= nil and not M.truthy(node.visible, context) then
		return nil
	end

	local kind = node.type
	if kind == "divider" then
		kind = "separator"
	elseif kind == "events" then
		kind = "agenda"
	end

	if kind == "row" or kind == "column" or kind == "scroll" then
		return ui[kind](containerProps(node, context), M.children(node, context))
	elseif kind == "label" then
		return buildLabel(node, context)
	elseif kind == "glyph" then
		return buildGlyph(node, context)
	elseif kind == "separator" then
		return buildSeparator(node, context)
	elseif kind == "spacer" then
		return ui.spacer({ flexGrow = numeric(node.flexGrow, 1) })
	elseif kind == "box" then
		return buildBox(node, context)
	elseif kind == "button" then
		return buildButton(node, context)
	elseif kind == "image" then
		return buildImage(node, context)
	elseif kind == "eventDots" then
		return buildEventDots(node, context)
	elseif kind == "monthNav" then
		return buildMonthNav(node, context)
	elseif kind == "monthGrid" then
		return buildMonthGrid(node, context)
	elseif kind == "agenda" then
		return buildAgenda(node, context)
	end

	if noctalia and noctalia.log then
		noctalia.log("gcal: unknown layout node type '" .. tostring(kind) .. "'")
	end
	return nil
end

function M.context(options)
	options = options or {}
	local now = tonumber(options.now) or calendar.nowMs()
	local viewYear = tonumber(options.viewYear) or calendar.localDate(now).year
	local viewMonth = tonumber(options.viewMonth) or calendar.localDate(now).month
	local selectedKey = options.selectedKey or calendar.dayKey(now)
	local events = options.events
	local timePattern = options.timePattern or "%H:%M"
	local datePattern = options.datePattern or "%A, %d %B"
	local viewStart = calendar.startOfDay(viewYear, viewMonth, 1)
	local todayDate = calendar.localDate(now)
	local todayKey = calendar.dayKey(now)

	local selectedYear, selectedMonth, selectedDay = calendar.parseKey(selectedKey)
	local selected = nil
	if selectedYear then
		selected = {
			key = selectedKey,
			year = selectedYear,
			month = selectedMonth,
			day = selectedDay,
			date = calendar.format(calendar.startOfDay(selectedYear, selectedMonth, selectedDay), datePattern),
			weekday = calendar.format(calendar.startOfDay(selectedYear, selectedMonth, selectedDay), "%A"),
		}
	end

	local context = {
		doc = options.doc,
		host = options.host or "desktop",
		nowMs = now,
		weekStart = options.weekStart or "monday",
		daysAhead = numeric(options.daysAhead, 30),
		hidePast = options.hidePast ~= false,
		showAllDay = options.showAllDay ~= false,
		maxEvents = numeric(options.maxEvents, 8),
		timePattern = timePattern,
		datePattern = datePattern,
		events = events,
		dayMap = nil,
		selectedKey = selectedKey,
		selected = selected,
		today = {
			key = todayKey,
			year = todayDate.year,
			month = todayDate.month,
			day = todayDate.day,
			date = calendar.format(now, datePattern),
			time = calendar.format(now, timePattern),
			weekday = calendar.format(now, "%A"),
		},
		view = {
			year = viewYear,
			month = viewMonth,
			startMs = viewStart,
			title = calendar.format(viewStart, "%B %Y"),
			month_name = calendar.format(viewStart, "%B"),
			event_count = events and calendar.monthEventCount(events, viewYear, viewMonth) or 0,
		},
		sync = {
			ready = events ~= nil,
			text = events == nil and tr("calendar.syncing") or "",
			count = events and #events or 0,
			error = false,
		},
		tr = {
			today = tr("calendar.today"),
			no_events = tr("calendar.no_events"),
			syncing = tr("calendar.syncing"),
			open_event = tr("calendar.open_event"),
			open_settings = tr("layout.open_settings"),
			layout_error = tr("layout.error.title"),
			prev_month = tr("calendar.prev_month"),
			next_month = tr("calendar.next_month"),
		},
		actions = options.actions or {},
	}

	local nextEvent = events and calendar.next(events, now) or nil
	if nextEvent then
		context.next = calendar.eventView(nextEvent, {
			now = now,
			timePattern = timePattern,
			datePattern = datePattern,
			fallbackColor = (options.doc and options.doc.colors and options.doc.colors.event) or "primary",
		})
		context.next["in"] = calendar.relative(nextEvent.startMs, now)
	else
		context.next = {
			title = tr("calendar.no_events"),
			time = "",
			endTime = "",
			timeRange = "",
			date = "",
			location = "",
			calendar = "",
			color = "",
			url = "",
			allDay = false,
			isNow = false,
			isSoon = false,
			duration = "",
			startMs = 0,
			endMs = 0,
			["in"] = "",
		}
	end

	context.tr.event_count = M.eventCountText(context.view.event_count)
	return context
end

function M.render(doc, context)
	local root = {
		key = "gcal-root",
		gap = numeric(doc.gap, 12),
		padding = numeric(doc.padding, 16),
		radius = numeric(doc.radius, 18),
		align = "stretch",
		fill = M.resolveColor(doc.fill, context),
		border = M.resolveColor(doc.border, context),
		borderWidth = numeric(doc.borderWidth, nil),
	}
	if context.host == "desktop" and doc.width ~= nil then
		root.width = numeric(doc.width, 380)
	end
	return ui.column(root, M.children({ items = doc.items or {} }, context))
end

function M.errorTree(message, context)
	local children = {
		ui.row({ key = "error-heading", gap = 8, align = "center" }, {
			ui.glyph({ name = "alert-triangle", size = 16, color = "error" }),
			ui.label({
				text = context.tr.layout_error,
				fontSize = 14,
				fontWeight = "bold",
				color = "error",
			}),
		}),
		ui.label({
			text = tostring(message or ""),
			fontSize = 11,
			color = "on_surface_variant",
			maxLines = 6,
		}),
		ui.button({
			text = context.tr.open_settings,
			variant = "outline",
			controlSize = "sm",
			onClick = function()
				if context.actions.openSettings then
					context.actions.openSettings()
				end
			end,
		}),
	}

	local props = {
		key = "gcal-error",
		gap = 8,
		padding = 14,
		radius = 14,
		fill = "error_container/0.35",
		border = "error/0.4",
		borderWidth = 1,
		align = "start",
	}
	if context.host == "desktop" then
		props.width = 340
	end
	return ui.column(props, children)
end

return M
