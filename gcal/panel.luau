--!nonstrict
local app = require("./lib/app.luau")

local view = app.new({
	host = "panel",
	render = function(tree)
		panel.render(tree)
	end,
	close = function()
		panel.close()
	end,
})

noctalia.setUpdateInterval(view.refreshSeconds * 1000)
panel.setWantsSecondTicks(false)

function onOpen(_context)
	view:today()
end

function update()
	view:render()
end

function onKey(chord, pressed)
	if not pressed then
		return
	end
	if chord == "left" then
		view:prevMonth()
	elseif chord == "right" then
		view:nextMonth()
	elseif chord == "t" then
		view:today()
	end
end

function onClose()
end