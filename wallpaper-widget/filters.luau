-- Narrows the carousel down by color, shape and size of the wallpapers.
local analysis = require("./analysis.luau")

local filters = {
  choice = {}, -- the chosen color, shape and size; absent ones do not filter
}

local ULTRAWIDE_RATIO = 2.1

local SHAPES = { "landscape", "ultrawide", "portrait" }

-- A size stands for at least that many pixels, with some room for unusual proportions.
local SIZES = { "1080p", "1440p", "4k" }
local MIN_PIXELS = {
  ["1080p"] = 1920 * 1080 * 0.95,
  ["1440p"] = 2560 * 1440 * 0.95,
  ["4k"] = 3840 * 2160 * 0.95,
}

function filters.shapeOf(info)
  local ratio = info.width / info.height
  if ratio < 1 then return "portrait" end
  return ratio >= ULTRAWIDE_RATIO and "ultrawide" or "landscape"
end

local MATCHES = {
  color = function(info, color) return info.colors[color] == true end,
  shape = function(info, shape) return filters.shapeOf(info) == shape end,
  size = function(info, size) return info.width * info.height >= MIN_PIXELS[size] end,
}

function filters.active()
  return next(filters.choice) ~= nil
end

function filters.clear()
  filters.choice = {}
end

-- Choosing the same value again turns that filter off.
function filters.toggle(kind, value)
  if not MATCHES[kind] then return end
  filters.choice[kind] = if filters.choice[kind] == value then nil else value
end

function filters.passes(path)
  if not filters.active() then return true end
  local info = analysis.get(path)
  if not info then return false end
  for kind, value in pairs(filters.choice) do
    if not MATCHES[kind](info, value) then return false end
  end
  return true
end

-- The values worth offering: those that some wallpapers have, and for shape and size not all.
function filters.options(wallpapers)
  local known = 0
  local counts = { color = {}, shape = {}, size = {} }
  local function count(kind, value)
    counts[kind][value] = (counts[kind][value] or 0) + 1
  end
  for _, wallpaper in ipairs(wallpapers) do
    local info = analysis.get(wallpaper.path)
    if info then
      known = known + 1
      for color in pairs(info.colors) do
        count("color", color)
      end
      count("shape", filters.shapeOf(info))
      for _, size in ipairs(SIZES) do
        if MATCHES.size(info, size) then count("size", size) end
      end
    end
  end

  local function offered(kind, values, evenIfAll)
    local result = {}
    for _, value in ipairs(values) do
      local matching = counts[kind][value] or 0
      if filters.choice[kind] == value or matching > 0 and (evenIfAll or matching < known) then
        table.insert(result, value)
      end
    end
    return result
  end

  return {
    color = offered("color", analysis.COLORS, true),
    shape = offered("shape", SHAPES),
    size = offered("size", SIZES),
  }
end

return filters
