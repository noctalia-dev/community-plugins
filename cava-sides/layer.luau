--!nonstrict
-- Full-width spectrum strip on the bottom layer.
--
-- One runtime runs per output. Each one shows the native companion's RGBA
-- frames through ui.pixelStream; the service configures the surface height
-- and publishes it on the plugin state channel.

local function dataDir()
  return noctalia.pluginDataDir() or ""
end

local function socketPath()
  return dataDir() .. "/stream.sock"
end

local function outputWidth()
  local name = layer.outputName()
  local focused = nil
  for _, output in ipairs(noctalia.outputs() or {}) do
    if name ~= nil and output.name == name then
      return math.floor(output.width + 0.5)
    end
    if output.focused then
      focused = output
    end
  end
  if focused ~= nil then
    return math.floor(focused.width + 0.5)
  end
  return 1920
end

local function stripHeight()
  local value = noctalia.state.get("layer_height")
  if type(value) == "number" and value > 0 then
    return math.floor(value + 0.5)
  end
  return 368
end

local lastKey = nil

local function render()
  local width = outputWidth()
  local height = stripHeight()
  local key = tostring(width) .. "x" .. tostring(height)
  if key == lastKey then
    return
  end
  lastKey = key
  layer.render(ui.column({ width = width, height = height, gap = 0, padding = 0 }, {
    ui.pixelStream({
      key = "spectrum",
      path = socketPath(),
      width = width,
      height = height,
      fit = "stretch",
    }),
  }))
end

noctalia.state.watch("layer_height", function()
  lastKey = nil
  render()
end)

-- Outputs can be resized without recreating this runtime; check once a second.
noctalia.setUpdateInterval(1000)

function update()
  render()
end

render()
