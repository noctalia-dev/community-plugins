--!nonstrict
local function render()
  barWidget.setGlyph("photo")
  barWidget.setText("")
  barWidget.setTooltip("Wallpaper Atlas")
end
function onClick() noctalia.togglePanel("muei/wallpaper-atlas:browser") end
render()
