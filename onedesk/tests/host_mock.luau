--!nonstrict
-- Standalone Noctalia v5 host mock for offline testing of OneDesk.
-- Mirrors production-verified Noctalia v5 APIs plus optional isValidTimezone hook for test coverage.

local files = {}
local dirs = {}
local mtimes = {}
local fileExistsOverrides = {}
local stateValues = {}
local stateWatchers = {}
local configValues = {}
local settingValues = {}
local envVars = { HOME = "/home/test" }
local availableCommands = {}
local asyncRequests = {}
local asyncHandler = nil
local clipboardValue = nil
local validTimezones = {
  UTC = true,
  GMT = true,
  ["America/New_York"] = true,
  ["Europe/London"] = true,
}
local mockOutputs = {
  { name = "eDP-1", width = 1920, height = 1080, scale = 1, focused = true },
}
local mockFocusedOutput = "eDP-1"
local renderCount = 0
local renderedTree = nil
local panelClosedCount = 0
local barGlyph = nil
local barTooltip = nil
local readCounts = {}
local writeCounts = {}
local logMessages = {}
local notifyMessages = {}
local errorNotifications = 0
local updateInterval = nil
local toggledPanels = {}

local function copy(value)
  if type(value) ~= "table" then
    return value
  end
  local result = {}
  for key, item in pairs(value) do
    result[copy(key)] = copy(item)
  end
  return result
end

local function normalize(path)
  if type(path) ~= "string" or path == "" then
    return "."
  end
  local absolute = path:sub(1, 1) == "/"
  local parts = {}
  for part in path:gmatch("[^/]+") do
    if part == ".." then
      if #parts > 0 and parts[#parts] ~= ".." then
        table.remove(parts)
      elseif not absolute then
        table.insert(parts, part)
      end
    elseif part ~= "." and part ~= "" then
      table.insert(parts, part)
    end
  end
  local result = table.concat(parts, "/")
  if absolute then
    return "/" .. result
  end
  if result == "" then
    return "."
  end
  return result
end

local function registerParentDirs(path)
  local norm = normalize(path)
  if norm == "/" then
    dirs["/"] = true
    return
  end
  local prefix = norm:sub(1, 1) == "/" and "" or nil
  if prefix == nil then
    return
  end
  dirs["/"] = true
  local parts = {}
  for part in norm:gmatch("[^/]+") do
    table.insert(parts, part)
  end
  for i = 1, #parts - 1 do
    local dirPath = "/" .. table.concat(parts, "/", 1, i)
    dirs[dirPath] = true
  end
end

local function ensureBaseDirs()
  dirs["/"] = true
  dirs["/plugin"] = true
  dirs["/data"] = true
  dirs["/home"] = true
  dirs["/home/test"] = true
end

ensureBaseDirs()

