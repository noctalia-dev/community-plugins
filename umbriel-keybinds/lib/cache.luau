--!nonstrict
-- Persistent cache for the last successful keybind read.
--
-- The cache lives in Noctalia's per-plugin data directory, never beside the
-- Umbriel config. It is only an optimisation: a missing, stale, or unreadable
-- cache always falls back to a normal read.

local M = {}

local FORMAT = 2
local MAX_BYTES = 4 * 1024 * 1024
local FILE_NAME = "keybinds-cache.json"

local function dataDir()
  local dir = noctalia.pluginDataDir()
  if type(dir) ~= "string" or dir == "" then return nil end
  return dir
end

function M.path()
  local dir = dataDir()
  if not dir then return nil end
  return dir .. "/" .. FILE_NAME
end

local function stat(path)
  local info = noctalia.fileInfo(path)
  if type(info) ~= "table" then
    return { path = path, present = false }
  end
  return {
    path = path,
    present = true,
    size = tonumber(info.size) or 0,
    mtime = tonumber(info.mtime) or 0,
  }
end

-- Record every path the reader tried, including missing includes. A file that
-- appears later must invalidate the cache even though its parent is unchanged.
function M.capture(result, settings)
  settings = settings or {}
  if type(result) ~= "table" or type(result.path) ~= "string" then return nil end

  local deps = {}
  local seen = {}
  local paths = result.checked or result.files or {}
  for _, path in ipairs(paths) do
    if type(path) == "string" and not seen[path] then
      seen[path] = true
      deps[#deps + 1] = stat(path)
    end
  end

  -- `checked` is already represented by the canonical stat records in `deps`;
  -- keep the cached payload projected without mutating the live result.
  local stored = {
    path = result.path,
    groups = result.groups,
    rows = result.rows,
    files = result.files,
    warnings = result.warnings,
  }

  return {
    format = FORMAT,
    settings = {
      path = settings.path or "",
      scanIncludes = settings.scanIncludes == true,
    },
    mainPath = result.path,
    deps = deps,
    result = stored,
  }
end

local function resultShape(value)
  return type(value) == "table"
    and type(value.path) == "string"
    and type(value.groups) == "table"
    and type(value.files) == "table"
    and type(value.warnings) == "table"
    and tonumber(value.rows) ~= nil
end

-- `mainPath` comes from config.resolve(), so a new higher-priority config or a
-- changed saved config path invalidates the entry without reading any config.
function M.matches(record, settings, mainPath)
  settings = settings or {}
  if type(record) ~= "table" or record.format ~= FORMAT then return false end
  if type(mainPath) ~= "string" or record.mainPath ~= mainPath then return false end
  if not resultShape(record.result) or record.result.path ~= mainPath then return false end

  local saved = record.settings
  if type(saved) ~= "table" then return false end
  if saved.path ~= (settings.path or "") then return false end
  if saved.scanIncludes ~= (settings.scanIncludes == true) then return false end

  if type(record.deps) ~= "table" then return false end
  local sawMain = false
  for _, dep in ipairs(record.deps) do
    if type(dep) ~= "table" or type(dep.path) ~= "string" then return false end
    if dep.path == mainPath then sawMain = true end
    local info = noctalia.fileInfo(dep.path)
    if dep.present == true then
      if type(info) ~= "table" then return false end
      if (tonumber(info.size) or 0) ~= (tonumber(dep.size) or 0) then return false end
      if (tonumber(info.mtime) or 0) ~= (tonumber(dep.mtime) or 0) then return false end
    elseif info ~= nil then
      return false
    end
  end

  return sawMain
end

function M.read()
  local path = M.path()
  if not path then return nil end

  local info = noctalia.fileInfo(path)
  if type(info) ~= "table" or info.isDir == true then return nil end
  if (tonumber(info.size) or 0) > MAX_BYTES then return nil end

  local raw = noctalia.readFile(path)
  if not raw then return nil end

  local ok, record = pcall(noctalia.json.decode, raw)
  if not ok or type(record) ~= "table" then return nil end
  return record
end

function M.write(record)
  local path = M.path()
  if not path then return false, "cache directory unavailable" end
  if type(record) ~= "table" then return false, "invalid cache record" end

  local text, encodeError = noctalia.json.encode(record)
  if type(text) ~= "string" then return false, encodeError end
  if #text > MAX_BYTES then return false, "cache is larger than 4 MiB" end

  -- Write beside the cache first so a partial write never replaces a good entry.
  local temporary = path .. ".tmp"
  local ok, writeError = noctalia.writeFile(temporary, text)
  if not ok then return false, writeError end

  local renamed, renameError = noctalia.renameFile(temporary, path)
  if not renamed then
    noctalia.removeFile(temporary)
    return false, renameError
  end
  return true
end

return M
