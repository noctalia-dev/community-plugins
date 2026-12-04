--!nonstrict
-- Bar widget for the Luciole Scripts Store. The glyph is configurable; clicking
-- toggles the main panel. update() picks up glyph changes from the settings.

local glyph = noctalia.getConfig("glyph") or "script"
local PANEL_ID = "zatan16/luciole-scripts-store:panel"

local function render()
  barWidget.setGlyph(glyph)
  barWidget.setTooltip(noctalia.tr("widget_tooltip"))
end

render()

function update()
  noctalia.setUpdateInterval(60000)
  glyph = noctalia.getConfig("glyph") or "script"
  render()
end

function onClick()
  noctalia.togglePanel(PANEL_ID)
end
