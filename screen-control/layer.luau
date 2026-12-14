--!nonstrict
-- Screen Control dimming layer: one black, click-through surface on each monitor, as dark
-- as that monitor's dim level. The service shows the layer while any monitor is dimmed.

local model = nil
-- layer.outputName() is nil inside a state watch, so the name is kept from the first run
-- or from an update tick.
local output = nil

local function render()
  output = layer.outputName() or output
  if output == nil then
    return
  end
  local dim = 0
  for _, monitor in ipairs(model and model.monitors or {}) do
    if monitor.name == output then
      dim = monitor.dim
    end
  end
  -- Black, whatever the theme: the layer stands for less light, not for a color.
  local alpha = math.floor(math.clamp(dim, 0, 1) * 255 + 0.5)
  layer.render(ui.column({ fill = string.format("#000000%02x", alpha), flexGrow = 1 }, {}))
end

function update()
  if output == nil then
    render()
  end
end

noctalia.state.watch("screen-control.model", function(value)
  model = value
  render()
end)
model = noctalia.state.get("screen-control.model")
render()
