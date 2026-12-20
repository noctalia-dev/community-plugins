--!nonstrict
function update()
    shortcut.setIcon("moon")
    shortcut.setLabel(noctalia.tr("title"))
    shortcut.setEnabled(true)
end

function onClick()
    noctalia.togglePanel("miguelfm/hypridle-manager:panel")
end

update()
