--!nonstrict
local Scale = {}
function Scale.candidates(width, height, minimum, maximum, current)
  local result = {}
  if type(width) ~= "number" or type(height) ~= "number" or width <= 0 or height <= 0 then return result end
  minimum = math.max(0.5, tonumber(minimum) or 1)
  maximum = math.min(4, tonumber(maximum) or 2.5)
  for numerator = math.ceil(minimum * 120), math.floor(maximum * 120) do
    local scale = numerator / 120
    local w, h = width / scale, height / scale
    if w == math.floor(w + 0.5) and h == math.floor(h + 0.5) then
      table.insert(result, scale)
    end
  end
  if type(current) == "number" and current >= minimum and current <= maximum then
    local w, h = width / current, height / current
    local found = false
    for _, value in ipairs(result) do if value == current then found = true end end
    if not found and w == math.floor(w + 0.5) and h == math.floor(h + 0.5) then table.insert(result, current) table.sort(result) end
  end
  return result
end
function Scale.nearest(list, value)
  local best = 1
  for i = 2, #list do if math.abs(list[i] - value) < math.abs(list[best] - value) then best = i end end
  return best
end
function Scale.quote(value)
  assert(type(value) == "string" and #value < 256 and not value:find("[%c]"), "invalid string")
  return string.format("%q", value)
end
function Scale.request(m, scale)
  assert(type(m) == "table" and type(scale) == "number" and scale >= 0.5 and scale <= 4 and scale == scale)
  assert(type(m.width) == "number" and type(m.height) == "number" and type(m.refreshRate) == "number")
  assert(type(m.x) == "number" and type(m.y) == "number" and type(m.transform) == "number")
  local mode = string.format("%dx%d@%.5f", m.width, m.height, m.refreshRate)
  local position = string.format("%dx%d", m.x, m.y)
  local mirror = type(m.mirrorOf) == "string" and m.mirrorOf ~= "none" and m.mirrorOf or ""
  local cm = type(m.colorManagementPreset) == "string" and m.colorManagementPreset or "srgb"
  local depth = type(m.currentFormat) == "string" and m.currentFormat:find("2101010", 1, true) and 10 or 8
  return string.format("hl.monitor({ output = %s, mode = %s, position = %s, scale = %.17g, transform = %d, vrr = %d, mirror = %s, bitdepth = %d, cm = %s, sdrbrightness = %.17g })", Scale.quote(m.name), Scale.quote(mode), Scale.quote(position), scale, m.transform, m.vrr and 1 or 0, Scale.quote(mirror), depth, Scale.quote(cm), tonumber(m.sdrBrightness) or 1)
end
return Scale
