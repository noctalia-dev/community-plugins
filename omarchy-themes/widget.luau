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
    { "Right-click", "wallpapers" },
  })
end

refresh()
noctalia.state.watch("current", function() refresh() end)

function onClick()
  noctalia.togglePanel("iwasironman/omarchy-themes:browser")
end

-- Right-click: the active theme's wallpapers. togglePanel takes no view,
-- so this goes through IPC, as a keybind would.
function onRightClick()
  noctalia.runAsync({ "noctalia", "msg", "panel-toggle", "iwasironman/omarchy-themes:browser", "wallpapers" })
end

function onConfigChanged()
  refresh()
end
