--!nonstrict
local Cursor = {}

local function dimensions(m)
  local width, height = m.width, m.height
  if m.transform % 2 == 1 then width, height = height, width end
  return width / m.scale, height / m.scale
end

local function barRect(m, layers, namespace, position)
  local output = type(layers) == "table" and layers[m.name]
  local levels = output and output.levels
  if type(levels) ~= "table" then return nil end
  for _, surfaces in pairs(levels) do
    for _, surface in ipairs(surfaces) do
      if type(surface.namespace) == "string" and surface.namespace:sub(1, 13) == "noctalia-bar-"
        and (not namespace or surface.namespace == namespace) then
        local rect = { namespace = surface.namespace, x = m.x + surface.x, y = m.y + surface.y,
          w = surface.w, h = surface.h }
        if not position or position.x >= rect.x and position.x < rect.x + rect.w
          and position.y >= rect.y and position.y < rect.y + rect.h then return rect end
      end
    end
  end
end

local function clampPoint(m, x, y)
  local width, height = dimensions(m)
  return math.clamp(x, m.x + 1, m.x + width - 2), math.clamp(y, m.y + 1, m.y + height - 2)
end

function Cursor.capture(m, position, layers, mode, vertical)
  if mode ~= "keep_widget" and mode ~= "relative" then return nil end
  if type(position) ~= "table" or type(position.x) ~= "number" or type(position.y) ~= "number" then return nil end
  local width, height = dimensions(m)
  if position.x < m.x or position.y < m.y or position.x >= m.x + width or position.y >= m.y + height then return nil end
  local result = { mode = mode, x = position.x, y = position.y,
    u = (position.x - m.x) / width, v = (position.y - m.y) / height, vertical = vertical }
  if mode == "keep_widget" then
    local bar = barRect(m, layers, nil, position)
    if not bar and barRect(m, layers) then return nil end
    if bar and position.x >= bar.x and position.x < bar.x + bar.w
      and position.y >= bar.y and position.y < bar.y + bar.h then
      result.bar = bar.namespace
      result.barSpansOutput = vertical and math.abs(bar.h - height) < 2 or not vertical and math.abs(bar.w - width) < 2
      result.fromRight = position.x > bar.x + bar.w / 2
      result.fromBottom = position.y > bar.y + bar.h / 2
      result.dx = result.fromRight and bar.x + bar.w - position.x or position.x - bar.x
      result.dy = result.fromBottom and bar.y + bar.h - position.y or position.y - bar.y
    end
  end
  return result
end

function Cursor.barReady(anchor, m, layers)
  if not anchor or not anchor.bar then return false end
  local bar = barRect(m, layers, anchor.bar)
  if not bar then return false end
  if not anchor.barSpansOutput then return true end
  local width, height = dimensions(m)
  return anchor.vertical and math.abs(bar.h - height) < 2 or not anchor.vertical and math.abs(bar.w - width) < 2
end

function Cursor.stationary(anchor, current, m)
  if not anchor or type(current) ~= "table" or type(current.x) ~= "number" or type(current.y) ~= "number" then return false end
  local expectedX, expectedY = clampPoint(m, anchor.x, anchor.y)
  return math.abs(current.x - expectedX) <= 12 and math.abs(current.y - expectedY) <= 12
end

function Cursor.target(anchor, m, layers)
  if not anchor then return nil end
  if anchor.bar then
    local bar = barRect(m, layers, anchor.bar)
    if bar then
      local x = anchor.fromRight and bar.x + bar.w - anchor.dx or bar.x + anchor.dx
      local y = anchor.fromBottom and bar.y + bar.h - anchor.dy or bar.y + anchor.dy
      x = math.clamp(x, bar.x + 4, bar.x + bar.w - 4)
      y = math.clamp(y, bar.y + 4, bar.y + bar.h - 4)
      return clampPoint(m, x, y)
    end
  end
  local width, height = dimensions(m)
  return clampPoint(m, m.x + anchor.u * width, m.y + anchor.v * height)
end

function Cursor.moveRequest(x, y)
  assert(type(x) == "number" and type(y) == "number" and x == x and y == y)
  assert(math.abs(x) < 100000 and math.abs(y) < 100000)
  return string.format("hl.dispatch(hl.dsp.cursor.move({ x = %.3f, y = %.3f }))", x, y)
end

return Cursor
