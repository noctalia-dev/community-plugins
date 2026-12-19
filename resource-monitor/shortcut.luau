--!nonstrict
shortcut.setIcon("activity")
shortcut.setLabel(noctalia.tr("heading"))

function onClick()
  noctalia.togglePanel("ei-man/resource-monitor:panel")
end

function onRightClick()
  noctalia.openSettings()
end
