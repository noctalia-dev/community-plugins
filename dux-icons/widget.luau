--!nonstrict
-- Optional bar button that opens the Dux Icons configuration panel.

local shared = require("./shared.luau")

barWidget.setGlyph("palette")
barWidget.setTooltip(noctalia.tr("title"))

function onClick()
  noctalia.togglePanel(shared.PANEL_ID)
end
