--!nonstrict
-- Bar button: opens the theme browser. Tooltip names the active theme.
local themes = require("./lib/themes.luau")

barWidget.setGlyph("palette")

local function refresh()
  local list = themes.scanAll()
  local id = themes.activeId(list)
  local t = id and themes.find(list, id)
  barWidget.setTooltip({
    { "Omarchy theme", if t then t.title else "none" },
    { "Right-click", "browse community themes" },
  })
end

refresh()
noctalia.state.watch("current", function() refresh() end)

function onClick()
  noctalia.togglePanel("iwasironman/omarchy-themes:browser")
end

-- Right-click: Omarchy's community theme marketplace.
function onRightClick()
  themes.openMarketplace()
end

function onConfigChanged()
  refresh()
end