local function directoryEntries(path)
  local norm = normalize(path)
  local hasDir = dirs[norm] == true
  local prefix = norm == "/" and "/" or (norm:gsub("/+$", "") .. "/")
  local names = {}
  for file in pairs(files) do
    if file:sub(1, #prefix) == prefix then
      hasDir = true
      local rest = file:sub(#prefix + 1)
      local name = rest:match("^([^/]+)")
      if name ~= nil and name ~= "" then
        names[name] = true
      end
    end
  end
  for dir in pairs(dirs) do
    if dir ~= norm and dir:sub(1, #prefix) == prefix then
      hasDir = true
      local rest = dir:sub(#prefix + 1)
      local name = rest:match("^([^/]+)")
      if name ~= nil and name ~= "" then
        names[name] = true
      end
    end
  end
  if not hasDir then
    return nil
  end
  local result = {}
  for name in pairs(names) do
    table.insert(result, name)
  end
  table.sort(result)
  return result
end

-- Pure-Luau JSON encoder/decoder so tests and atomicWriteJson produce real JSON.
local function jsonEscapeString(str)
  local out = { '"' }
  for i = 1, #str do
    local ch = str:sub(i, i)
    local b = string.byte(ch)
    if ch == '"' then
      table.insert(out, '\\"')
    elseif ch == "\\" then
      table.insert(out, "\\\\")
    elseif ch == "\b" then
      table.insert(out, "\\b")
    elseif ch == "\f" then
      table.insert(out, "\\f")
    elseif ch == "\n" then
      table.insert(out, "\\n")
    elseif ch == "\r" then
      table.insert(out, "\\r")
    elseif ch == "\t" then
      table.insert(out, "\\t")
    elseif b < 32 then
      table.insert(out, string.format("\\u%04x", b))
    else
      table.insert(out, ch)
    end
  end
  table.insert(out, '"')
  return table.concat(out)
end

local function isArrayTable(tbl)
  local count = 0
  local maxIndex = 0
  for k in pairs(tbl) do
    if type(k) ~= "number" or k < 1 or k % 1 ~= 0 then
      return false
    end
    count += 1
    if k > maxIndex then
      maxIndex = k
    end
  end
  return count > 0 and maxIndex == count
end

local function jsonEncodeValue(value, pretty, depth, seen)
  local t = type(value)
  if value == nil then
    return "null"
  elseif t == "boolean" then
    return value and "true" or "false"
  elseif t == "number" then
    if value ~= value or value == math.huge or value == -math.huge then
      return "null"
    end
    return tostring(value)
  elseif t == "string" then
    return jsonEscapeString(value)
  elseif t == "table" then
    if seen[value] then
      error("circular reference in json.encode")
    end
    seen[value] = true
    local indent = pretty and string.rep("  ", depth) or ""
    local nextIndent = pretty and string.rep("  ", depth + 1) or ""
    local sep = pretty and ",\n" or ","
    local colon = pretty and ": " or ":"
    local res
    if isArrayTable(value) then
      local parts = {}
      for i = 1, #value do
        table.insert(parts, nextIndent .. jsonEncodeValue(value[i], pretty, depth + 1, seen))
      end
      if pretty then
        res = "[\n" .. table.concat(parts, sep) .. "\n" .. indent .. "]"
      else
        res = "[" .. table.concat(parts, sep) .. "]"
      end
    else
      local keys = {}
      for k in pairs(value) do
        if type(k) == "string" or type(k) == "number" then
          table.insert(keys, k)
        end
      end
      table.sort(keys, function(a, b)
        return tostring(a) < tostring(b)
      end)
      if #keys == 0 then
        res = "{}"
      else
        local parts = {}
        for _, k in ipairs(keys) do
          local encodedVal = jsonEncodeValue(value[k], pretty, depth + 1, seen)
          table.insert(parts, nextIndent .. jsonEscapeString(tostring(k)) .. colon .. encodedVal)
        end
        if pretty then
          res = "{\n" .. table.concat(parts, sep) .. "\n" .. indent .. "}"
        else
          res = "{" .. table.concat(parts, sep) .. "}"
        end
      end
    end
    seen[value] = nil
    return res
  end
  error("unsupported type in json.encode: " .. t)
end

local function utf8FromCodepoint(cp)
  if cp <= 0x7F then
    return string.char(cp)
  elseif cp <= 0x7FF then
    return string.char(0xC0 + math.floor(cp / 64), 0x80 + (cp % 64))
  elseif cp <= 0xFFFF then
    return string.char(
      0xE0 + math.floor(cp / 4096),
      0x80 + (math.floor(cp / 64) % 64),
      0x80 + (cp % 64)
    )
  end
  return "?"
end

local function jsonDecodeValue(raw)
  if type(raw) ~= "string" then
    return nil, "expected JSON string"
  end
  local pos = 1
  local len = #raw

  local function skipWs()
    local _, nextPos = raw:find("^[ \t\r\n]*", pos)
    if nextPos then
      pos = nextPos + 1
    end
  end

  local parseValue

  local function parseString()
    pos += 1 -- skip opening quote
    local out = {}
    while pos <= len do
      local ch = raw:sub(pos, pos)
      if ch == '"' then
        pos += 1
        return table.concat(out)
      elseif ch == "\\" then
        pos += 1
        local esc = raw:sub(pos, pos)
        if esc == "" then
          error("unterminated escape")
        elseif esc == '"' or esc == "\\" or esc == "/" then
          table.insert(out, esc)
          pos += 1
        elseif esc == "b" then
          table.insert(out, "\b")
          pos += 1
        elseif esc == "f" then
          table.insert(out, "\f")
          pos += 1
        elseif esc == "n" then
          table.insert(out, "\n")
          pos += 1
        elseif esc == "r" then
          table.insert(out, "\r")
          pos += 1
        elseif esc == "t" then
          table.insert(out, "\t")
          pos += 1
        elseif esc == "u" then
          local hex = raw:sub(pos + 1, pos + 4)
          local cp = tonumber(hex, 16)
          if #hex ~= 4 or cp == nil then
            error("invalid unicode escape")
          end
          table.insert(out, utf8FromCodepoint(cp))
          pos += 5
        else
          error("invalid escape: \\" .. esc)
        end
      else
        table.insert(out, ch)
        pos += 1
      end
    end
    error("unterminated string")
  end

  local function parseNumber()
    local numStr = raw:match("^%-?%d+%.?%d*[eE]?[%+%-]?%d*", pos)
    local val = tonumber(numStr)
    if val == nil then
      error("invalid number at " .. pos)
    end
    pos += #numStr
    return val
  end

  local function parseArray()
    pos += 1 -- skip [
    local arr = {}
    skipWs()
    if raw:sub(pos, pos) == "]" then
      pos += 1
      return arr
    end
    while pos <= len do
      local v = parseValue()
      table.insert(arr, v)
      skipWs()
      local ch = raw:sub(pos, pos)
      if ch == "]" then
        pos += 1
        return arr
      elseif ch == "," then
        pos += 1
      else
        error("expected ',' or ']' at " .. pos)
      end
    end
    error("unterminated array")
  end

  local function parseObject()
    pos += 1 -- skip {
    local obj = {}
    skipWs()
    if raw:sub(pos, pos) == "}" then
      pos += 1
      return obj
    end
    while pos <= len do
      skipWs()
      if raw:sub(pos, pos) ~= '"' then
        error("expected string key at " .. pos)
      end
      local key = parseString()
      skipWs()
      if raw:sub(pos, pos) ~= ":" then
        error("expected ':' at " .. pos)
      end
      pos += 1
      local val = parseValue()
      obj[key] = val
      skipWs()
      local ch = raw:sub(pos, pos)
      if ch == "}" then
        pos += 1
        return obj
      elseif ch == "," then
        pos += 1
      else
        error("expected ',' or '}' at " .. pos)
      end
    end
    error("unterminated object")
  end

  parseValue = function()
    skipWs()
    local ch = raw:sub(pos, pos)
    if ch == '"' then
      return parseString()
    elseif ch == "{" then
      return parseObject()
    elseif ch == "[" then
      return parseArray()
    elseif ch == "t" and raw:sub(pos, pos + 3) == "true" then
      pos += 4
      return true
    elseif ch == "f" and raw:sub(pos, pos + 4) == "false" then
      pos += 5
      return false
    elseif ch == "n" and raw:sub(pos, pos + 3) == "null" then
      pos += 4
      return nil
    elseif ch == "-" or (ch >= "0" and ch <= "9") then
      return parseNumber()
    end
    error("unexpected character '" .. ch .. "' at " .. pos)
  end

  local ok, result = pcall(function()
    local val = parseValue()
    skipWs()
    if pos <= len then
      error("trailing characters at " .. pos)
    end
    return val
  end)
  if not ok then
    return nil, tostring(result)
  end
  return result, nil
end

local function translation(key, substitutions)
  local value = tostring(key or "")
  for name, replacement in pairs(substitutions or {}) do
    local safeRepl = tostring(replacement):gsub("%%", "%%%%")
    value = value:gsub("{" .. name .. "}", safeRepl)
  end
  return value
end

local noctalia = {
  tr = translation,
  getenv = function(name)
    return envVars[name]
  end,
  expandPath = function(path)
    if type(path) ~= "string" then
      return ""
    end
    local home = envVars.HOME or "/home/test"
    if path == "~" then
      return normalize(home)
    elseif path:sub(1, 2) == "~/" then
      return normalize(home .. path:sub(2))
    end
    return normalize(path)
  end,
  fileExists = function(path)
    local norm = normalize(path)
    if fileExistsOverrides[norm] ~= nil then
      return fileExistsOverrides[norm]
    end
    if files[norm] ~= nil then
      return true
    end
    return dirs[norm] == true or directoryEntries(norm) ~= nil
  end,
  fileInfo = function(path)
    local norm = normalize(path)
    if files[norm] ~= nil then
      return { size = #files[norm], mtime = mtimes[norm] or 0, isDir = false }, nil
    end
    if dirs[norm] == true or directoryEntries(norm) ~= nil then
      return { size = 0, mtime = mtimes[norm] or 0, isDir = true }, nil
    end
    return nil, "missing"
  end,
  listDir = function(path)
    local values = directoryEntries(path)
    if values ~= nil then
      return values, nil
    end
    return nil, "missing"
  end,
  readFile = function(path)
    local norm = normalize(path)
    readCounts[norm] = (readCounts[norm] or 0) + 1
    local content = files[norm]
    if content ~= nil then
      return content, nil
    end
    return nil, "missing"
  end,
  writeFile = function(path, content)
    local norm = normalize(path)
    registerParentDirs(norm)
    files[norm] = tostring(content or "")
    mtimes[norm] = os.time()
    writeCounts[norm] = (writeCounts[norm] or 0) + 1
    return true, nil
  end,
  renameFile = function(from, to)
    local fromNorm = normalize(from)
    local toNorm = normalize(to)
    if files[fromNorm] == nil then
      return false, "missing"
    end
    registerParentDirs(toNorm)
    files[toNorm] = files[fromNorm]
    mtimes[toNorm] = mtimes[fromNorm] or os.time()
    files[fromNorm] = nil
    mtimes[fromNorm] = nil
    return true, nil
  end,
  removeFile = function(path)
    local norm = normalize(path)
    if files[norm] == nil then
      return false, "missing"
    end
    files[norm] = nil
    mtimes[norm] = nil
    return true, nil
  end,
  pluginDir = function()
    return "/plugin"
  end,
  pluginDataDir = function()
    return "/data"
  end,
  commandExists = function(name)
    return availableCommands[name] == true
  end,
  getConfig = function(key)
    return copy(configValues[key])
  end,
  getSetting = function(section)
    return copy(settingValues[section])
  end,
  outputs = function()
    return copy(mockOutputs)
  end,
  focusedOutputName = function()
    return mockFocusedOutput
  end,
  wallpaperPath = function(_outputName)
    return ""
  end,
  loadFont = function(_relPath)
    return nil
  end,
  getColor = function(_role)
    return nil
  end,
  clipboardText = function()
    return clipboardValue
  end,
  isValidTimezone = function(tz)
    if type(tz) ~= "string" or tz == "" then
      return false
    end
    return validTimezones[tz] == true
  end,
  openColorPicker = function(_hex, _cb)
    return false
  end,
  notify = function(title, msg)
    table.insert(notifyMessages, { title = title, msg = msg })
  end,
  notifyError = function(title, msg)
    errorNotifications += 1
    table.insert(notifyMessages, { title = title, msg = msg, isError = true })
  end,
  log = function(msg)
    table.insert(logMessages, tostring(msg or ""))
  end,
  togglePanel = function(id)
    table.insert(toggledPanels, id)
  end,
  setUpdateInterval = function(value)
    updateInterval = value
  end,
  formatTime = function(pattern, ts, tz)
    local fmt = (type(pattern) == "string" and pattern ~= "") and pattern or "%c"
    if tz == "UTC" or tz == "GMT" then
      fmt = "!" .. fmt
    end
    local ok, formatted = pcall(os.date, fmt, tonumber(ts) or os.time())
    if ok and type(formatted) == "string" then
      return formatted
    end
    return tostring(os.date("%Y-%m-%d %H:%M:%S", tonumber(ts) or os.time()))
  end,
  runAsync = function(command, callback, timeoutMs)
    local req = {
      command = copy(command),
      callback = callback,
      timeoutMs = timeoutMs,
      completed = false,
    }
    table.insert(asyncRequests, req)
    if type(asyncHandler) == "function" then
      req.completed = true
      local result = asyncHandler(copy(command), timeoutMs)
      if type(callback) == "function" then
        callback(result)
      end
    end
    return true
  end,
  json = {
    decode = function(raw)
      return jsonDecodeValue(raw)
    end,
    encode = function(value, pretty)
      local ok, encoded = pcall(jsonEncodeValue, value, pretty == true, 0, {})
      if not ok then
        return nil, tostring(encoded)
      end
      return encoded, nil
    end,
  },
  state = {
    get = function(key)
      return copy(stateValues[key])
    end,
    set = function(key, value)
      stateValues[key] = copy(value)
      for _, watcher in ipairs(stateWatchers[key] or {}) do
        watcher(copy(value))
      end
    end,
    watch = function(key, callback)
      stateWatchers[key] = stateWatchers[key] or {}
      table.insert(stateWatchers[key], callback)
    end,
  },
}

local function node(kind)
  return function(props, children)
    return { type = kind, props = props or {}, children = children or {} }
  end
end

-- Production-verified ui.* constructors only.
local ui = {}
for _, kind in ipairs({
  "column",
  "row",
  "box",
  "label",
  "fillLabel",
  "glyph",
  "image",
  "separator",
  "button",
  "input",
  "scroll",
}) do
  ui[kind] = node(kind)
end

local panel = {
  render = function(tree)
    renderCount += 1
    renderedTree = tree
  end,
  close = function()
    panelClosedCount += 1
  end,
}

local barWidget = {
  setGlyph = function(name)
    barGlyph = name
  end,
  setTooltip = function(text)
    barTooltip = text
  end,
}

return {
  noctalia = noctalia,
  ui = ui,
  panel = panel,
  barWidget = barWidget,
  resetRuntime = function()
    files = {}
    dirs = {}
    mtimes = {}
    fileExistsOverrides = {}
    ensureBaseDirs()
    stateValues = {}
    stateWatchers = {}
    configValues = {}
    settingValues = {}
    envVars = { HOME = "/home/test" }
    availableCommands = {}
    asyncRequests = {}
    asyncHandler = nil
    clipboardValue = nil
    mockOutputs = {
      { name = "eDP-1", width = 1920, height = 1080, scale = 1, focused = true },
    }
    mockFocusedOutput = "eDP-1"
    renderCount = 0
    renderedTree = nil
    panelClosedCount = 0
    barGlyph = nil
    barTooltip = nil
    readCounts = {}
    writeCounts = {}
    logMessages = {}
    notifyMessages = {}
    errorNotifications = 0
    updateInterval = nil
    toggledPanels = {}
  end,
  setFiles = function(value)
    files = {}
    dirs = {}
    mtimes = {}
    fileExistsOverrides = {}
    ensureBaseDirs()
    for path, content in pairs(value or {}) do
      local norm = normalize(path)
      registerParentDirs(norm)
      files[norm] = content
    end
  end,
  setFile = function(path, content, mtime)
    local norm = normalize(path)
    registerParentDirs(norm)
    files[norm] = content
    if mtime ~= nil then
      mtimes[norm] = mtime
    end
  end,
  setDir = function(path, mtime)
    local norm = normalize(path)
    registerParentDirs(norm)
    dirs[norm] = true
    if mtime ~= nil then
      mtimes[norm] = mtime
    end
  end,
  setFileExists = function(path, value)
    fileExistsOverrides[normalize(path)] = value
  end,
  setConfig = function(values)
    configValues = values or {}
  end,
  setSetting = function(section, value)
    settingValues[section] = value
  end,
  setEnv = function(values)
    envVars = values or { HOME = "/home/test" }
  end,
  setAvailableCommands = function(values)
    availableCommands = values or {}
  end,
  setClipboardText = function(value)
    clipboardValue = value
  end,
  setOutputs = function(outputs, focusedName)
    mockOutputs = outputs or {}
    mockFocusedOutput = focusedName
  end,
  setAsyncHandler = function(fn)
    asyncHandler = fn
  end,
  asyncLaunchCount = function()
    return #asyncRequests
  end,
  asyncRequests = function()
    return asyncRequests
  end,
  completeAsync = function(index, result)
    local request = asyncRequests[index]
    if request == nil or request.completed then
      return false
    end
    request.completed = true
    if request.callback ~= nil then
      request.callback(result)
    end
    return true
  end,
  renderCount = function()
    return renderCount
  end,
  renderedTree = function()
    return renderedTree
  end,
  panelClosedCount = function()
    return panelClosedCount
  end,
  barGlyph = function()
    return barGlyph
  end,
  barTooltip = function()
    return barTooltip
  end,
  readCount = function(path)
    return readCounts[normalize(path)] or 0
  end,
  writeCount = function(path)
    return writeCounts[normalize(path)] or 0
  end,
  fileContent = function(path)
    return files[normalize(path)]
  end,
  errorNotificationCount = function()
    return errorNotifications
  end,
  notifications = function()
    return notifyMessages
  end,
  logs = function()
    return logMessages
  end,
  stateValue = function(key)
    return copy(stateValues[key])
  end,
  updateInterval = function()
    return updateInterval
  end,
  toggledPanels = function()
    return toggledPanels
  end,
}
