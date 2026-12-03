--!nonstrict
-- Bar button: left click opens the panel, right click toggles saturation on/off. The icon is lit only while a
-- saturation is actually applied; it turns red when only some outputs took the change.
local core = require("./core.luau")

local function render()
  local color = "on_surface"
  if core.appliedPartial() then color = "error" elseif core.appliedOn() then color = "primary" end
  barWidget.render(ui.glyph({ name = "contrast", color = color }))
end

noctalia.state.watch("applied", function() render() end)

function update()
  noctalia.setUpdateInterval(1500)
  render()
end

function onClick()
  noctalia.togglePanel("nofiltera1/nvibrant:panel")
end

function onRightClick()
  core.toggle(function() render() end)
end
