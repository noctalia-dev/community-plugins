--!nonstrict
local function applyIcon()
  barWidget.setGlyph(noctalia.getConfig("icon") or "books")
end

applyIcon()
barWidget.setTooltip(noctalia.tr("title"))

function onConfigChanged()
  applyIcon()
end

function onClick()
  noctalia.togglePanel("ghillb/prompt-library:library")
end
