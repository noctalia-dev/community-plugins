--!nonstrict
barWidget.setGlyph("device-desktop")
barWidget.setTooltip(noctalia.tr("title"))

function onClick()
  noctalia.togglePanel("wiizzl/umbriel-screens:panel")
end
