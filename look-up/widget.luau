--!nonstrict
-- Look Up - bar button.
--
-- Click opens the popover on its search field (or the last word looked up); right-click
-- looks up the current selection, like the keybind.

local request = require("./lib/request.luau")
local selection = require("./lib/selection.luau")

barWidget.setGlyph("book")
barWidget.setTooltip(noctalia.tr("widget.tooltip"))

function onClick()
  noctalia.togglePanel(request.PANEL_ID)
end

function onRightClick()
  selection.read(function(selected)
    request.open(selected or "")
  end)
end
