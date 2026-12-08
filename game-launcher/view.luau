-- Remembered panel view ("list" or "grid") shared by both panels.
--
-- Each entry runs in its own VM, so this module's cache is per entry: the file
-- under pluginDataDir() is the durable copy, the state key is how the entries
-- share live toggles.
local FILE = "view.json"
local STATE_KEY = "view_mode"
local DEFAULT = "list"
local MODES = { list = true, grid = true }

local M = {}
local cache = nil

local function validMode(mode)
  return type(mode) == "string" and MODES[mode] == true
end

local function dataFile()
  local ok, dir = pcall(noctalia.pluginDataDir)
  if not ok or type(dir) ~= "string" or dir == "" then return nil end
  return dir .. "/" .. FILE
end

local function readMode()
  local path = dataFile()
  if path == nil then return DEFAULT end
  local content = noctalia.readFile(path)
  if type(content) ~= "string" or content == "" then return DEFAULT end
  local ok, decoded = pcall(noctalia.json.decode, content)
  if not ok or type(decoded) ~= "table" or not validMode(decoded.mode) then return DEFAULT end
  return decoded.mode
end

local function writeMode(mode)
  local path = dataFile()
  if path == nil then return end
  local ok, encoded = pcall(noctalia.json.encode, { mode = mode })
  if not ok or encoded == nil then return end
  noctalia.writeFile(path, encoded)
end

function M.current()
  local ok, shared = pcall(noctalia.state.get, STATE_KEY)
  if ok and validMode(shared) then
    cache = shared
    return cache
  end
  if cache == nil then cache = readMode() end
  pcall(noctalia.state.set, STATE_KEY, cache)
  return cache
end

function M.isGrid()
  return M.current() == "grid"
end

function M.toggle()
  local mode = M.current() == "grid" and "list" or "grid"
  cache = mode
  pcall(noctalia.state.set, STATE_KEY, mode)
  writeMode(mode)
  return mode
end

return M
