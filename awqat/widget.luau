--!nonstrict
-- Bar widget: the next prayer and a live countdown. Click opens the panel.

local common = require("./lib/common.luau")

local glyph = noctalia.getConfig("glyph") or "building-mosque"
local showName = noctalia.getConfig("show_name") ~= false
local showSeconds = noctalia.getConfig("show_seconds") ~= false

local data = noctalia.state.get(common.STATE_KEY)

local function tooltipRows(day)
	local rows = {}
	for _, id in ipairs(common.ORDER) do
		table.insert(rows, { key = common.name(id, day.friday), value = common.formatClock(day.clocks[id]) })
	end
	if type(data.location) == "string" and data.location ~= "" then
		table.insert(rows, { key = noctalia.tr("panel.location"), value = data.location })
	end
	return rows
end

local function render()
	barWidget.setGlyph(glyph)

	local problem = common.problem(data)
	if problem then
		barWidget.setText(if data and data.error ~= "" then "!" else "…")
		barWidget.setTooltip(problem)
		barWidget.setColor("on_surface")
		barWidget.setGlyphColor("on_surface")
		return
	end

	local nextPrayer, remaining = common.nextPrayer(data, os.time())
	if not nextPrayer then
		barWidget.setText("…")
		barWidget.setTooltip(noctalia.tr("status.loading"))
		return
	end

	local countdown = common.formatCountdown(remaining, showSeconds)
	if showName then
		barWidget.setText(
			noctalia.tr("bar.text", { name = common.name(nextPrayer.id, nextPrayer.friday), time = countdown })
		)
	else
		barWidget.setText(countdown)
	end

	local today = common.today(data)
	if today then
		barWidget.setTooltip(tooltipRows(today))
	end

	-- Highlight the widget once the reminder window starts.
	local lead = (tonumber(data.reminderMinutes) or 0) * 60
	local soon = remaining <= math.max(lead, 300)
	barWidget.setColor(if soon then "primary" else "on_surface")
	barWidget.setGlyphColor(if soon then "primary" else "on_surface")
end

noctalia.state.watch(common.STATE_KEY, function(value)
	data = value
	render()
end)

noctalia.setUpdateInterval(1000)

function update()
	render()
end

function onClick()
	noctalia.togglePanel(common.PANEL_ID)
end

render()
