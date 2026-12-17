--!nonstrict
-- Control-center tile: turns Idle Power Saver on or off. The service owns the
-- state; this entry only renders it and sends toggle requests.

local enabled = noctalia.state.get("enabled") ~= false

local function render()
  shortcut.setLabel(noctalia.tr("shortcut.label"))
  shortcut.setIcon("leaf", "leaf-off")
  shortcut.setActive(enabled)
  shortcut.setEnabled(true)
end

noctalia.state.watch("enabled", function(value)
  enabled = value ~= false
  render()
end)

function onClick()
  noctalia.state.set("set_enabled", not enabled)
end

render()
