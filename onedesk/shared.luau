--!nonstrict
-- Shared constants, state keys, data normalizers, and atomic persistence helpers for OneDesk.

local M = {}

M.PLUGIN_ID = "sahulhustles/onedesk"
M.PANEL_ID = "sahulhustles/onedesk:main"
M.SERVICE_ENTRY_ID = "sahulhustles/onedesk:service"
M.WIDGET_ENTRY_ID = "sahulhustles/onedesk:launcher"

-- Shared noctalia.state keys
M.STATE_FILES = "onedesk.files-snapshot"
M.STATE_PICKER = "onedesk.picker-state"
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

local function isDangerousUnicodeCodepoint(cp)
  if cp >= 0x0080 and cp <= 0x009F then
    return true
  end
  if cp == 0x00A0 or cp == 0x00AD or cp == 0x034F or cp == 0x061C or cp == 0x115F or cp == 0x1160 or cp == 0x1680 then
    return true
  end
  if cp == 0x17B4 or cp == 0x17B5 or cp == 0x180E then
    return true
  end
  if (cp >= 0x2000 and cp <= 0x200F) or (cp >= 0x2028 and cp <= 0x202F) or (cp >= 0x205F and cp <= 0x206F) then
    return true
  end
  if cp == 0x3000 or cp == 0x3164 or cp == 0xFEFF or cp == 0xFFA0 or (cp >= 0xFFF9 and cp <= 0xFFFB) then
    return true
  end
  return false
end

local function decodeUtf8At(str, i, n)
  local b1 = string.byte(str, i)
  if b1 == nil or b1 < 0x80 then
    return nil, 1
  elseif b1 >= 0xC2 and b1 <= 0xDF then
    if i + 1 > n then
      return nil, 1
    end
    local b2 = string.byte(str, i + 1)
    if b2 < 0x80 or b2 > 0xBF then
      return nil, 1
    end
    return (b1 - 0xC0) * 64 + (b2 - 0x80), 2
  elseif b1 >= 0xE0 and b1 <= 0xEF then
    if i + 2 > n then
      return nil, 1
    end
    local b2, b3 = string.byte(str, i + 1, i + 2)
    if b2 < 0x80 or b2 > 0xBF or b3 < 0x80 or b3 > 0xBF then
      return nil, 1
    end
    local cp = (b1 - 0xE0) * 4096 + (b2 - 0x80) * 64 + (b3 - 0x80)
    if cp < 0x800 or (cp >= 0xD800 and cp <= 0xDFFF) then
      return nil, 1
    end
    return cp, 3
  elseif b1 >= 0xF0 and b1 <= 0xF4 then
    if i + 3 > n then
      return nil, 1
    end
    local b2, b3, b4 = string.byte(str, i + 1, i + 3)
    if b2 < 0x80 or b2 > 0xBF or b3 < 0x80 or b3 > 0xBF or b4 < 0x80 or b4 > 0xBF then
      return nil, 1
    end
    local cp = (b1 - 0xF0) * 262144 + (b2 - 0x80) * 4096 + (b3 - 0x80) * 64 + (b4 - 0x80)
    if cp < 0x10000 or cp > 0x10FFFF then
      return nil, 1
    end
    return cp, 4
  end
  return nil, 1
end

-- Presentation-only injective escaping so control chars, invalid UTF-8, bidi/invisible chars,
-- and leading/trailing spaces cannot create ambiguous labels or collisions with literal backslashes.
function M.escapeDisplayText(str, escapeEdgeSpaces)
  if type(str) ~= "string" then
    return ""
  end
  local n = #str
  if n == 0 then
    return ""
  end

  local firstNonSpace = nil
  local lastNonSpace = nil
  if escapeEdgeSpaces == true then
    for idx = 1, n do
      if string.byte(str, idx) ~= 0x20 then
        firstNonSpace = idx
        break
      end
    end
    if firstNonSpace ~= nil then
      for idx = n, firstNonSpace, -1 do
        if string.byte(str, idx) ~= 0x20 then
          lastNonSpace = idx
          break
        end
      end
    end
  end

  local out = {}
  local i = 1
  while i <= n do
    local b = string.byte(str, i)
    if b < 0x80 then
      if b == 0x5C then
        table.insert(out, "\\\\")
      elseif b == 0x0A then
        table.insert(out, "\\n")
      elseif b == 0x0D then
        table.insert(out, "\\r")
      elseif b == 0x09 then
        table.insert(out, "\\t")
      elseif b < 0x20 or b == 0x7F then
        table.insert(out, string.format("\\x%02X", b))
      elseif b == 0x20 and escapeEdgeSpaces == true and (firstNonSpace == nil or i < firstNonSpace or i > lastNonSpace) then
        table.insert(out, "\\x20")
      else
        table.insert(out, string.char(b))
      end
      i += 1
    else
      local cp, seqLen = decodeUtf8At(str, i, n)
      if cp == nil then
        table.insert(out, string.format("\\x%02X", b))
        i += 1
      elseif isDangerousUnicodeCodepoint(cp) then
        table.insert(out, string.format("\\u{%04X}", cp))
        i += seqLen
      else
        table.insert(out, str:sub(i, i + seqLen - 1))
        i += seqLen
      end
    end
  end
  return table.concat(out)
