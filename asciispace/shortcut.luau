local function display()
    shortcut.setIcon("sparkles", "sparkles")
    shortcut.setLabel("asciispace")
    shortcut.setActive(noctalia.state.get("active") == true)
end
noctalia.state.watch("active", display)
display()

function onClick()
    noctalia.togglePanel("dr6m6/asciispace:studio")
end
function onRightClick()
    noctalia.state.set("switch", noctalia.state.get("active") ~= true)
end
