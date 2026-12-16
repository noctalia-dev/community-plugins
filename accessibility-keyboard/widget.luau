--!nonstrict
-- Accessibility Keyboard: bar button that shows or hides the keyboard.

local command = require("./lib/command.luau")

local function render(visible)
    barWidget.setGlyph("keyboard")
    barWidget.setGlyphColor(visible and "primary" or "on_surface")
    barWidget.setTooltip(noctalia.tr(visible and "tooltip.hide" or "tooltip.show"))
end

noctalia.state.watch("visible", function(visible)
    render(visible == true)
end)

function onClick()
    command("toggle")
end

render(noctalia.state.get("visible") == true)
