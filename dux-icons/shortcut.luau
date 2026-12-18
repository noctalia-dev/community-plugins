--!nonstrict
-- Control Center shortcut tile that opens the Dux Icons panel.

local shared = require("./shared.luau")

shortcut.setLabel(noctalia.tr("title"))
shortcut.setIcon("palette")

function onClick()
  noctalia.togglePanel(shared.PANEL_ID)
end
