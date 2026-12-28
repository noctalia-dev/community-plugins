local on = noctalia.getConfig("enable-monitoring") ~= false

local function render()
  shortcut.setLabel("Medinhibitor")
  shortcut.setIcon("music-exclamation")
  shortcut.setActive(on)
end
render()

function onClick()
  on = not on
  noctalia.state.set("toggled", on)
  render()
end

function onConfigChanged()
  on = noctalia.getConfig("enable-monitoring") ~= false
  render()
end