--!nonstrict
local Model = require("./model.luau")

local Store = {}

local INDEX_VERSION = 1
local INDEX_FILE = "workspaces.json"
local LEGACY_FILE = "ws_default.json"
local counter = 0

local function filePath(name)
  local dir = noctalia.pluginDataDir()
  if dir == nil then
    return nil
  end
  return dir .. "/" .. name
end

local function readJson(name)
  local path = filePath(name)
  local raw = path and noctalia.readFile(path)
  if raw == nil then
    return nil
  end
  local ok, value = pcall(noctalia.json.decode, raw)
  return ok and type(value) == "table" and value or nil
end

local function exists(name)
  local path = filePath(name)
  return path ~= nil and noctalia.fileExists(path)
end

-- Old versions are upgraded in memory and written back on the next save.
local function readWorkspace(name)
  local workspace = readJson(name)
  if workspace == nil or type(workspace.columns) ~= "table" or type(workspace.tasks) ~= "table" then
    return nil
  end
  if #workspace.columns == 0 then
    return nil
  end
  Model.upgradeWorkspace(workspace)
  return workspace.version == Model.WORKSPACE_VERSION and workspace or nil
end

-- Write-then-rename so a shell exit mid-save never leaves half a JSON file.
local function writeJson(name, value)
  local path = filePath(name)
  local encoded = noctalia.json.encode(value, true)
  if path == nil or encoded == nil then
    return false
  end
  local tmp = path .. ".tmp"
  if not noctalia.writeFile(tmp, encoded) then
    return false
  end
  return noctalia.renameFile(tmp, path)
end

function Store.newId(prefix)
  counter += 1
  return string.format("%s_%x%x", prefix, noctalia.nowMs(), counter)
end

function Store.loadIndex()
  local index = readJson(INDEX_FILE)
  if index == nil or index.version ~= INDEX_VERSION or type(index.workspaces) ~= "table" then
    return nil
  end
  for _, entry in ipairs(index.workspaces) do
    if type(entry) ~= "table" or type(entry.id) ~= "string" or type(entry.name) ~= "string" then
      return nil
    end
  end
  return index
end

function Store.indexExists()
  return exists(INDEX_FILE)
end

-- Keeps an index that could not be read. Returns the new file name, or nil if it could not be moved.
function Store.setIndexAside()
  local name = string.format("%s.%d.bad", INDEX_FILE, noctalia.nowMs())
  return noctalia.renameFile(filePath(INDEX_FILE), filePath(name)) and name or nil
end

-- Rebuilds the index from the workspace files; nil when there are none.
-- Files that cannot be read stay listed under their id, so they are not forgotten.
function Store.recoverIndex()
  local dir = noctalia.pluginDataDir()
  local names = dir and noctalia.listDir(dir) or {}
  table.sort(names)
  local index = nil
  for _, name in ipairs(names) do
    local id = string.match(name, "^(ws_%x+)%.json$")
    if id ~= nil then
      local workspace = Store.loadWorkspace(id)
      local label = workspace and workspace.name or id
      if index == nil then
        index = Model.newIndex(id, label)
      else
        index.workspaces[#index.workspaces + 1] = { id = id, name = label }
      end
    end
  end
  return index
end

function Store.saveIndex(index)
  return writeJson(INDEX_FILE, index)
end

function Store.loadWorkspace(id)
  return readWorkspace(id .. ".json")
end

function Store.workspaceExists(id)
  return exists(id .. ".json")
end

function Store.saveWorkspace(workspace)
  return writeJson(workspace.id .. ".json", workspace)
end

function Store.deleteWorkspace(id)
  local path = filePath(id .. ".json")
  return path ~= nil and noctalia.removeFile(path)
end

-- Before workspaces existed, the single board lived in ws_default.json.
function Store.adoptLegacy()
  local workspace = readWorkspace(LEGACY_FILE)
  if workspace ~= nil and Store.saveWorkspace(workspace) then
    noctalia.removeFile(filePath(LEGACY_FILE))
    return workspace
  end
  return nil
end

return Store
