--!nonstrict
-- Launcher: "/omarchy <name>" lists themes; Enter applies one.
local themes = require("./lib/themes.luau")

local list = nil
local function getList()
  if list == nil then list = themes.scanAll() end
  return list
end

function onQuery(text)
  list = nil
  local items = getList()
  if #items == 0 then
    launcher.setResults(text, {
      { id = "__open", title = "No Omarchy themes yet", subtitle = "Open the theme browser to download them", glyph = "download" },
    })
    return
  end
  local active = themes.activeId(items)
  local results = {}
  for _, t in ipairs(items) do
    local score = if text == "" then 0 else noctalia.fuzzyScore(text, t.title)
    if score ~= nil then
      local sub = (if t.mode == "light" then "Light" else "Dark") .. (if t.source ~= "omarchy" then " · " .. t.source else "")
      if t.id == active then sub ..= " · active" end
      table.insert(results, { id = t.id, title = t.title, subtitle = sub, glyph = if t.mode == "light" then "sun" else "moon", score = score })
    end
  end
  launcher.setResults(text, results)
end

function onActivate(id)
  if id == "__open" then
    noctalia.togglePanel("iwasironman/omarchy-themes:browser")
    return
  end
  local t = themes.find(getList(), id)
  if not t then return end
  -- In a fresh callback: converting the palette is costly.
  noctalia.runAsync({ "true" }, function()
    themes.apply(t, function(ok, msg)
      if ok then
        noctalia.osd.show("palette", msg)
      else
        noctalia.notifyError("Omarchy Themes", msg)
      end
    end)
  end)
end
