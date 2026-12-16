--!nonstrict
-- Virtual camera framing: how far it is zoomed and where it looks.
--
-- Stored as JSON in the plugin's data directory, so it survives restarts:
--   { zoom = 1..3, x = 0..1, y = 0..1, source = "<camera node.name>"? }
-- x and y are the centre of the view as a fraction of the real camera's frame. The panel
-- writes the file; capture_center.py reads it (the monitor for `source`, the camera helper
-- for the crop) whenever its mtime changes.

local M = {}

M.ZOOM_MIN = 1
M.ZOOM_MAX = 3

function M.path()
  local dir = noctalia.pluginDataDir()
  if dir == nil or dir == "" then
    return nil
  end
  return `{dir}/framing.json`
end

local function number(value, default, low, high)
  local n = tonumber(value)
  if n == nil or n ~= n then
    return default
  end
  return math.clamp(n, low, high)
end

-- The furthest the centre can move at this zoom while the view stays inside the frame.
function M.clampCentre(framing)
  local half = 0.5 / framing.zoom
  framing.x = math.clamp(framing.x, half, 1 - half)
  framing.y = math.clamp(framing.y, half, 1 - half)
  return framing
end

function M.read()
  local framing = { zoom = 1, x = 0.5, y = 0.5, source = nil }
  local path = M.path()
  local text = path and noctalia.readFile(path)
  local value = text and noctalia.json.decode(text)
  if type(value) == "table" then
    framing.zoom = number(value.zoom, 1, M.ZOOM_MIN, M.ZOOM_MAX)
    framing.x = number(value.x, 0.5, 0, 1)
    framing.y = number(value.y, 0.5, 0, 1)
    if type(value.source) == "string" then
      framing.source = value.source
    end
  end
  return M.clampCentre(framing)
end

function M.isDefault(framing)
  return framing.zoom <= M.ZOOM_MIN + 0.001
    and math.abs(framing.x - 0.5) < 0.001
    and math.abs(framing.y - 0.5) < 0.001
end

-- Written to a temporary file and renamed, so a reader never sees half a file.
function M.write(framing)
  local path = M.path()
  if path == nil then
    return false
  end
  local text = noctalia.json.encode({
    zoom = math.floor(framing.zoom * 1000 + 0.5) / 1000,
    x = math.floor(framing.x * 10000 + 0.5) / 10000,
    y = math.floor(framing.y * 10000 + 0.5) / 10000,
    source = framing.source,
  })
  if text == nil or not noctalia.writeFile(`{path}.tmp`, text) then
    return false
  end
  return (noctalia.renameFile(`{path}.tmp`, path))
end

return M
