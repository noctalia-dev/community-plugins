-- The order of the carousel. The choice is remembered.
local analysis = require("./analysis.luau")
local history = require("./history.luau")

local sorting = {}

sorting.MODES = { "name", "newest", "recent", "largest", "colorful", "color", "shuffle" }

local UNKNOWN = math.huge -- sorts wallpapers that were not read yet to the end
local GRAY_PLACE = 1000 -- after all hues
local RED_START = 345

local mode = nil
local shuffleKeys = {}

-- What each mode sorts by, lowest first.
local KEYS = {
  newest = function(path)
    local info = noctalia.fileInfo(path)
    return -(info and info.mtime or 0)
  end,
  recent = function(path) return -history.place(path) end,
  largest = function(path)
    local info = analysis.get(path)
    return info and -info.width * info.height or UNKNOWN
  end,
  colorful = function(path)
    local info = analysis.get(path)
    return info and -info.colorfulness or UNKNOWN
  end,
  -- Like a rainbow, from red to pink.
  color = function(path)
    local info = analysis.get(path)
    if not info then return UNKNOWN end
    if info.colors.gray then return GRAY_PLACE end
    return info.hue >= RED_START and info.hue - 360 or info.hue
  end,
  shuffle = function(path)
    shuffleKeys[path] = shuffleKeys[path] or math.random()
    return shuffleKeys[path]
  end,
}

local function stateFile()
  local dir = noctalia.pluginDataDir()
  return dir and (dir .. "/sort-order") or nil
end

function sorting.mode()
  if not mode then
    local file = stateFile()
    local saved = file and noctalia.fileExists(file) and noctalia.readFile(file) or ""
    saved = (saved or ""):gsub("%s+$", "")
    mode = table.find(sorting.MODES, saved) and saved or "name"
  end
  return mode
end

function sorting.setMode(newMode)
  if not table.find(sorting.MODES, newMode) then return end
  mode = newMode
  local file = stateFile()
  if file then noctalia.writeFile(file, newMode .. "\n") end
end

-- Whether a mode depends on what is read from the images.
function sorting.needsAnalysis(name)
  return name == "largest" or name == "colorful" or name == "color"
end

-- Whether the point of a mode is what comes first.
function sorting.startsAtFirst(name)
  return name == "newest" or name == "recent" or name == "largest" or name == "colorful"
end

-- Makes the next shuffled list come out in a new order.
function sorting.reshuffle()
  shuffleKeys = {}
end

-- Returns a sorted copy of a list that is already sorted by name.
function sorting.sorted(wallpapers)
  local keyOf = KEYS[sorting.mode()]
  if not keyOf then return wallpapers end

  local items = {}
  for order, wallpaper in ipairs(wallpapers) do
    items[order] = { wallpaper = wallpaper, key = keyOf(wallpaper.path), order = order }
  end
  table.sort(items, function(a, b)
    if a.key ~= b.key then return a.key < b.key end
    return a.order < b.order
  end)

  local result = {}
  for i, item in ipairs(items) do
    result[i] = item.wallpaper
  end
  return result
end

return sorting
