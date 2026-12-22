--!nonstrict
-- Tile in the control center that opens the unified wallpaper picker.

local function render()
    shortcut.setLabel(noctalia.tr("title"))
    shortcut.setIcon("library-photo")
end

render()

function onClick()
  noctalia.togglePanel("zigzag/better-wallpaper:picker")
end
