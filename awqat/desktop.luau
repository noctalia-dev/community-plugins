--!nonstrict
-- Desktop widget: the next prayer with a countdown, and optionally today's times.

local common = require("./lib/common.luau")
local view = require("./lib/view.luau")

local showList = noctalia.getConfig("show_list") ~= false
local showSeconds = noctalia.getConfig("show_seconds") ~= false
local data = noctalia.state.get(common.STATE_KEY)

local WIDTH = 300

local function render()
	local children = { view.hero(data, showSeconds, 34) }
	local day = common.today(data)
	if showList and day then
		table.insert(children, ui.separator({ spacing = 2, color = "on_surface_variant/0.2" }))
		table.insert(children, view.timesList(data, day, true))
	end
	if day then
		local hijri = common.hijriLabel(day)
		if hijri ~= "" then
			table.insert(
				children,
				ui.label({
					key = "hijri",
					text = hijri,
					fontSize = 11,
					color = "on_surface_variant",
					textAlign = "center",
				})
			)
		end
	end
	desktopWidget.render(ui.column({
		width = WIDTH,
		gap = 8,
		padding = 14,
		radius = 16,
		fill = "surface/0.82",
	}, children))
end

noctalia.state.watch(common.STATE_KEY, function(value)
	data = value
	render()
end)

desktopWidget.setWantsSecondTicks(true)

function update()
	render()
end

render()
