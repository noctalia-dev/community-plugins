-- The order of the carousel: by name, newest first, or shuffled. The choice is remembered.
local sorting = {}

sorting.MODES = { "name", "newest", "shuffle" }

local mode = nil
local shuffleKeys = {}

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

-- Makes the next shuffled list come out in a new order.
function sorting.reshuffle()
  shuffleKeys = {}
end

-- Returns a sorted copy of a list that is already sorted by name.
function sorting.sorted(wallpapers)
  local current = sorting.mode()
  if current == "name" then return wallpapers end

  local items = {}
  for order, wallpaper in ipairs(wallpapers) do
    local key
    if current == "newest" then
      local info = noctalia.fileInfo(wallpaper.path)
      key = -(info and info.mtime or 0)
    else
      key = shuffleKeys[wallpaper.path] or math.random()
      shuffleKeys[wallpaper.path] = key
    end
    items[order] = { wallpaper = wallpaper, key = key, order = order }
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
