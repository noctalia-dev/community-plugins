--!nonstrict
-- shortcut.luau
-- Registers the Tinted-Sense quick-toggle tile in Noctalia's Control Center.
-- Clicking it opens or closes the panel entry defined in plugin.toml.

shortcut.setIcon("bolt")
shortcut.setLabel("Tinted-Sense")

function onClick()
	noctalia.togglePanel("tintedmage/tinted-sense:panel")
end
