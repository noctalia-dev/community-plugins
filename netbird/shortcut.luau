--!nonstrict
-- Control Center quick-toggle tile: lit while NetBird is connected (or connecting). Click connects or disconnects,
-- right click opens the panel. Like the bar widget, it only reads the service snapshot and sends it commands.

local common = require("./common.luau")

local send = common.sender("shortcut")

local function render(snapshot)
  local state = snapshot.state or "disconnected"
  -- the plain name while on/off is obvious from the tile; the state text when something needs attention
  local plain = state == "connected" or state == "disconnected"
  shortcut.setLabel(plain and noctalia.tr("title") or noctalia.tr("status." .. state))
  shortcut.setIcon("shield-check", "shield-off")
  shortcut.setActive(common.isUp(snapshot))
  shortcut.setEnabled(snapshot.installed == true or snapshot.loading == true)
end

render(common.snapshot())

noctalia.state.watch(common.STATE_KEY, function(value)
  if type(value) == "table" then
    render(value)
  end
end)

-- `toggle` connects (or logs in) when down and disconnects when up.
function onClick()
  send("toggle")
end

function onRightClick()
  noctalia.togglePanel(common.PANEL_ID)
end
