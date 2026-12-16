--!nonstrict
-- Google Calendar desktop widget.
--
-- The host owns the tile's position, size and rotation. This script only
-- renders the layout document chosen in the widget settings.

local app = require("./lib/app.luau")

local view = app.new({
	host = "desktop",
	render = function(tree)
		desktopWidget.render(tree)
	end,
})

desktopWidget.setWantsSecondTicks(false)
noctalia.setUpdateInterval(view.refreshSeconds * 1000)

function update()
	view:render()
end

view:render()
