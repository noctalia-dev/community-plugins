local state=noctalia.state
local function display()
    barWidget.setGlyph("sparkles")
    barWidget.setGlyphColor(if state.get("active")==true then "primary" else "on_surface_variant")
    barWidget.setVisible(true)
end
state.watch("active",display)
display()

function onClick()
    noctalia.togglePanel("dr6m6/asciispace:studio")
end
function onRightClick()
    state.set("switch",state.get("active")~=true)
end
