--!nonstrict
local function render(status)
    local sharing = type(status) == "table" and status.mode == "duplicate"
    shortcut.setLabel(sharing and "Display modes · sharing" or "Display modes")
    shortcut.setIcon(sharing and "screen-share" or "device-desktop")
    shortcut.setActive(sharing)
    shortcut.setEnabled(true)
end

noctalia.state.watch("status", render)
render(noctalia.state.get("status"))

function onClick()
    noctalia.togglePanel("jerichosiahaya/niri-display-modes:panel")
end
