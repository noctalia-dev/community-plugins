--!nonstrict
-- Read-only lookup of installed plugin manifests, so a `noctalia msg plugin`
-- keybind can show the icon the plugin declares in its own plugin.toml.
--
-- Resolution order:
--   1. A sibling of this plugin in the same source directory (path sources).
--   2. Any materialized git source under Noctalia's state directory.
-- The result is cached per plugin id; a missing manifest falls back to the
-- generic icon in format.luau. Nothing here writes to disk.

local M = {}

local cache = {}       -- "author/plugin" -> glyph, or false when absent
local sources          -- list of materialized source dirs, or false

local function trim(text)
  return (text or ""):gsub("^%s+", ""):gsub("%s+$", "")
end

local function dirname(path)
  return path:match("^(.*)/[^/]*$") or "/"
end

local function readFile(path)
  if not (noctalia and noctalia.readFile) then return nil end
  local contents = noctalia.readFile(path)
  return type(contents) == "string" and contents or nil
end

local function listDir(path)
  if not (noctalia and noctalia.listDir) then return nil end
  local entries = noctalia.listDir(path)
  return type(entries) == "table" and entries or nil
end

-- Only top-level manifest keys matter; stop at the first table header so an
-- entry or setting called `icon` cannot be mistaken for the plugin icon.
local function readManifest(path)
  local text = readFile(path)
  if not text then return nil end

  local manifest = {}
  for line in text:gmatch("[^\r\n]+") do
    local key = trim(line):match("^([%w_]+)%s*=")
    if key then
      if key == "id" then
        manifest.id = trim(line):match('^id%s*=%s*"([^"]*)"')
      elseif key == "icon" then
        manifest.icon = trim(line):match('^icon%s*=%s*"([^"]*)"')
      end
    elseif trim(line):sub(1, 1) == "[" then
      break
    end
  end
  if type(manifest.id) == "string" and type(manifest.icon) == "string" and manifest.icon ~= "" then
    return manifest
  end
  return nil
end

-- The current plugin lives either in a path source (`.../<plugin>`) or in a
-- materialized git source (`.../<source>/<plugin>`); in both cases its parent
-- is a directory that holds sibling plugin directories.
local function localSourceRoot()
  if not (noctalia and noctalia.pluginDir) then return nil end
  local dir = noctalia.pluginDir()
  if type(dir) ~= "string" or dir == "" then return nil end
  return dirname(dir)
end

-- <state>/plugins/data/<author>/<plugin> -> <state>
local function stateRoot()
  if not (noctalia and noctalia.pluginDataDir) then return nil end
  local dir = noctalia.pluginDataDir()
  if type(dir) ~= "string" or dir == "" then return nil end
  return dir:gsub("/+$", ""):match("^(.*)/plugins/data/[^/]+/[^/]+$")
end

local function materializedSources()
  if sources ~= nil then return sources end

  local root = stateRoot()
  local dir = root and (root .. "/plugins/materialized")
  local entries = dir and listDir(dir)
  if not entries or #entries == 0 then
    sources = false
    return sources
  end

  local list = {}
  for _, entry in ipairs(entries) do
    if type(entry) == "string" then
      list[#list + 1] = dir .. "/" .. entry
    end
  end
  sources = #list > 0 and list or false
  return sources
end

local function iconFrom(root, key, name)
  if not root then return nil end
  local manifest = readManifest(root .. "/" .. name .. "/plugin.toml")
  if manifest and manifest.id == key and type(manifest.icon) == "string" and manifest.icon ~= "" then
    return manifest.icon
  end
  return nil
end

-- `id` is any plugin reference such as `author/plugin` or
-- `author/plugin:entry`. Returns the manifest glyph or nil.
function M.glyphFor(id)
  local author, name = tostring(id or ""):match("^([^/:]+)/([^/:]+)")
  if not author or not name then return nil end

  local key = author .. "/" .. name
  local cached = cache[key]
  if cached ~= nil then return cached or nil end

  local icon = iconFrom(localSourceRoot(), key, name)
  if not icon then
    for _, root in ipairs(materializedSources() or {}) do
      icon = iconFrom(root, key, name)
      if icon then break end
    end
  end

  cache[key] = icon or false
  return icon
end

-- Drop per-id glyphs and the materialized source scan so a plugin reload or
-- panel refresh picks up newly installed or edited plugin manifests.
function M.clear()
  cache = {}
  sources = nil
end

return M
