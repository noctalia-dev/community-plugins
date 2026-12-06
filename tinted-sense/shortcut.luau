--!nonstrict
-- This separate entrypoint opens the panel from the Control Center shortcut.

shortcut.setLabel("Tinted Sense")
shortcut.setIcon("device-laptop")
shortcut.setEnabled(true)

function onClick()
  noctalia.togglePanel("tintedmage/tinted-sense:panel")
end