end

function M.formatFilename(name)
  return M.escapeDisplayText(tostring(name or ""), true)
end

function M.truncateMiddleDisplay(escapedText, maxTokens)
  local text = tostring(escapedText or "")
  local limit = math.floor(tonumber(maxTokens) or 0)
  if limit < 5 or text == "" then
    return text
  end

  local tokens = {}
  local i = 1
  local n = #text
  while i <= n do
    local ch = text:sub(i, i)
    if ch == "\\" then
      local nxt = text:sub(i + 1, i + 1)
      if nxt == "\\" or nxt == "n" or nxt == "r" or nxt == "t" then
        table.insert(tokens, text:sub(i, i + 1))
        i += 2
      elseif nxt == "x" and text:sub(i + 2, i + 3):match("^%x%x$") then
        table.insert(tokens, text:sub(i, i + 3))
        i += 4
      elseif nxt == "u" and text:sub(i + 2, i + 2) == "{" then
        local closeBrace = text:find("}", i + 3, true)
        if closeBrace ~= nil then
          table.insert(tokens, text:sub(i, closeBrace))
          i = closeBrace + 1
        else
          table.insert(tokens, ch)
          i += 1
        end
      else
        table.insert(tokens, ch)
        i += 1
      end
    else
      local _, seqLen = decodeUtf8At(text, i, n)
      local step = seqLen > 0 and seqLen or 1
      table.insert(tokens, text:sub(i, i + step - 1))
      i += step
    end
  end

  if #tokens <= limit then
    return text
  end

  local headCount = math.ceil((limit - 1) / 2)
  local tailCount = math.floor((limit - 1) / 2)
  local parts = {}
  for idx = 1, headCount do
    table.insert(parts, tokens[idx])
  end
  table.insert(parts, "…")
  for idx = #tokens - tailCount + 1, #tokens do
    table.insert(parts, tokens[idx])
  end
  return table.concat(parts)
end

function M.formatFilenameShort(name, maxTokens)
  return M.truncateMiddleDisplay(M.formatFilename(name), maxTokens or 52)
end

function M.formatFilenameList(items, maxShown, maxNameTokens)
  local list = type(items) == "table" and items or {}
  local cap = math.max(1, math.floor(tonumber(maxShown) or 2))
  local nameLimit = math.max(8, math.floor(tonumber(maxNameTokens) or 28))
  local preview = {}
  local full = {}
  local fullCap = 20
  for idx, item in ipairs(list) do
    local rawName = type(item) == "table" and item.name or item
    local fullEsc = M.formatFilename(rawName)
    if idx <= fullCap then
      table.insert(full, fullEsc)
    end
    if idx <= cap then
      table.insert(preview, M.truncateMiddleDisplay(fullEsc, nameLimit))
    end
  end
  local previewText = table.concat(preview, ", ")
  if #list > cap then
    previewText = previewText .. ", +" .. tostring(#list - cap)
  end
  local fullText = table.concat(full, "\n")
  if #list > fullCap then
    fullText = fullText .. "\n... (+" .. tostring(#list - fullCap) .. ")"
  end
  return previewText, fullText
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
  if name:find("/", 1, true) or name:find("\0", 1, true) or name:find("[\1-\9\11-\31\127]") then
    return false
  end
  return true
end

function M.normalizePreferences(raw)
  local prefs = {
    version = 1,
    activeTab = "files",
    sortBy = "name",
    pinnedFiles = {},
  }
  if type(raw) ~= "table" then
    return prefs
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
