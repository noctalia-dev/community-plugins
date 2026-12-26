--!nonstrict
-- Persistent JSON storage for user presets and active overlay settings.

local M = {}

local function dataDir()
  local ok, dir = pcall(function() return noctalia.pluginDataDir() end)
  if ok and type(dir) == "string" and dir ~= "" then
    return dir
  end
  return nil
end

local function storePath()
  local dir = dataDir()
  if not dir then return nil end
  return dir .. "/presets.json"
end

function M.load()
  local path = storePath()
  if not path then
    return { activePreset = nil, overlayEnabled = nil, customPresets = {} }
  end
  local okEx, exists = pcall(function() return noctalia.fileExists(path) end)
  if not okEx or not exists then
    return { activePreset = nil, overlayEnabled = nil, customPresets = {} }
  end
  local okR, raw = pcall(function() return noctalia.readFile(path) end)
  if not okR or type(raw) ~= "string" or raw == "" then
    return { activePreset = nil, overlayEnabled = nil, customPresets = {} }
  end
  local okD, data = pcall(function() return noctalia.json.decode(raw) end)
  if not okD or type(data) ~= "table" then
    return { activePreset = nil, overlayEnabled = nil, customPresets = {} }
  end
  if type(data.customPresets) ~= "table" then
    data.customPresets = {}
  end
  return data
end

function M.save(data)
  local dir = dataDir()
  local path = storePath()
  if not dir or not path then
    return false
  end
  pcall(function() noctalia.mkdirAll(dir) end)
  local payload = {
    activePreset = type(data.activePreset) == "string" and data.activePreset or nil,
    overlayEnabled = type(data.overlayEnabled) == "boolean" and data.overlayEnabled or nil,
    customPresets = type(data.customPresets) == "table" and data.customPresets or {},
  }
  local okE, encoded = pcall(function() return noctalia.json.encode(payload) end)
  if not okE or type(encoded) ~= "string" then
    return false
  end
  local okW = pcall(function() noctalia.writeFile(path, encoded) end)
  return okW
end

return M
