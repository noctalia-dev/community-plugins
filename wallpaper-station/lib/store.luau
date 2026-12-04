--!nonstrict
local util = require("./util.luau")

local M = {}

M.SCHEMA = 2

function M.defaultState()
  return {
    schema = M.SCHEMA,
    rotation = {
      paused = false,
      preset = "local",
      nextChangeMs = 0,
      sources = {},
      conflictNotifiedMs = 0,
    },
    history = {},
    noRepeat = {},
    queue = {},
    picks = {},
    favorites = {},
    never = {},
    lastUsed = {},
    seeds = {},
    current = {},
    ui = {
      tab = "local",
      firstRunDone = false,
      search = "",
      layout = "grid",
      selected = {},
      scroll = {},
    },
    savedSearches = {},
    lastRescanMs = 0,
    folderMtimes = {},
  }
end

-- Each entry upgrades from schema (index) to index + 1. Keep them small and total.
M.migrations = {
  [1] = function(state)
    -- Schema 1 stored favorites as a list; schema 2 uses a set keyed by item id.
    if type(state.favorites) == "table" and state.favorites[1] ~= nil then
      local set = {}
      for _, id in ipairs(state.favorites) do
        set[id] = true
      end
      state.favorites = set
    end
    state.never = state.never or {}
    state.schema = 2
    return state
  end,
}

-- Cache files named in saved state (thumbnails, Wallhaven downloads) are only trusted inside
-- the current cache: a path into an older version's cache folder is dropped, and the file is
-- made or fetched again there. Local pictures' own paths are never touched.
function M.dropForeignCachePaths(state, inCache)
  local function walk(t, depth)
    if depth > 6 then
      return
    end
    if type(t.thumb) == "string" and not inCache(t.thumb) then
      t.thumb = nil
    end
    if t.kind == "wallhaven" and type(t.path) == "string" and not inCache(t.path) then
      t.path = nil
    end
    for _, v in pairs(t) do
      if type(v) == "table" then
        walk(v, depth + 1)
      end
    end
  end
  if type(state) == "table" then
    walk(state, 0)
  end
  return state
end

local function fillDefaults(state, defaults)
  for k, v in pairs(defaults) do
    if state[k] == nil then
      state[k] = util.deepCopy(v)
    elseif type(v) == "table" and type(state[k]) == "table" and next(v) ~= nil and v[1] == nil then
      fillDefaults(state[k], v)
    end
  end
  return state
end

function M.migrate(state)
  if type(state) ~= "table" then
    return M.defaultState(), "invalid"
  end
  local schema = tonumber(state.schema) or 1
  if schema > M.SCHEMA then
    return M.defaultState(), "newer"
  end
  while schema < M.SCHEMA do
    local step = M.migrations[schema]
    if step == nil then
      return M.defaultState(), "no-migration"
    end
    state = step(state)
    schema = tonumber(state.schema) or (schema + 1)
  end
  return fillDefaults(state, M.defaultState()), nil
end

function M.decode(text)
  if type(text) ~= "string" or text == "" then
    return M.defaultState(), "empty"
  end
  local ok, value = pcall(noctalia.json.decode, text)
  if not ok or type(value) ~= "table" then
    return M.defaultState(), "corrupt"
  end
  return M.migrate(value)
end

-- Writes to a temp file first so a crash mid-write never leaves a truncated state file.
function M.writeAtomic(path, text)
  local tmp = path .. ".tmp"
  local ok, err = noctalia.writeFile(tmp, text)
  if not ok then
    return false, err
  end
  local renamed, rerr = noctalia.renameFile(tmp, path)
  if not renamed then
    noctalia.removeFile(tmp)
    return false, rerr
  end
  return true
end

function M.new(dir, name)
  local self = {
    path = dir and util.joinPath(dir, name or "state.json") or nil,
    data = M.defaultState(),
    dirty = false,
    lastError = nil,
    loadIssue = nil,
  }

  function self.load()
    if self.path == nil then
      self.loadIssue = "no-dir"
      return self.data
    end
    local text = noctalia.readFile(self.path)
    local data, issue = M.decode(text)
    self.data = data
    self.loadIssue = issue
    if issue == "corrupt" then
      noctalia.renameFile(self.path, self.path .. ".corrupt")
    end
    return data
  end

  function self.markDirty()
    self.dirty = true
  end

  function self.flush()
    if not self.dirty or self.path == nil then
      return true
    end
    local text, encErr = noctalia.json.encode(self.data)
    if text == nil then
      self.lastError = encErr
      return false
    end
    local ok, err = M.writeAtomic(self.path, text)
    if ok then
      self.dirty = false
      self.lastError = nil
    else
      self.lastError = err
    end
    return ok
  end

  return self
end

function M.readJson(path)
  if path == nil then
    return nil
  end
  local text = noctalia.readFile(path)
  if type(text) ~= "string" or text == "" then
    return nil
  end
  local ok, value = pcall(noctalia.json.decode, text)
  if ok then
    return value
  end
  return nil
end

function M.writeJson(path, value)
  if path == nil then
    return false
  end
  local text = noctalia.json.encode(value)
  if text == nil then
    return false
  end
  return M.writeAtomic(path, text)
end

return M
