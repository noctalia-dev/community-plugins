--!nonstrict
local function applyIcon()
  barWidget.setGlyph(noctalia.getConfig("icon") or "books")
end

applyIcon()
barWidget.setTooltip(noctalia.tr("title"))

function onConfigChanged()
  applyIcon()
end

local function toggleLibrary()
  noctalia.togglePanel("ghillb/prompt-library:library")
end

function onClick()
  toggleLibrary()
end

-- `noctalia msg plugin ghillb/prompt-library:launcher focused toggle` opens the
-- library from this widget, so a keybind can open it next to the bar icon.
function onIpc(event)
  if event == "toggle" then toggleLibrary() end
end
