--!nonstrict
-- Accessibility Keyboard: control center tile that shows or hides the keyboard.

local command = require("./lib/command.luau")

local function render(visible)
    shortcut.setLabel(noctalia.tr("shortcut.label"))
    shortcut.setIcon("keyboard")
    shortcut.setActive(visible)
end

noctalia.state.watch("visible", function(visible)
    render(visible == true)
end)

function onClick()
    command("toggle")
end

render(noctalia.state.get("visible") == true)
