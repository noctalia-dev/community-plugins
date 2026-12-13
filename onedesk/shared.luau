--!nonstrict
-- Shared constants, state keys, data normalizers, and atomic persistence helpers for OneDesk.

local M = {}

M.PLUGIN_ID = "sahulhustles/onedesk"
M.PANEL_ID = "sahulhustles/onedesk:main"
M.SERVICE_ENTRY_ID = "sahulhustles/onedesk:service"
M.WIDGET_ENTRY_ID = "sahulhustles/onedesk:launcher"

-- Shared noctalia.state keys
M.STATE_FILES = "onedesk.files-snapshot"
M.STATE_PREFS = "onedesk.preferences"
M.STATE_CLOCK = "onedesk.clock-tick"
M.STATE_PANEL_OPEN = "onedesk.panel-open"
M.STATE_ACTION = "onedesk.action-request"
M.STATE_STATUS = "onedesk.status-message"

-- Operational caps & CPU budget constants
M.RENDER_FIRST = 24
M.RENDER_STEP = 40
M.SYNC_BATCH_SIZE = 25

function M.trim(value)
  if type(value) ~= "string" then
    return ""
  end
  return (value:gsub("^%s+", ""):gsub("%s+$", ""))
end

function M.safeNonNegInt(value, fallback)
  local n = tonumber(value)
  if type(n) ~= "number" or n ~= n or n == math.huge or n == -math.huge then
    return fallback ~= nil and fallback or 0
  end
  n = math.floor(n)
  if n < 0 then
    return 0
  end
  return n
end

function M.utf8TruncateBytes(str, maxBytes)
  if type(str) ~= "string" then
    return ""
  end
  local limit = math.floor(tonumber(maxBytes) or 0)
  if limit ~= limit or limit <= 0 then
    return ""
  end
  if #str <= limit then
    return str
  end
  local cut = limit
  while cut > 0 do
    local nextByte = string.byte(str, cut + 1)
    if nextByte == nil or nextByte < 0x80 or nextByte >= 0xC0 then
      break
    end
    cut -= 1
  end
  return str:sub(1, cut)
end

function M.formatBytes(bytes)
  local n = tonumber(bytes)
  if type(n) ~= "number" or n ~= n or n == math.huge or n == -math.huge or n < 0 then
    n = 0
  end
  if n < 1024 then
    return tostring(math.floor(n)) .. " B"
  elseif n < 1024 * 1024 then
    return string.format("%.1f KB", n / 1024)
  elseif n < 1024 * 1024 * 1024 then
    return string.format("%.1f MB", n / (1024 * 1024))
  end
  return string.format("%.2f GB", n / (1024 * 1024 * 1024))
end

function M.dataFilePath(filename)
  local dir, err = noctalia.pluginDataDir()
  if not dir or dir == "" then
    return nil, err or "pluginDataDir unavailable"
  end
  local cleanDir = dir:gsub("/+$", "")
  return cleanDir .. "/" .. filename, nil
end

function M.readJsonFile(path)
  if type(path) ~= "string" or path == "" then
    return nil, "invalid path"
  end
  local raw, readErr = noctalia.readFile(path)
  if not raw or raw == "" then
    return nil, readErr or "empty or missing"
  end
  local ok, decoded = pcall(noctalia.json.decode, raw)
  if not ok or type(decoded) ~= "table" then
    return nil, "json decode failed"
  end
  return decoded, nil
end

function M.atomicWriteJson(path, value)
  if type(path) ~= "string" or path == "" then
    return false, "invalid path"
  end
  local okEncode, encoded = pcall(noctalia.json.encode, value, false)
  if not okEncode or type(encoded) ~= "string" then
    return false, "json encode failed"
  end
  local temporary = path .. ".tmp"
  local written, writeErr = noctalia.writeFile(temporary, encoded)
  if not written then
    noctalia.log("onedesk: failed write temp file: " .. tostring(writeErr))
    return false, writeErr or "write failed"
  end
  local renamed, renameErr = noctalia.renameFile(temporary, path)
  if not renamed then
    noctalia.removeFile(temporary)
    noctalia.log("onedesk: failed atomic rename: " .. tostring(renameErr))
    return false, renameErr or "rename failed"
  end
  return true, nil
end

function M.isSafeFilename(name)
  if type(name) ~= "string" or name == "" or #name > 255 or name == "." or name == ".." then
    return false
  end
  if name:find("/", 1, true) or name:find("\0", 1, true) or name:find("[\1-\31\127]") then
    return false
  end
  return true
end

function M.normalizePreferences(raw)
  local prefs = {
    version = 1,
    deskFolder = "",
    activeTab = "files",
    sortBy = "name",
    pinnedFiles = {},
  }
  if type(raw) ~= "table" then
    return prefs
  end
  if type(raw.deskFolder) == "string" then
    prefs.deskFolder = M.trim(raw.deskFolder)
  end
  -- OneDesk is Files-only; normalize legacy activeTab values ("calculator", "clipboard") to "files".
  prefs.activeTab = "files"
  if raw.sortBy == "name" or raw.sortBy == "mtime" or raw.sortBy == "size" then
    prefs.sortBy = raw.sortBy
  end
  if type(raw.pinnedFiles) == "table" then
    local count = 0
    for name, flag in pairs(raw.pinnedFiles) do
      if M.isSafeFilename(name) and flag == true then
        prefs.pinnedFiles[name] = true
        count += 1
        if count >= 200 then
          break
        end
      end
    end
  end
  return prefs
end

return M
