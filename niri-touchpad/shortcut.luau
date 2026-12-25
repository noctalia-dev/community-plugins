--!nonstrict
-- Control-center tile. Click opens the settings panel, right click turns the
-- touchpad off or on. The tile is highlighted while the touchpad is enabled.

local touchpad = require("./touchpad.luau")

local function render(enabled)
	shortcut.setLabel(noctalia.tr("name"))
	shortcut.setIcon("pointer", "pointer-off")
	shortcut.setActive(enabled == true)
end

noctalia.state.watch(touchpad.KEY_ENABLED, render)
render(noctalia.state.get(touchpad.KEY_ENABLED))

function onClick()
	noctalia.togglePanel(touchpad.ID .. ":panel")
end

function onRightClick()
	touchpad.request("toggle")
end
