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

-- Noctalia scales every UI node by accessibility.ui_scale, but layer surface
-- sizes and pixel-stream frames are physical pixels. Divide the node sizes by
-- the scale so the stream fills the surface exactly, without clipping.
local function uiScale()
  if type(noctalia.getSetting) == "function" then
    local ok, value = pcall(noctalia.getSetting, "accessibility.ui_scale")
    if ok and type(value) == "number" and value > 0.2 then
      return value
    end
  end
  return 1.0
end

local function render()
  local pixelWidth = outputWidth()
  local pixelHeight = stripHeight()
  local scale = uiScale()
  local width = math.max(1, math.floor(pixelWidth / scale + 0.5))
  local height = math.max(1, math.floor(pixelHeight / scale + 0.5))
  layer.render(ui.column({ width = width, height = height, gap = 0, padding = 0 }, {
    ui.pixelStream({
      -- A fresh key makes the host rebuild the stream surface whenever the
      -- strip dimensions or UI scale change, so it never keeps an old buffer.
      key = "spectrum-" .. tostring(pixelWidth) .. "x" .. tostring(pixelHeight) .. "-" .. tostring(scale),
      path = socketPath(),
      width = width,
      height = height,
      fit = "stretch",
    }),
  }))
end

noctalia.state.watch("layer_height", function()
  render()
end)

-- Outputs can be resized without recreating this runtime; check once a second.
-- Rendering on every tick also repaints after the service shows the layer,
-- even when the initial render happened before the surface was mapped.
noctalia.setUpdateInterval(1000)

function update()
  render()
end

render()
