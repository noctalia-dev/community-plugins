--!nonstrict
-- Shared helpers for reading the saved Umbriel output preset files.

local displays = require("./outputs.luau")

local M = {}

local function configuredPath(key, fallback)
  local value = noctalia.getConfig(key)
  if type(value) ~= "string" or value == "" then
    value = fallback
  end
  return noctalia.expandPath(value)
end

function M.presetsDir()
  return configuredPath("presets_dir", "~/.config/umbriel/outputs-presets")
end

function M.presetPath(name)
  return M.presetsDir() .. "/" .. name .. ".toml"
end

-- Strips comments and insignificant whitespace so two outputs files that only
-- differ in formatting or generated header compare equal.
function M.normalize(text)
  local kept = {}
  for line in string.gmatch(text, "[^\r\n]+") do
    local trimmed = noctalia.string.trim(line)
    if trimmed ~= "" and string.sub(trimmed, 1, 1) ~= "#" then
      table.insert(kept, trimmed)
    end
  end
  return table.concat(kept, "\n")
end

-- Sorted preset names (file stems, without .toml). An absent directory holds no
-- presets yet; an unreadable one is reported.
function M.list()
  local dir = M.presetsDir()
  if not noctalia.fileExists(dir) then
    return {}, nil
  end
  local entries, err = noctalia.listDir(dir)
  if entries == nil then
    return nil, err
  end
  local names = {}
  for _, entry in ipairs(entries) do
    local stem = string.match(entry, "^(.-)%.toml$")
    if stem ~= nil then
      table.insert(names, stem)
    end
  end
  table.sort(names)
  return names, nil
end

function M.read(name)
  return noctalia.readFile(M.presetPath(name))
end

-- Name of the saved preset whose contents match the live outputs file, or nil
-- when the live layout is custom or modified.
function M.active()
  local path = displays.path()
  if path == nil then
    return nil
  end
  local live = noctalia.readFile(path)
  if live == nil then
    return nil
  end
  local liveNormalized = M.normalize(live)
  local names = M.list() or {}
  for _, name in ipairs(names) do
    local content = M.read(name)
    if content ~= nil and M.normalize(content) == liveNormalized then
      return name
    end
  end
  return nil
end

-- Whether `name` is usable as a preset file name: no path separators, no
-- leading dot, no control characters.
function M.validName(name)
  if name == "" or name == "." or name == ".." then
    return false
  end
  if string.sub(name, 1, 1) == "." then
    return false
  end
  if string.find(name, "[/\\]") ~= nil or string.find(name, "[%c]") ~= nil then
    return false
  end
  return true
end

return M
