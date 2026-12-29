-- Remembers in which order wallpapers were applied, for sorting by recent use.
local history = {}

local MAX_ENTRIES = 300

local places = {} -- path -> number that grows with every change
local newest = 0

local function stateFile()
  local dir = noctalia.pluginDataDir()
  return dir and (dir .. "/recent.json") or nil
end

-- Reads the file afresh, because the bar widget writes to it as well.
function history.refresh()
  places, newest = {}, 0
  local file = stateFile()
  local text = file and noctalia.fileExists(file) and noctalia.readFile(file)
  local saved = text and noctalia.json.decode(text)
  if type(saved) ~= "table" then return end
  -- The file lists the paths from oldest to newest.
  for place, path in ipairs(saved) do
    if type(path) == "string" then
      places[path] = place
      newest = place
    end
  end
end

function history.record(path)
  if not path or path == "" then return end
  history.refresh()
  if places[path] and places[path] == newest then return end
  newest = newest + 1
  places[path] = newest

  local paths = {}
  for known in pairs(places) do
    table.insert(paths, known)
  end
  table.sort(paths, function(a, b) return places[a] < places[b] end)
  local first = math.max(1, #paths - MAX_ENTRIES + 1)
  local file = stateFile()
  if file then
    noctalia.writeFile(file, noctalia.json.encode(table.move(paths, first, #paths, 1, {})))
  end
end

function history.isNewest(path)
  return newest > 0 and places[path] == newest
end

-- Higher for wallpapers used more recently, 0 for those never applied.
function history.place(path)
  return places[path] or 0
end

return history
