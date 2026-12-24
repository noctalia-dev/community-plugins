--!nonstrict
-- Bar button: left click opens the widget gallery, right click arranges the desktop widgets.
local function show()
    local label = noctalia.getConfig("label") or ""
    barWidget.setGlyph(noctalia.getConfig("glyph") or "layout-dashboard")
    barWidget.setText(barWidget.isVertical() and "" or label)
    barWidget.setTooltip("Widget Gallery\nRight-click to arrange widgets")
end

function onClick()
    noctalia.togglePanel("jgarza/ultimate-widgets:gallery")
end
function onRightClick()
    noctalia.runAsync("noctalia msg desktop-widgets-edit")
end
function onConfigChanged()
    show()
end
show()
