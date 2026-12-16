--!nonstrict
-- Pinboard control-center tile: a click opens the panel on the Pinned tab.
--
-- The tile has no on/off state (it opens a panel), so it never sets itself
-- active. It writes no command: it only names the tab for the panel's next open
-- and toggles the panel. The control center and the panel share one slot, so
-- opening the panel closes the control center, and a panel left open on Notes
-- was already closed (onClose saved its draft) when the control center opened.

local PANEL_ID = "torvaldz/pinboard:panel"
local TAB_KEY = "pinboard.open_tab"
local TAB_PINS = "pins"

shortcut.setLabel(noctalia.tr("shortcut.label"))
shortcut.setIcon("pin")

-- The key is set first: the toggle is applied after this callback returns, and
-- the panel reads and clears the key in onOpen.
function onClick()
  noctalia.state.set(TAB_KEY, TAB_PINS)
  noctalia.togglePanel(PANEL_ID)
end
