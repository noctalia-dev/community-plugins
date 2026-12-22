--!nonstrict
-- Bar widget that opens the unified wallpaper picker.

local glyph = noctalia.getConfig("glyph")

local function render()
  barWidget.setGlyph(glyph)
  barWidget.setTooltip(noctalia.tr("title"))
end

function update()
  render()
end

function onClick()
  noctalia.togglePanel("zigzag/better-wallpaper:picker")
end

render()
