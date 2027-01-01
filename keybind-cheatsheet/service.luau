--!nonstrict
-- Cache-first keybind data service for Mango, Hyprland, and Niri.
--
-- The active configuration is parsed once during script startup and only
-- again after a relevant settings change or explicit refresh request. There
-- is no update interval, filesystem watcher, polling loop, or persistent
-- subprocess.

local noctalia = noctalia
if noctalia == nil then
  local host = require("./tests/host_mock")
  noctalia = host.noctalia
end

local SNAPSHOT_KEY = "keybind-cheatsheet.snapshot"
local REFRESH_REQUEST_KEY = "keybind-cheatsheet.refresh-request"
local SELF_TEST_REQUEST_KEY = "keybind-cheatsheet.self-test-request"
local PARSE_STEP_KEY = "keybind-cheatsheet.parse-step"
local SELF_TEST_STEP_KEY = "keybind-cheatsheet.self-test-step"
local MAX_PARSE_DEPTH = 32
local MAX_PARSE_FILES = 256
local BINDINGS_CACHE_FILE = "bindings-cache.json"
local CACHE_SCHEMA = 1

local refreshing = false
local refreshQueued = false
local refreshGeneration = 0
local lastGood = nil

local function tr(key, values)
  return noctalia.tr(key, values)
end

local function trim(value)
  local result = (value or ""):gsub("^%s+", ""):gsub("%s+$", "")
  return result
end

local function lower(value)
  return string.lower(value or "")
end

local function startsWith(value, prefix)
  return value:sub(1, #prefix) == prefix
end

local function configString(key, fallback)
  local value = noctalia.getConfig(key)
  if type(value) ~= "string" or trim(value) == "" then
    return fallback
  end
  return trim(value)
end

local function pathDirname(path)
  local clean = (path or ""):gsub("/+$", "")
  local parent = clean:match("^(.*)/[^/]*$")
  if parent == nil or parent == "" then
    return clean:sub(1, 1) == "/" and "/" or "."
  end
  return parent
end

local function pathJoin(base, child)
  if child == nil or child == "" then
    return base
  end
  if child:sub(1, 1) == "/" then
    return child
  end
  if base == "/" then
    return "/" .. child
  end
  return (base:gsub("/+$", "")) .. "/" .. child
end

local function normalizePath(path)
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
    result = "/" .. result
  end
  if result == "" then
    return absolute and "/" or "."
  end
  return result
end

local function expandEnvironment(path)
  local expanded = path:gsub("%${([%w_]+)}", function(name)
    return noctalia.getenv(name) or "${" .. name .. "}"
  end)
  expanded = expanded:gsub("%$HOME", noctalia.getenv("HOME") or "~")
  return noctalia.expandPath(expanded)
end

local function unquote(value)
  local result = trim(value)
  if #result >= 2 then
    local first = result:sub(1, 1)
    local last = result:sub(-1)
    if (first == "\"" and last == "\"") or (first == "'" and last == "'") then
      result = result:sub(2, -2)
    end
  end
  return result
end

local function resolvePath(value, includingFile)
  local path = expandEnvironment(unquote(value))
  if path:sub(1, 1) ~= "/" then
    path = pathJoin(pathDirname(includingFile), path)
  end
  return normalizePath(path)
end

local function hasGlob(path)
  return path:find("*", 1, true) ~= nil
    or path:find("?", 1, true) ~= nil
    or path:find("[", 1, true) ~= nil
end

local LUA_PATTERN_MAGIC = {
  ["^"] = true,
  ["$"] = true,
  ["("] = true,
  [")"] = true,
  ["%"] = true,
  ["."] = true,
  ["+"] = true,
  ["-"] = true,
  ["]"] = true,
}

local function globPattern(segment)
  local result = { "^" }
  local index = 1
  while index <= #segment do
    local char = segment:sub(index, index)
    if char == "*" then
      table.insert(result, ".*")
    elseif char == "?" then
      table.insert(result, ".")
    elseif char == "[" then
      local closing = segment:find("]", index + 1, true)
      if closing ~= nil then
        table.insert(result, segment:sub(index, closing))
        index = closing
      else
        table.insert(result, "%[")
      end
    elseif LUA_PATTERN_MAGIC[char] then
      table.insert(result, "%" .. char)
    else
      table.insert(result, char)
    end
    index += 1
  end
  table.insert(result, "$")
  return table.concat(result)
end

local function expandGlob(path, context)
  if not hasGlob(path) then
    -- Read explicit paths directly. A separate existence check can race with
    -- atomic Home Manager symlink replacement and suppress a readable file.
    return { path }
  end

  local candidates = { path:sub(1, 1) == "/" and "/" or "." }
  for segment in path:gmatch("[^/]+") do
    local nextCandidates = {}
    if hasGlob(segment) then
      local pattern = globPattern(segment)
      for _, base in ipairs(candidates) do
        local entries = noctalia.listDir(base)
        if entries ~= nil then
          table.sort(entries)
          for _, name in ipairs(entries) do
            if name:match(pattern) then
              table.insert(nextCandidates, normalizePath(pathJoin(base, name)))
            end
          end
        end
      end
    else
      for _, base in ipairs(candidates) do
        table.insert(nextCandidates, normalizePath(pathJoin(base, segment)))
      end
    end
    candidates = nextCandidates
  end

  local files = {}
  for _, candidate in ipairs(candidates) do
    local info = noctalia.fileInfo(candidate)
    if info ~= nil and not info.isDir then
      table.insert(files, candidate)
    end
  end
  table.sort(files)
  if context ~= nil and hasGlob(path) then
    local snapshot = {}
    for _, file in ipairs(files) do table.insert(snapshot, file) end
    table.insert(context.globs, { pattern = path, files = snapshot })
  end
  return files
end

local function extractTrailingDescription(line)
  local ending = line:sub(-1)
  local startIndex, description
  if ending == "\"" then
    startIndex, _, description = line:find("#%s*\"([^\"]*)\"%s*$")
  elseif ending == "'" then
    startIndex, _, description = line:find("#%s*'([^']*)'%s*$")
  end
  if startIndex == nil then
    return line, ""
  end
  return trim(line:sub(1, startIndex - 1)), trim(description)
end

local function splitCsv(value, maximumParts)
  if value:find("\"", 1, true) == nil and value:find("'", 1, true) == nil
    and value:find("\\", 1, true) == nil then
    local parts = {}
    local startIndex = 1
    while maximumParts == nil or #parts < maximumParts - 1 do
      local comma = value:find(",", startIndex, true)
      if comma == nil then break end
      table.insert(parts, trim(value:sub(startIndex, comma - 1)))
      startIndex = comma + 1
    end
    table.insert(parts, trim(value:sub(startIndex)))
    return parts
  end

  local parts = {}
  local current = {}
  local quote = nil
  local escaped = false
  local index = 1
  while index <= #value do
    local char = value:sub(index, index)
    if escaped then
      table.insert(current, char)
      escaped = false
    elseif char == "\\" and quote ~= nil then
      table.insert(current, char)
      escaped = true
    elseif quote ~= nil then
      table.insert(current, char)
      if char == quote then
        quote = nil
      end
    elseif char == "\"" or char == "'" then
      quote = char
      table.insert(current, char)
    elseif char == "," and (maximumParts == nil or #parts < maximumParts - 1) then
      table.insert(parts, trim(table.concat(current)))
      current = {}
    else
      table.insert(current, char)
    end
    index += 1
  end
  table.insert(parts, trim(table.concat(current)))
  return parts
end

local MODIFIER_ORDER = { "SUPER", "CTRL", "SHIFT", "ALT", "MOD2", "MOD3", "MOD5" }
local KNOWN_MODIFIERS = { SUPER = true, CTRL = true, SHIFT = true, ALT = true, MOD2 = true, MOD3 = true, MOD5 = true }
local MODIFIER_ALIASES = {
  LOGO = "SUPER",
  WIN = "SUPER",
  MOD4 = "SUPER",
  CONTROL = "CTRL",
  MOD1 = "ALT",
}

local function expandHyprVariables(value, variables)
  local previous = value
  for _ = 1, 8 do
    local expanded = previous:gsub("%$([%w_]+)", function(name)
      return variables[name] or "$" .. name
    end)
    if expanded == previous then
      break
    end
    previous = expanded
  end
  return previous
end

local function normalizeModifiers(value, variables)
  local raw = expandHyprVariables(value or "", variables or {})
  raw = raw:gsub("%+", " "):gsub("|", " "):gsub(",", " ")
  local present = {}
  local unknown = {}
  for token in raw:gmatch("[^%s]+") do
    local upper = string.upper(token)
    upper = MODIFIER_ALIASES[upper] or upper
    if upper ~= "NONE" and upper ~= "" then
      if KNOWN_MODIFIERS[upper] then
        present[upper] = true
      elseif not present[upper] then
        present[upper] = true
        table.insert(unknown, upper)
      end
    end
  end
  local result = {}
  for _, name in ipairs(MODIFIER_ORDER) do
    if present[name] then
      table.insert(result, name)
    end
  end
  for _, name in ipairs(unknown) do
    table.insert(result, name)
  end
  return result
end

local function bindingIdentity(binding)
  return table.concat({
    binding.compositor or "",
    binding.bindingType or "",
    table.concat(binding.modifiers or {}, "+"),
    binding.key or "",
    binding.action or "",
    binding.submap or "",
  }, "|")
end

-- XKB keycodes (evdev + 8) that position-bound keys (`code:N`) most often
-- use: the number row and the keypad. Any other code stays `code:N`.
local KEYCODE_NAMES = {
  [10] = "1", [11] = "2", [12] = "3", [13] = "4", [14] = "5",
  [15] = "6", [16] = "7", [17] = "8", [18] = "9", [19] = "0",
  [63] = "KP_Multiply", [79] = "KP_7", [80] = "KP_8", [81] = "KP_9",
  [82] = "KP_Subtract", [83] = "KP_4", [84] = "KP_5", [85] = "KP_6",
  [86] = "KP_Add", [87] = "KP_1", [88] = "KP_2", [89] = "KP_3",
  [90] = "KP_0", [91] = "KP_Decimal", [104] = "KP_Enter", [106] = "KP_Divide",
}

local function keyName(key)
  local code = tonumber(key:match("^code:(%d+)$"))
  return code ~= nil and KEYCODE_NAMES[code] or key
end

local function addBinding(target, binding)
  binding.description = trim(binding.description)
  binding.category = trim(binding.category)
  binding.baseCategory = binding.category
  binding.action = trim(binding.action)
  binding.key = keyName(trim(binding.key))
  binding.modifiers = binding.modifiers or {}
  binding.id = bindingIdentity(binding)
  table.insert(target, binding)
end

local CATEGORY_SMALL_WORDS = {
  ["and"] = true,
  ["for"] = true,
  of = true,
  the = true,
  to = true,
}

local function mangoCategoryFromComment(line)
  if not startsWith(line, "#") or startsWith(line, "#\"") or startsWith(line, "#'") then
    return nil
  end
  local heading = trim(line:gsub("^#+%s*", ""))
  if heading == "" or heading:match("^[%-%=_*]+$") ~= nil then return nil end

  local explicit = heading:match("^[Cc]ategory%s*:%s*(.+)$")
  if explicit ~= nil then return trim(explicit) end
  heading = trim(heading:gsub("^%d+%.%s*", ""))

  if #heading > 64 or lower(heading):match("^bind%s*=") ~= nil then return nil end
  if heading:find("=", 1, true) ~= nil or heading:find(":", 1, true) ~= nil
    or heading:find(" + ", 1, true) ~= nil then return nil end

  local wordCount = 0
  for token in heading:gmatch("%S+") do
    wordCount += 1
    local word = token:gsub("^[^%a]+", ""):gsub("[^%a]+$", "")
    local lowered = lower(word)
    if word ~= "" and not CATEGORY_SMALL_WORDS[lowered]
      and word:sub(1, 1) ~= string.upper(word:sub(1, 1)) then
      return nil
    end
  end
  if wordCount == 0 or wordCount > 7 then return nil end
  return heading
end

local function nextScanLine(state)
  local content = state.content
  local position = state.position
  if position > #content then return nil end
  local newline = content:find("\n", position, true)
  local line
  if newline == nil then
    line = content:sub(position)
    state.position = #content + 1
  else
    line = content:sub(position, newline - 1)
    state.position = newline + 1
  end
  if line:sub(-1) == "\r" then
    line = line:sub(1, -2)
  end
  state.lineNumber += 1
  return line
end
-- ── Mango TOML config ───────────────────────────────────────────────────────
local function mangoTomlStripComment(line)
  local quote = nil
  local index = 1
  while index <= #line do
    local char = line:sub(index, index)
    if quote == "\"" then
      if char == "\\" then
        index += 1
      elseif char == "\"" then
        quote = nil
      end
    elseif quote == "'" then
      if char == "'" then quote = nil end
    elseif char == "\"" or char == "'" then
      quote = char
    elseif char == "#" then
      return line:sub(1, index - 1)
    end
    index += 1
  end
  return line
end

local function mangoTomlSplitAssignment(line)
  local quote = nil
  local index = 1
  while index <= #line do
    local char = line:sub(index, index)
    if quote == "\"" then
      if char == "\\" then
        index += 1
      elseif char == "\"" then
        quote = nil
      end
    elseif quote == "'" then
      if char == "'" then quote = nil end
    elseif char == "\"" or char == "'" then
      quote = char
    elseif char == "=" then
      return trim(line:sub(1, index - 1)), trim(line:sub(index + 1))
    end
    index += 1
  end
  return nil, nil
end

local function mangoTomlDecodeString(raw)
  local value = trim(raw)
  local first = value:sub(1, 1)
  local last = value:sub(-1)
  if first == "\"" and last == "\"" and #value >= 2 then
    local out = {}
    local index = 2
    local stop = #value - 1
    local escapes = { n = "\n", t = "\t", r = "\r", ["\\"] = "\\", ["\""] = "\"", ["'"] = "'" }
    while index <= stop do
      local char = value:sub(index, index)
      if char == "\\" and index < stop then
        local escaped = value:sub(index + 1, index + 1)
        table.insert(out, escapes[escaped] or escaped)
        index += 2
      else
        table.insert(out, char)
        index += 1
      end
    end
    return table.concat(out)
  end
  if first == "'" and last == "'" and #value >= 2 then
    return value:sub(2, -2)
  end
  return value
end

local function mangoTomlSplitTopLevel(text, separator)
  local parts = {}
  local start = 1
  local depth = 0
  local quote = nil
  local index = 1
  while index <= #text do
    local char = text:sub(index, index)
    if quote == "\"" then
      if char == "\\" then
        index += 1
      elseif char == "\"" then
        quote = nil
      end
    elseif quote == "'" then
      if char == "'" then quote = nil end
    elseif char == "\"" or char == "'" then
      quote = char
    elseif char == "[" or char == "{" then
      depth += 1
    elseif char == "]" or char == "}" then
      depth -= 1
    elseif char == separator and depth == 0 then
      table.insert(parts, trim(text:sub(start, index - 1)))
      start = index + 1
    end
    index += 1
  end
  table.insert(parts, trim(text:sub(start)))
  return parts
end

local function mangoTomlValueComplete(value)
  local depth = 0
  local quote = nil
  local index = 1
  while index <= #value do
    local char = value:sub(index, index)
    if quote == "\"" then
      if char == "\\" then
        index += 1
      elseif char == "\"" then
        quote = nil
      end
    elseif quote == "'" then
      if char == "'" then quote = nil end
    elseif char == "\"" or char == "'" then
      quote = char
    elseif char == "[" or char == "{" then
      depth += 1
    elseif char == "]" or char == "}" then
      depth -= 1
    end
    index += 1
  end
  return quote == nil and depth <= 0
end

local function mangoTomlSection(header)
  local parts = {}
  for part in header:gmatch("[^%.]+") do
    local cleaned = trim(part)
    if cleaned ~= "" then table.insert(parts, cleaned) end
  end
  if #parts == 0 then return "ignore", nil end
  local base = lower(parts[1])
  if #parts == 1 then
    if base == "global" then return "global", nil end
    if base == "var" then return "var", nil end
    return "ignore", nil
  end
  local directive = nil
  if base == "bind" or base == "keybind" then
    directive = "bind"
  elseif base == "mousebind" or base == "axisbind" or base == "gesturebind" or base == "switchbind" then
    directive = base
  end
  if directive == nil then return "ignore", nil end
  return "bind", directive
end

local function addMangoTomlBinding(state, directive, chord, action, lineNumber)
  local context = state.context
  action = expandHyprVariables(action, context.variables)
  local segments = {}
  for part in chord:gmatch("[^+]+") do
    local cleaned = trim(part)
    if cleaned ~= "" then table.insert(segments, cleaned) end
  end
  if #segments == 0 then return end

  local modifiers = {}
  local key = ""
  local command = ""
  local parameters = ""
  if directive == "switchbind" then
    key = segments[1]
    local fields = splitCsv(action, 2)
    command = fields[1] or ""
    parameters = fields[2] or ""
    if #segments > 1 then
      local modParts = {}
      for index = 1, #segments - 1 do table.insert(modParts, segments[index]) end
      modifiers = normalizeModifiers(table.concat(modParts, " "), context.variables)
    end
  elseif directive == "gesturebind" then
    if #segments < 3 then return end
    modifiers = normalizeModifiers(segments[1], context.variables)
    key = segments[3] .. "-finger " .. segments[2]
    local fields = splitCsv(action, 2)
    command = fields[1] or ""
    parameters = fields[2] or ""
  else
    key = segments[#segments]
    if #segments > 1 then
      local modParts = {}
      for index = 1, #segments - 1 do table.insert(modParts, segments[index]) end
      modifiers = normalizeModifiers(table.concat(modParts, " "), context.variables)
    end
    local fields = splitCsv(action, 2)
    command = fields[1] or ""
    parameters = fields[2] or ""
  end
  if key == "" or command == "" then return end
  addBinding(context.bindings, {
    compositor = "mango",
    bindingType = directive,
    modifiers = modifiers,
    key = key,
    action = trim(command .. " " .. parameters),
    description = "",
    category = state.category,
    sourceFile = state.sourceFile,
    sourceLine = lineNumber,
  })
end

local function addMangoTomlInclude(state, rawPath, optional)
  local path = trim(rawPath)
  if path == "" then return end
  table.insert(state.includes, {
    path = expandHyprVariables(path, state.context.variables),
    optional = optional == true,
  })
end

local function handleMangoTomlAssignment(state, kind, directive, rawKey, rawValue, line)
  local context = state.context
  local key = trim(mangoTomlDecodeString(rawKey))
  local value = trim(rawValue)
  if kind == "global" then
    if key == "source" or key == "source_optional" then
      local optional = key == "source_optional"
      if value:sub(1, 1) == "[" and value:sub(-1) == "]" then
        for _, element in ipairs(mangoTomlSplitTopLevel(value:sub(2, -2), ",")) do
          if element ~= "" then addMangoTomlInclude(state, mangoTomlDecodeString(element), optional) end
        end
      else
        addMangoTomlInclude(state, mangoTomlDecodeString(value), optional)
      end
    end
  elseif kind == "var" then
    context.variables[key] = mangoTomlDecodeString(value)
  elseif kind == "bind" and directive ~= nil then
    local actions = {}
    if value:sub(1, 1) == "[" and value:sub(-1) == "]" then
      for _, element in ipairs(mangoTomlSplitTopLevel(value:sub(2, -2), ",")) do
        if element ~= "" then table.insert(actions, mangoTomlDecodeString(element)) end
      end
    else
      table.insert(actions, mangoTomlDecodeString(value))
    end
    for _, action in ipairs(actions) do
      addMangoTomlBinding(state, directive, key, action, line)
    end
  end
end

local function newMangoTomlScanState(content, sourceFile, context)
  return {
    content = content,
    sourceFile = sourceFile,
    context = context,
    category = "",
    includes = {},
    position = 1,
    lineNumber = 0,
    sectionKind = "global",
    sectionDirective = nil,
    pendingKind = nil,
    pendingDirective = nil,
    pendingKey = nil,
    pendingValue = nil,
    pendingLine = 0,
    done = false,
  }
end

local function processMangoTomlLine(state, rawLine)
  state.lineNumber += 1
  local rawTrim = trim(rawLine)
  if state.pendingKey ~= nil then
    local continuation = trim(mangoTomlStripComment(rawLine))
    state.pendingValue = state.pendingValue .. "\n" .. continuation
    if mangoTomlValueComplete(state.pendingValue) then
      handleMangoTomlAssignment(state, state.pendingKind, state.pendingDirective, state.pendingKey, trim(state.pendingValue), state.pendingLine)
      state.pendingKind = nil
      state.pendingDirective = nil
      state.pendingKey = nil
      state.pendingValue = nil
    end
  elseif rawTrim:sub(1, 1) == "#" then
    local heading = mangoCategoryFromComment(rawTrim)
    if heading ~= nil then state.category = heading end
  else
    local line = trim(mangoTomlStripComment(rawLine))
    if line ~= "" then
      local header = line:match("^%[([^%[%]]+)%]$")
      if header ~= nil then
        state.sectionKind, state.sectionDirective = mangoTomlSection(header)
      elseif line:match("^%[%[") ~= nil then
        state.sectionKind = "ignore"
        state.sectionDirective = nil
      else
        local key, value = mangoTomlSplitAssignment(line)
        if key ~= nil and value ~= nil and value ~= "" then
          if mangoTomlValueComplete(value) then
            handleMangoTomlAssignment(state, state.sectionKind, state.sectionDirective, key, value, state.lineNumber)
          else
            state.pendingKind = state.sectionKind
            state.pendingDirective = state.sectionDirective
            state.pendingKey = key
            state.pendingValue = value
            state.pendingLine = state.lineNumber
          end
        end
      end
    end
  end
end

local function mangoTomlScanStep(state, budgetSeconds, maxLines)
  if state.done then return true end
  local started = budgetSeconds ~= nil and os.clock() or nil
  local processed = 0
  local content = state.content
  while state.position <= #content do
    local newline = content:find("\n", state.position, true)
    local rawLine
    if newline == nil then
      rawLine = content:sub(state.position)
      state.position = #content + 1
    else
      rawLine = content:sub(state.position, newline - 1)
      state.position = newline + 1
    end
    if rawLine:sub(-1) == "\r" then
      rawLine = rawLine:sub(1, -2)
    end
    processMangoTomlLine(state, rawLine)
    processed += 1
    if started ~= nil then
      if state.position > #content then
        state.done = true
        return true
      end
      if processed >= maxLines or os.clock() - started >= budgetSeconds then
        return false
      end
    end
  end
  state.done = true
  return true
end

local function parseMangoTomlContent(content, sourceFile, context)
  local state = newMangoTomlScanState(content, sourceFile, context)
  mangoTomlScanStep(state, nil)
  return state.includes
end

local function mangoConfigIsToml(sourceFile, content)
  local path = lower(sourceFile or "")
  if path:sub(-5) == ".toml" then return true end
  if path:sub(-5) == ".conf" then return false end
  return content:find("^%s*%[") ~= nil
end


-- Shared resumable line scanner. A nil budget scans the whole file, which
-- keeps the synchronous parser wrappers and self-test behavior unchanged.
local function lineScanStep(state, processLine, budgetSeconds, maxLines)
  if state.done then return true end
  local started = budgetSeconds ~= nil and os.clock() or nil
  local processed = 0
  while state.position <= #state.content do
    local line = nextScanLine(state)
    if line == nil then break end
    processLine(state, line)
    processed += 1
    if started ~= nil then
      if state.position > #state.content then
        state.done = true
        return true
      end
      if processed >= maxLines or os.clock() - started >= budgetSeconds then
        return false
      end
    end
  end
  state.done = true
  return true
end

local function processMangoLine(state, rawLine)
  local line = trim(rawLine)
  if line == "" then return end
  local context = state.context
  if startsWith(line, "source") then
    local optionalPath = line:match("^source[%-_]optional%s*=%s*(.-)%s*$")
    local sourcePath = line:match("^source%s*=%s*(.-)%s*$")
    if optionalPath ~= nil then
      table.insert(state.includes, { path = optionalPath, optional = true })
    elseif sourcePath ~= nil then
      table.insert(state.includes, { path = expandHyprVariables(sourcePath, context.variables), optional = false })
    end
  elseif startsWith(line, "#") then
    if state.hasBindings then
      local heading = mangoCategoryFromComment(line)
      if heading ~= nil then
        state.category = heading
        state.categoryOrder = tonumber(line:match("^#+%s*(%d+)%."))
      end
    end
  elseif state.hasBindings and line:find("bind", 1, true) ~= nil then
    local clean, description = extractTrailingDescription(line)
    local directive, body = clean:match("^(bind[slrpcn]*)%s*=%s*(.*)$")
    if directive == nil then
      directive, body = clean:match("^([%a]*bind)%s*=%s*(.*)$")
    end
    if directive ~= nil then
      directive = lower(directive)
      if directive ~= "bind" and directive:match("^bind[slrpcn]+$") ~= nil then
        directive = "bind"
      end
      local maximum = directive == "gesturebind" and 5 or (directive == "switchbind" and 3 or 4)
      local fields = splitCsv(body, maximum)
      local modifiers = {}
      local key = ""
      local command = ""
      local parameters = ""
      if directive == "switchbind" then
        key = fields[1] or ""
        command = fields[2] or ""
        parameters = fields[3] or ""
      elseif directive == "gesturebind" then
        modifiers = normalizeModifiers(fields[1], {})
        key = (fields[3] or "") .. "-finger " .. (fields[2] or "")
        command = fields[4] or ""
        parameters = fields[5] or ""
      else
        modifiers = normalizeModifiers(fields[1], {})
        key = fields[2] or ""
        command = fields[3] or ""
        parameters = fields[4] or ""
      end
      if key ~= "" and command ~= "" then
        addBinding(context.bindings, {
          compositor = "mango",
          bindingType = directive,
          modifiers = modifiers,
          key = key,
          action = trim(command .. " " .. parameters),
          description = description,
          category = state.category,
          categoryOrder = state.categoryOrder,
          sourceFile = state.sourceFile,
          sourceLine = state.lineNumber,
        })
      end
    end
  end
end

local function newMangoScan(content, sourceFile, context)
  local hasBindings = content:find("bind", 1, true) ~= nil
  local hasSources = content:find("source", 1, true) ~= nil
  return {
    content = content,
    sourceFile = sourceFile,
    context = context,
    position = 1,
    lineNumber = 0,
    category = "",
    categoryOrder = nil,
    includes = {},
    hasBindings = hasBindings,
    hasSources = hasSources,
    done = not hasBindings and not hasSources,
  }
end

local function mangoScanStep(state, budgetSeconds, maxLines)
  return lineScanStep(state, processMangoLine, budgetSeconds, maxLines)
end

local function parseMangoContent(content, sourceFile, context)
  if mangoConfigIsToml(sourceFile, content) then
    return parseMangoTomlContent(content, sourceFile, context)
  end
  local state = newMangoScan(content, sourceFile, context)
  mangoScanStep(state, nil)
  return state.includes
end

local function processHyprLine(state, rawLine)
  local line = trim(rawLine)
  if line == "" then return end
  local context = state.context
  local variable, value = line:match("^%$([%w_]+)%s*=%s*(.-)%s*$")
  local sourcePath = line:match("^source%s*=%s*(.-)%s*$")
  local categoryNumber, numberedCategory = line:match("^#%s*(%d+)%.%s*(.-)%s*$")
  if variable ~= nil then
    context.variables[variable] = value
  elseif sourcePath ~= nil then
    table.insert(state.includes, { path = expandHyprVariables(sourcePath, context.variables), optional = false })
  elseif numberedCategory ~= nil and numberedCategory ~= "" then
    state.category = numberedCategory
    state.categoryOrder = tonumber(categoryNumber)
  else
    local clean, description = extractTrailingDescription(line)
    local directive, body = clean:match("^(bind[%a]*)%s*=%s*(.*)$")
    if directive ~= nil then
      local fields = splitCsv(body, 4)
      local key = fields[2] or ""
      local dispatcher = fields[3] or ""
      if key ~= "" and dispatcher ~= "" then
        addBinding(context.bindings, {
          compositor = "hyprland",
          bindingType = lower(directive),
          modifiers = normalizeModifiers(fields[1], context.variables),
          key = key,
          action = trim(dispatcher .. " " .. (fields[4] or "")),
          description = description,
          category = state.category,
          categoryOrder = state.categoryOrder,
          sourceFile = state.sourceFile,
          sourceLine = state.lineNumber,
        })
      end
    end
  end
end

local function newHyprConfScan(content, sourceFile, context)
  return {
    content = content,
    sourceFile = sourceFile,
    context = context,
    position = 1,
    lineNumber = 0,
    category = "",
    categoryOrder = nil,
    includes = {},
    hasBindings = true,
    hasSources = false,
    done = false,
  }
end

local function hyprConfScanStep(state, budgetSeconds, maxLines)
  return lineScanStep(state, processHyprLine, budgetSeconds, maxLines)
end

local function parseHyprContent(content, sourceFile, context)
  local state = newHyprConfScan(content, sourceFile, context)
  hyprConfScanStep(state, nil)
  return state.includes
end

-- The tokenizer is resumable: the staged refresh below advances it a bounded
-- number of iterations per budget window, because even the fast-path scan of
-- a 34 KB config does not fit one window on the instrumented runtime.
local function newNiriTokenizer(content)
  return { content = content, tokens = {}, index = 1, line = 1 }
end

-- Advances by up to maxIterations loop iterations (each one token or run);
-- returns true once the whole content is tokenized.
local function niriTokenizeStep(state, maxIterations)
  local content = state.content
  local tokens = state.tokens
  local index = state.index
  local line = state.line
  local remaining = maxIterations or math.huge
  while index <= #content and remaining > 0 do
    remaining -= 1
    local char = content:sub(index, index)
    local nextChar = content:sub(index + 1, index + 1)
    if char == "\n" or char == " " or char == "\t" or char == "\r" then
      -- Whole whitespace runs (indentation and blank lines included) in one
      -- match: one interpreter iteration per character was the single biggest
      -- cost of the old scanner.
      local run = content:match("^%s+", index)
      local _, newlines = run:gsub("\n", "")
      line += newlines
      index += #run
    elseif char == "/" and nextChar == "/" then
      local ending = content:find("\n", index + 2, true) or (#content + 1)
      table.insert(tokens, { type = "comment", value = content:sub(index + 2, ending - 1), line = line })
      index = ending
    elseif char == "/" and nextChar == "*" then
      local ending = content:find("*/", index + 2, true) or (#content - 1)
      local value = content:sub(index + 2, ending - 1)
      table.insert(tokens, { type = "comment", value = value, line = line })
      local _, newlines = value:gsub("\n", "")
      line += newlines
      index = ending + 2
    elseif char == "\"" then
      -- Fast path: an unescaped string is one find() plus one sub(), not a
      -- per-character interpreter loop - the loop below made mid-size configs
      -- (~550+ lines) exceed the plugin CPU budget, killing the parse
      -- silently and leaving the panel on "Reading keybindings..." forever.
      local startLine = line
      local closing = content:find("\"", index + 1, true)
      local segment = closing ~= nil and content:sub(index + 1, closing - 1) or nil
      if segment ~= nil and segment:find("\\", 1, true) == nil then
        local _, newlines = segment:gsub("\n", "")
        line += newlines
        table.insert(tokens, { type = "string", value = segment, line = startLine })
        index = closing + 1
      else
        local value = {}
        index += 1
        local escaped = false
        while index <= #content do
          local stringChar = content:sub(index, index)
          if escaped then
            local replacements = { n = "\n", r = "\r", t = "\t" }
            table.insert(value, replacements[stringChar] or stringChar)
            escaped = false
          elseif stringChar == "\\" then
            escaped = true
          elseif stringChar == "\"" then
            index += 1
            break
          else
            if stringChar == "\n" then
              line += 1
            end
            table.insert(value, stringChar)
          end
          index += 1
        end
        table.insert(tokens, { type = "string", value = table.concat(value), line = startLine })
      end
    elseif char == "{" or char == "}" or char == ";" then
      table.insert(tokens, { type = char, value = char, line = line })
      index += 1
    else
      -- One match per word instead of one iteration per character; a word
      -- only ends early when a comment starts inside the run ("//", "/*").
      local word = content:match('^[^%s"{};]+', index)
      local slash = word:find("//", 1, true)
      local block = word:find("/%*")
      local cut = math.min(slash or (#word + 1), block or (#word + 1))
      if cut <= #word then
        word = word:sub(1, cut - 1)
      end
      table.insert(tokens, { type = "word", value = word, line = line })
      index += #word
    end
  end
  state.index = index
  state.line = line
  return index > #content
end

local function niriTokens(content)
  local state = newNiriTokenizer(content)
  niriTokenizeStep(state, nil)
  return state.tokens
end

local function niriActionText(tokens)
  local values = {}
  for _, token in ipairs(tokens) do
    if token.type == "string" then
      table.insert(values, token.value)
    elseif token.type == "word" then
      table.insert(values, token.value)
    elseif token.type == ";" then
      if #values > 0 then
        values[#values] = values[#values] .. ";"
      end
    end
  end
  return trim(table.concat(values, " "))
end

local function niriCategoryFor(action)
  local value = lower(action)
  if startsWith(value, "spawn") then return "Applications" end
  if startsWith(value, "focus-column-") then return "Column Navigation" end
  if startsWith(value, "focus-window-") then return "Window Focus" end
  if startsWith(value, "focus-workspace-") then return "Workspace Navigation" end
  if startsWith(value, "move-column-") then return "Move Columns" end
  if startsWith(value, "move-window-") then return "Move Windows" end
  if startsWith(value, "screenshot") then return "Screenshots" end
  if startsWith(value, "close-window") or startsWith(value, "fullscreen-window") then return "Window Management" end
  if startsWith(value, "power-off-monitors") then return "Power" end
  if startsWith(value, "quit") then return "System" end
  return "Other"
end

local function niriHeaderDescription(header)
  for index, token in ipairs(header) do
    if token.type == "word" then
      if token.value == "hotkey-overlay-title=" and header[index + 1] ~= nil and header[index + 1].type == "string" then
        return header[index + 1].value
      end
      local quoted = token.value:match('^hotkey%-overlay%-title="(.*)"$')
      if quoted ~= nil then
        return quoted
      end
    end
  end
  return ""
end

-- niri applies an include in place, and a bind replaces an earlier bind of the
-- same key. A bind's order is the line of every include on the way down to its
-- file, then its own line, zero-padded so that comparing two orders as strings
-- sorts the binds the way niri reads them.
local function niriOrder(prefix, line)
  return (prefix or "") .. string.format("%07d.", line)
end

-- The order prefix of the index-th file an include resolved to.
local function niriFileOrder(includeOrder, index)
  return includeOrder ~= nil and includeOrder .. string.format("%04d.", index) or nil
end

local function niriIncludes(content)
  -- Plain find() candidates plus short anchored matches around them: on this
  -- runtime both the per-line gmatch scan and a single whole-content pattern
  -- scan each blew a whole CPU-budget window by themselves, while a native
  -- substring search is microseconds.
  local includes = {}
  local from = 1
  -- Lines are counted only up to each include found, with plain find() for
  -- the same reason as the scan below.
  local line = 1
  local counted = 0
  local function lineAt(position)
    while true do
      local newline = content:find("\n", counted + 1, true)
      if newline == nil or newline >= position then
        return line
      end
      line += 1
      counted = newline
    end
  end
  while true do
    local found = content:find("include", from, true)
    if found == nil then
      break
    end
    from = found + 7
    local lineStart = found
    while lineStart > 1 and content:sub(lineStart - 1, lineStart - 1) ~= "\n" do
      lineStart -= 1
    end
    if content:sub(lineStart, found - 1):match("^[ \t]*$") ~= nil then
      local quote = content:match("^[ \t]+([\"'])", found + 7)
      if quote ~= nil then
        local opening = content:find(quote, found + 7, true)
        local closing = content:find(quote, opening + 1, true)
        local lineEnd = content:find("\n", opening + 1, true) or (#content + 1)
        if closing ~= nil and closing < lineEnd and closing > opening + 1 then
          table.insert(includes, { path = content:sub(opening + 1, closing - 1), optional = false, line = lineAt(found) })
        end
      end
    end
  end
  return includes
end

-- The token walk is resumable for the same reason as the tokenizer: the
-- staged refresh advances it a bounded number of tokens per budget window.
local function newNiriWalk(tokens, sourceFile)
  return { tokens = tokens, sourceFile = sourceFile, index = 1, category = "", inBinds = false }
end

-- Advances the walk by up to maxTokens tokens; returns true when done. A
-- whole binding is parsed in one iteration (a binding is only a handful of
-- tokens), so the slice cap stays effective.
local function niriWalkStep(walk, context, maxTokens)
  local tokens = walk.tokens
  local sourceFile = walk.sourceFile
  local limit = maxTokens ~= nil and walk.index + maxTokens or math.huge
  while walk.index <= #tokens and walk.index < limit do
    local token = tokens[walk.index]
    if not walk.inBinds then
      if token.type == "word" and token.value == "binds"
        and tokens[walk.index + 1] ~= nil and tokens[walk.index + 1].type == "{" then
        walk.inBinds = true
        walk.category = ""
        walk.index += 2
      else
        walk.index += 1
      end
    elseif token.type == "}" then
      walk.inBinds = false
      walk.index += 1
    elseif token.type == "comment" then
      local heading = token.value:match('#%s*"([^"]+)"') or token.value:match("#%s*'([^']+)'")
      if heading ~= nil then
        walk.category = trim(heading)
      end
      walk.index += 1
    elseif token.type == "word" then
      local index = walk.index
      local hotkey = token.value
      local sourceLine = token.line
      local header = {}
      index += 1
      while index <= #tokens and tokens[index].type ~= "{" and tokens[index].type ~= "}" do
        table.insert(header, tokens[index])
        index += 1
      end
      if index <= #tokens and tokens[index].type == "{" then
        local depth = 1
        local actionTokens = {}
        index += 1
        while index <= #tokens and depth > 0 do
          if tokens[index].type == "{" then
            depth += 1
            table.insert(actionTokens, tokens[index])
          elseif tokens[index].type == "}" then
            depth -= 1
            if depth > 0 then
              table.insert(actionTokens, tokens[index])
            end
          else
            table.insert(actionTokens, tokens[index])
          end
          index += 1
        end
        local action = niriActionText(actionTokens)
        local keyParts = {}
        for part in hotkey:gmatch("[^+]+") do
          table.insert(keyParts, part)
        end
        local key = table.remove(keyParts) or hotkey
        local description = niriHeaderDescription(header)
        local modifiers = normalizeModifiers(table.concat(keyParts, " "), {})
        addBinding(context.bindings, {
          compositor = "niri",
          bindingType = "bind",
          modifiers = modifiers,
          key = key,
          slot = table.concat(modifiers, "+") .. "+" .. lower(key),
          order = niriOrder(context.fileOrder[sourceFile], sourceLine),
          action = action,
          description = description,
          category = walk.category ~= "" and walk.category or niriCategoryFor(action),
          sourceFile = sourceFile,
          sourceLine = sourceLine,
        })
      else
        index += 1
      end
      walk.index = index
    else
      walk.index += 1
    end
  end
  return walk.index > #tokens
end

local function parseNiriTokens(tokens, sourceFile, context)
  niriWalkStep(newNiriWalk(tokens, sourceFile), context, nil)
end

local function parseNiriContent(content, sourceFile, context)
  local includes = niriIncludes(content)
  for _, include in ipairs(includes) do
    include.order = niriOrder(context.fileOrder[sourceFile], include.line)
  end
  parseNiriTokens(niriTokens(content), sourceFile, context)
  return includes
end

-- Keeps, for every key, the one bind niri ends up with: the last in order.
local function niriEffectiveBindings(bindings)
  local winners = {}
  for _, binding in ipairs(bindings) do
    local current = winners[binding.slot]
    if current == nil or binding.order >= current.order then
      winners[binding.slot] = binding
    end
  end
  local result = {}
  for _, binding in ipairs(bindings) do
    if winners[binding.slot] == binding then
      table.insert(result, binding)
    end
  end
  for _, binding in ipairs(result) do
    binding.slot = nil
    binding.order = nil
  end
  return result
end

local function walkConfig(rootPath, parser)
  local context = {
    bindings = {},
    variables = {},
    warnings = {},
    visited = {},
    fileCount = 0,
    rootRead = false,
    sources = {},
    globs = {},
    fileOrder = {},
  }

  local visit
  visit = function(pattern, depth, optional, isRoot, order)
    if depth > MAX_PARSE_DEPTH then
      table.insert(context.warnings, "Include depth exceeded at " .. pattern)
      return
    end
    if context.fileCount >= MAX_PARSE_FILES then
      table.insert(context.warnings, "File limit reached at " .. pattern)
      return
    end

    local files = expandGlob(pattern, context)
    if #files == 0 then
      if not optional then
        table.insert(context.warnings, "Could not read " .. pattern)
      end
      return
    end
    for index, file in ipairs(files) do
      file = normalizePath(file)
      if not context.visited[file] and context.fileCount < MAX_PARSE_FILES then
        context.visited[file] = true
        context.fileCount += 1
        context.fileOrder[file] = niriFileOrder(order, index)
        local content, err = noctalia.readFile(file)
        if content == nil then
          if not optional then
            table.insert(context.warnings, err or ("Could not read " .. file))
          end
        else
          local info = noctalia.fileInfo(file)
          if info ~= nil then
            table.insert(context.sources, { path = file, size = info.size, mtime = info.mtime })
          end
          if isRoot then
            context.rootRead = true
          end
          local includes = parser(content, file, context) or {}
          for _, include in ipairs(includes) do
            local resolved = resolvePath(include.path, file)
            visit(resolved, depth + 1, include.optional == true, false, include.order)
          end
        end
      end
    end
  end

  local expandedRoot = normalizePath(expandEnvironment(rootPath))
  visit(expandedRoot, 0, false, true)
  return context
end

local function readConfig(rootPath, parser)
  local context = walkConfig(rootPath, parser)
  if not context.rootRead then
    context = walkConfig(rootPath, parser)
  end
  if not context.rootRead then
    noctalia.log("Keybind cheatsheet could not read " .. expandEnvironment(rootPath)
      .. ": " .. table.concat(context.warnings, "; "))
  end
  return context
end

-- ── Umbriel TOML config ─────────────────────────────────────────────────────
-- Umbriel stores keybinds in a TOML `[keybinds]` table and splits configs
-- with `[include]` / `[include.optional]`. Included files are applied first,
-- and the including file is applied last, so later entries override earlier
-- ones and `"unbind"` removes an inherited chord.

local function stripTomlComment(line)
  local quote = nil
  local index = 1
  while index <= #line do
    local char = line:sub(index, index)
    if quote == "\"" then
      if char == "\\" then
        index += 1
      elseif char == "\"" then
        quote = nil
      end
    elseif quote == "'" then
      if char == "'" then quote = nil end
    elseif char == "\"" or char == "'" then
      quote = char
    elseif char == "#" then
      return line:sub(1, index - 1)
    end
    index += 1
  end
  return line
end

local function splitTomlAssignment(line)
  local quote = nil
  local index = 1
  while index <= #line do
    local char = line:sub(index, index)
    if quote == "\"" then
      if char == "\\" then
        index += 1
      elseif char == "\"" then
        quote = nil
      end
    elseif quote == "'" then
      if char == "'" then quote = nil end
    elseif char == "\"" or char == "'" then
      quote = char
    elseif char == "=" then
      return trim(line:sub(1, index - 1)), trim(line:sub(index + 1))
    end
    index += 1
  end
  return nil, nil
end

local function decodeTomlString(raw)
  local value = trim(raw)
  local first = value:sub(1, 1)
  local last = value:sub(-1)
  if first == "\"" and last == "\"" and #value >= 2 then
    local out = {}
    local index = 2
    local stop = #value - 1
    local escapes = { n = "\n", t = "\t", r = "\r", ["\\"] = "\\", ["\""] = "\"", ["'"] = "'" }
    while index <= stop do
      local char = value:sub(index, index)
      if char == "\\" and index < stop then
        local escaped = value:sub(index + 1, index + 1)
        table.insert(out, escapes[escaped] or escaped)
        index += 2
      else
        table.insert(out, char)
        index += 1
      end
    end
    return table.concat(out)
  end
  if first == "'" and last == "'" and #value >= 2 then
    return value:sub(2, -2)
  end
  return value
end

local function splitTomlTopLevel(text, separator)
  local parts = {}
  local start = 1
  local depth = 0
  local quote = nil
  local index = 1
  while index <= #text do
    local char = text:sub(index, index)
    if quote == "\"" then
      if char == "\\" then
        index += 1
      elseif char == "\"" then
        quote = nil
      end
    elseif quote == "'" then
      if char == "'" then quote = nil end
    elseif char == "\"" or char == "'" then
      quote = char
    elseif char == "[" or char == "{" then
      depth += 1
    elseif char == "]" or char == "}" then
      depth -= 1
    elseif char == separator and depth == 0 then
      table.insert(parts, trim(text:sub(start, index - 1)))
      start = index + 1
    end
    index += 1
  end
  table.insert(parts, trim(text:sub(start)))
  return parts
end

local function tomlValueComplete(value)
  local depth = 0
  local quote = nil
  local index = 1
  while index <= #value do
    local char = value:sub(index, index)
    if quote == "\"" then
      if char == "\\" then
        index += 1
      elseif char == "\"" then
        quote = nil
      end
    elseif quote == "'" then
      if char == "'" then quote = nil end
    elseif char == "\"" or char == "'" then
      quote = char
    elseif char == "[" or char == "{" then
      depth += 1
    elseif char == "]" or char == "}" then
      depth -= 1
    end
    index += 1
  end
  return quote == nil and depth <= 0
end

local function umbrielCategoryFor(action, submap)
  if submap ~= nil and submap ~= "" then
    return "Submap: " .. submap
  end
  local command = lower(trim(action or "")):match("^(%S+)") or ""
  command = command:gsub("%-", "_")
  if command == "spawn" or command == "spawn_floating" then return "Applications" end
  if startsWith(command, "workspace_") then return "Workspace" end
  if startsWith(command, "window_") then return "Window Management" end
  if startsWith(command, "column_") then return "Column Navigation" end
  if startsWith(command, "layout_") then return "Layout" end
  if startsWith(command, "output_") then return "Outputs" end
  if startsWith(command, "overview_") or command == "spread" then return "Overview" end
  if startsWith(command, "screenshot_") then return "Screenshots" end
  if startsWith(command, "session_") then return "System" end
  if startsWith(command, "submap") then return "Submaps" end
  if startsWith(command, "effect_") then return "Effects" end
  if startsWith(command, "cursor_") or startsWith(command, "pointer_") then return "Mouse" end
  return "Other"
end

local function parseUmbrielChord(rawChord, modKey)
  local raw = trim(rawChord)
  local submap = ""
  local prefix, rest = raw:match("^submap%[([^%]]+)%],%s*(.+)$")
  if prefix ~= nil then
    submap = trim(prefix)
    raw = trim(rest)
  end
  local parts = {}
  for part in raw:gmatch("[^+]+") do
    local cleaned = trim(part)
    if cleaned ~= "" then table.insert(parts, cleaned) end
  end
  if #parts == 0 then return nil, nil, nil end
  local key = table.remove(parts)
  local modifierParts = {}
  for _, part in ipairs(parts) do
    if lower(part) == "mod" then part = modKey end
    table.insert(modifierParts, part)
  end
  return submap, normalizeModifiers(table.concat(modifierParts, " "), {}), key
end

local function parseUmbrielBindValue(rawValue)
  local value = trim(rawValue)
  if value == "" then return nil, false end
  if value:sub(1, 1) == "\"" or value:sub(1, 1) == "'" then
    local action = trim(decodeTomlString(value))
    if action == "unbind" then return nil, true end
    return action, false
  end
  if value:sub(1, 1) == "{" then
    local inner = trim(value:sub(2, -2))
    local fields = {}
    for _, part in ipairs(splitTomlTopLevel(inner, ",")) do
      local key, fieldValue = splitTomlAssignment(part)
      if key ~= nil and fieldValue ~= nil then
        local fieldName = trim(decodeTomlString(key))
        fields[fieldName] = trim(decodeTomlString(fieldValue))
      end
    end
    local action = fields.action
    if action == nil or action == "" then action = fields.release end
    if action == nil or action == "" then return nil, false end
    return trim(action), false
  end
  return nil, false
end

local function handleUmbrielTomlAssignment(state, activeSection, key, rawValue, line)
  if activeSection == "include" or activeSection == "include.optional" then
    local decodedKey = trim(decodeTomlString(key))
    if decodedKey == "files" and rawValue:sub(1, 1) == "[" and rawValue:sub(-1) == "]" then
      for _, element in ipairs(splitTomlTopLevel(rawValue:sub(2, -2), ",")) do
        if element ~= "" then
          local path = decodeTomlString(element)
          if path ~= "" then
            table.insert(state.result.includes, {
              path = path,
              optional = activeSection == "include.optional",
              sourceLine = line,
            })
          end
        end
      end
    end
  elseif activeSection == "general" then
    if trim(decodeTomlString(key)) == "mod_key" then
      state.result.modKey = trim(decodeTomlString(rawValue))
    end
  elseif activeSection == "keybinds" then
    local chord = trim(decodeTomlString(key))
    local action, unbind = parseUmbrielBindValue(rawValue)
    table.insert(state.result.keybinds, {
      chord = chord,
      action = action,
      unbind = unbind,
      sourceFile = state.sourceFile,
      sourceLine = line,
    })
  end
end

local function newUmbrielTomlScanState(content, sourceFile)
  return {
    content = content,
    sourceFile = sourceFile,
    position = 1,
    lineNumber = 0,
    section = "",
    pendingSection = nil,
    pendingKey = nil,
    pendingValue = nil,
    pendingLine = 0,
    result = { includes = {}, keybinds = {}, modKey = nil },
    done = false,
  }
end

local function processUmbrielTomlLine(state, rawLine)
  local line = trim(stripTomlComment(rawLine))
  if state.pendingKey ~= nil then
    state.pendingValue = state.pendingValue .. "\n" .. line
    if tomlValueComplete(state.pendingValue) then
      handleUmbrielTomlAssignment(state, state.pendingSection, state.pendingKey, trim(state.pendingValue), state.pendingLine)
      state.pendingSection = nil
      state.pendingKey = nil
      state.pendingValue = nil
    end
  elseif line ~= "" then
    local header = line:match("^%[([^%[%]]+)%]$")
    if header ~= nil then
      state.section = trim(header)
    elseif line:match("^%[%[") ~= nil then
      state.section = ""
    else
      local key, value = splitTomlAssignment(line)
      if key ~= nil and value ~= nil and value ~= "" then
        if tomlValueComplete(value) then
          handleUmbrielTomlAssignment(state, state.section, key, value, state.lineNumber)
        else
          state.pendingSection = state.section
          state.pendingKey = key
          state.pendingValue = value
          state.pendingLine = state.lineNumber
        end
      end
    end
  end
end

local function umbrielTomlScanStep(state, budgetSeconds, maxLines)
  if state.done then return true end
  local started = budgetSeconds ~= nil and os.clock() or nil
  local processed = 0
  local content = state.content
  while state.position <= #content do
    local newline = content:find("\n", state.position, true)
    local rawLine
    if newline == nil then
      rawLine = content:sub(state.position)
      state.position = #content + 1
    else
      rawLine = content:sub(state.position, newline - 1)
      state.position = newline + 1
    end
    if rawLine:sub(-1) == "\r" then
      rawLine = rawLine:sub(1, -2)
    end
    state.lineNumber += 1
    processUmbrielTomlLine(state, rawLine)
    processed += 1
    if started ~= nil then
      if state.position > #content then
        state.done = true
        return true
      end
      if processed >= maxLines or os.clock() - started >= budgetSeconds then
        return false
      end
    end
  end
  state.done = true
  return true
end

local function parseUmbrielTomlFile(content, sourceFile)
  local state = newUmbrielTomlScanState(content, sourceFile)
  umbrielTomlScanStep(state, nil)
  return state.result
end

local function parseUmbrielConfig(rootPath)
  local root = normalizePath(expandEnvironment(rootPath))
  local lastContext = nil
  for _ = 1, 2 do
    local context = {
      bindings = {},
      warnings = {},
      visited = {},
      fileCount = 0,
      rootRead = false,
      sources = {},
      globs = {},
    }
    local entries = {}
    local order = {}
    local modKey = "Super"

    local applyFile
    applyFile = function(path, depth, optional)
      if depth > MAX_PARSE_DEPTH then
        table.insert(context.warnings, "Umbriel include depth exceeded at " .. path)
        return
      end
      if context.fileCount >= MAX_PARSE_FILES then
        table.insert(context.warnings, "Umbriel file limit reached at " .. path)
        return
      end
      path = normalizePath(path)
      if context.visited[path] then return end
      context.visited[path] = true
      context.fileCount += 1
      local content, err = noctalia.readFile(path)
      if content == nil then
        if not optional then
          table.insert(context.warnings, err or ("Could not read " .. path))
        end
        return
      end
      local info = noctalia.fileInfo(path)
      if info ~= nil then
        table.insert(context.sources, { path = path, size = info.size, mtime = info.mtime })
      end
      if path == root then context.rootRead = true end
      local parsed = parseUmbrielTomlFile(content, path)
      for _, include in ipairs(parsed.includes) do
        applyFile(resolvePath(include.path, path), depth + 1, include.optional == true)
      end
      if parsed.modKey ~= nil and parsed.modKey ~= "" then
        modKey = parsed.modKey
      end
      for _, entry in ipairs(parsed.keybinds) do
        local key = lower(trim(entry.chord))
        if entry.unbind then
          entries[key] = nil
        elseif entry.action ~= nil and entry.action ~= "" then
          if entries[key] == nil then table.insert(order, key) end
          entries[key] = entry
        end
      end
    end

    applyFile(root, 0, false)
    if context.rootRead then
      for _, cacheKey in ipairs(order) do
        local entry = entries[cacheKey]
        if entry ~= nil then
          local submap, modifiers, key = parseUmbrielChord(entry.chord, modKey)
          if key ~= nil and entry.action ~= nil and entry.action ~= "" then
            addBinding(context.bindings, {
              compositor = "umbriel",
              bindingType = "bind",
              modifiers = modifiers or {},
              key = key,
              action = entry.action,
              description = "",
              category = umbrielCategoryFor(entry.action, submap),
              sourceFile = entry.sourceFile,
              sourceLine = entry.sourceLine,
              submap = submap or "",
            })
          end
        end
      end
      return context
    end
    lastContext = context
  end
  noctalia.log("Keybind cheatsheet could not read " .. expandEnvironment(rootPath)
    .. ": " .. table.concat(lastContext ~= nil and lastContext.warnings or {}, "; "))
  return lastContext
end

local function extractLuaStringLiterals(expr)
  local literals = {}
  local index = 1
  local len = #expr
  while index <= len do
    local q1 = expr:find('"', index, true)
    local q2 = expr:find("'", index, true)
    if not q1 and not q2 then
      break
    end
    local quotePos = (q1 and q2) and math.min(q1, q2) or (q1 or q2)
    local quote = expr:sub(quotePos, quotePos)
    local closing = expr:find(quote, quotePos + 1, true)
    if not closing then
      break
    end
    local segment = expr:sub(quotePos + 1, closing - 1)
    if segment:find("\\", 1, true) == nil then
      table.insert(literals, segment)
      index = closing + 1
    else
      local value = {}
      local escaped = false
      local i = quotePos + 1
      while i <= len do
        local c = expr:sub(i, i)
        if escaped then
          table.insert(value, c)
          escaped = false
        elseif c == "\\" then
          escaped = true
        elseif c == quote then
          i += 1
          break
        else
          table.insert(value, c)
        end
        i += 1
      end
      table.insert(literals, table.concat(value))
      index = i
    end
  end
  return literals
end

-- Position of the first `--` that starts a comment, i.e. one outside a
-- string literal. A naive find() stops at the first `--` anywhere, and
-- Hyprland configs are full of `exec_cmd("tool --flag")` lines whose
-- description then never gets read (the bind lands in "Other").
local function luaCommentStart(line)
  -- find() jumps straight to the next quote, backslash or dash instead of
  -- stepping character by character across every line of every Lua file.
  local quote = nil
  local i = 1
  while true do
    if quote ~= nil then
      local j = line:find(quote == '"' and '[\\"]' or "[\\']", i)
      if j == nil then return nil end
      if line:sub(j, j) == "\\" then
        i = j + 2
      else
        quote = nil
        i = j + 1
      end
    else
      local j = line:find("[\"'%-]", i)
      if j == nil then return nil end
      local ch = line:sub(j, j)
      if ch == "-" then
        if line:sub(j + 1, j + 1) == "-" then return j end
      else
        quote = ch
      end
      i = j + 1
    end
  end
end

-- Returns a module name only for statically resolvable require calls.
-- Concatenated expressions like require("conf." .. variant .. ".x") used to
-- queue the literal prefix as a bogus file and add a warning.
local function staticRequireModule(code)
  local requirePos = code:find("require", 1, true)
  if requirePos == nil then return nil end
  local tail = code:sub(requirePos)
  local module = tail:match('require%s*%(%s*"([^"]+)"')
    or tail:match("require%s*%(%s*'([^']+)'")
    or tail:match('require%s+"([^"]+)"')
    or tail:match("require%s+'([^']+)'")
  if module == nil or module == "" or module:sub(-1) == "." then return nil end
  if module:match("^[%w_][%w_%.%-]*$") == nil then return nil end
  local quotePos = tail:find('"' .. module .. '"', 1, true)
  local quoteLen = 2
  if quotePos == nil then
    quotePos = tail:find("'" .. module .. "'", 1, true)
    if quotePos == nil then return nil end
  end
  local before = tail:sub(1, quotePos - 1):match("^(.-)%s*$") or ""
  if before:sub(-2) == ".." then return nil end
  local after = tail:sub(quotePos + #module + quoteLen):match("^%s*(.*)$") or ""
  if after:sub(1, 2) == ".." then return nil end
  return module
end

local function processHyprLuaLine(state, rawLine)
  local commentIndex = luaCommentStart(rawLine)
  if commentIndex ~= nil then
    local categoryNumber, heading = rawLine:match("^%s*%-%-%s*(%d+)%.%s*(.-)%s*$")
    if heading ~= nil and heading ~= "" then
      state.category = heading
      state.categoryOrder = tonumber(categoryNumber)
    end
  end

  local code = rawLine
  if commentIndex ~= nil then
    code = rawLine:sub(1, commentIndex - 1)
  end
  local context = state.context

  if code:find("require", 1, true) ~= nil then
    local module = staticRequireModule(code)
    if module ~= nil then
      local modulePath = module:gsub("%.", "/") .. ".lua"
      table.insert(state.includes, { path = pathJoin(context.luaRoot, modulePath), optional = false })
    end
  end

  if code:find("desc", 1, true) ~= nil or state.pendingDescription then
    local rhs = code:match('description%s*=%s*(.*)$') or code:match('desc%s*=%s*(.*)$')
    if rhs ~= nil or state.pendingDescription then
      local expr = rhs or code
      local literals = extractLuaStringLiterals(expr)
      local nonEmpty = {}
      for _, str in ipairs(literals) do
        local cleaned = trim(str)
        if cleaned ~= "" then
          table.insert(nonEmpty, str)
        end
      end

      if #nonEmpty > 0 then
        state.pendingDescription = false
        local combined = table.concat(nonEmpty)
        local hasConcat = code:find("..", 1, true) ~= nil or (rhs ~= nil and rhs:find("..", 1, true) ~= nil)
        local kind = hasConcat and "prefix" or "exact"
        local cat = state.category ~= "" and state.category or "Other"

        table.insert(context.rules, { kind = kind, value = combined, category = cat, order = state.categoryOrder })
        for _, piece in ipairs(nonEmpty) do
          if piece ~= combined then
            table.insert(context.rules, { kind = "exact", value = piece, category = cat, order = state.categoryOrder })
          end
        end
      elseif rhs ~= nil and #literals == 0 then
        state.pendingDescription = true
      end
    end
  end
end

local function newHyprLuaScanState(content, sourceFile, context)
  local skip = content:find("desc", 1, true) == nil
    and content:find("require", 1, true) == nil
    and content:find("--", 1, true) == nil
  return {
    content = content,
    sourceFile = sourceFile,
    context = context,
    position = 1,
    lineNumber = 0,
    category = "",
    categoryOrder = nil,
    includes = {},
    pendingDescription = false,
    done = skip,
  }
end

local function hyprLuaScanStep(state, budgetSeconds, maxLines)
  return lineScanStep(state, processHyprLuaLine, budgetSeconds, maxLines)
end

local function scanHyprLuaContent(content, sourceFile, context)
  local state = newHyprLuaScanState(content, sourceFile, context)
  hyprLuaScanStep(state, nil)
  return state.includes
end

local function scanHyprLua(rootPath)
  local context = {
    bindings = {},
    variables = {},
    warnings = {},
    visited = {},
    fileCount = 0,
    rootRead = false,
    rules = {},
    luaRoot = pathDirname(normalizePath(expandEnvironment(rootPath))),
    sources = {},
    globs = {},
  }

  local visit
  visit = function(path, depth, isRoot)
    if depth > MAX_PARSE_DEPTH or context.fileCount >= MAX_PARSE_FILES then
      table.insert(context.warnings, "Lua include limit reached at " .. path)
      return
    end
    path = normalizePath(path)
    if context.visited[path] then
      return
    end
    context.visited[path] = true
    context.fileCount += 1
    local content, err = noctalia.readFile(path)
    if content == nil then
      table.insert(context.warnings, err or ("Could not read " .. path))
      return
    end
    local info = noctalia.fileInfo(path)
    if info ~= nil then
      table.insert(context.sources, { path = path, size = info.size, mtime = info.mtime })
    end
    if isRoot then context.rootRead = true end
    local includes = scanHyprLuaContent(content, path, context)
    for _, include in ipairs(includes) do
      visit(normalizePath(include.path), depth + 1, false)
    end
  end

  visit(normalizePath(expandEnvironment(rootPath)), 0, true)
  return context
end

local function categoryFromHyprRules(description, rules)
  for _, rule in ipairs(rules) do
    if rule.kind == "exact" and description == rule.value then
      return rule.category, rule.order
    end
  end
  for _, rule in ipairs(rules) do
    if rule.kind == "prefix" and startsWith(description, rule.value) then
      return rule.category, rule.order
    end
  end
  return "Other", nil
end

local function modifiersFromMask(mask)
  local present = {}
  local bits = {
    { 1, "SHIFT" },
    { 4, "CTRL" },
    { 8, "ALT" },
    { 16, "MOD2" },
    { 32, "MOD3" },
    { 64, "SUPER" },
    { 128, "MOD5" },
  }
  mask = tonumber(mask) or 0
  for _, entry in ipairs(bits) do
    if math.floor(mask / entry[1]) % 2 == 1 then
      present[entry[2]] = true
    end
  end
  local result = {}
  for _, name in ipairs(MODIFIER_ORDER) do
    if present[name] then table.insert(result, name) end
  end
  return result
end

local function hyprBindingFromEntry(entry)
  if type(entry) ~= "table" then return nil end
  local description = entry.has_description == false and "" or (entry.description or "")
  local key = entry.key or ""
  if key == "" and tonumber(entry.keycode) ~= nil and tonumber(entry.keycode) ~= 0 then
    key = "code:" .. tostring(entry.keycode)
  end
  local dispatcher = entry.dispatcher or ""
  local argument = entry.arg or ""
  if key == "" or dispatcher == "" then return nil end
  local binding = {
    compositor = "hyprland",
    bindingType = entry.mouse == true and "bindm" or "bind",
    modifiers = modifiersFromMask(entry.modmask),
    key = key,
    action = trim(dispatcher .. " " .. argument),
    description = description,
    category = "",
    sourceFile = "hyprctl binds -j",
    sourceLine = 0,
    submap = entry.submap or "",
  }
  addBinding({}, binding)
  return binding
end

local function parseHyprJsonEntries(raw)
  local decoded, err = noctalia.json.decode(raw)
  if type(decoded) ~= "table" then
    return nil, err or "Invalid hyprctl JSON"
  end
  return decoded, nil
end

local function parseHyprJson(raw, rules)
  local decoded, err = parseHyprJsonEntries(raw)
  if decoded == nil then return nil, err end
  local result = {}
  for _, entry in ipairs(decoded) do
    local binding = hyprBindingFromEntry(entry)
    if binding ~= nil then
      if binding.description ~= "" then
        local category, categoryOrder = categoryFromHyprRules(binding.description, rules)
        binding.category = category
        binding.categoryOrder = categoryOrder
      else
        binding.category = ""
      end
      binding.baseCategory = binding.category
      table.insert(result, binding)
    end
  end
  return result, nil
end

local function detectCompositor()
  local forced = configString("compositor", "auto")
  if forced ~= "auto" then
    return forced
  end
  if noctalia.getenv("MANGO_INSTANCE_SIGNATURE") ~= nil then return "mango" end
  if noctalia.getenv("HYPRLAND_INSTANCE_SIGNATURE") ~= nil then return "hyprland" end
  if noctalia.getenv("NIRI_SOCKET") ~= nil then return "niri" end

  local desktop = lower((noctalia.getenv("XDG_CURRENT_DESKTOP") or "") .. ":" .. (noctalia.getenv("XDG_SESSION_DESKTOP") or ""))
  if desktop:find("mango", 1, true) ~= nil then return "mango" end
  if desktop:find("hyprland", 1, true) ~= nil then return "hyprland" end
  if desktop:find("niri", 1, true) ~= nil then return "niri" end
  if desktop:find("umbriel", 1, true) ~= nil then return "umbriel" end

  if noctalia.fileExists(noctalia.expandPath("~/.config/mango/config.conf"))
    or noctalia.fileExists(noctalia.expandPath("~/.config/mango/config.toml")) then return "mango" end
  if noctalia.fileExists(noctalia.expandPath("~/.config/hypr/hyprland.lua"))
    or noctalia.fileExists(noctalia.expandPath("~/.config/hypr/hyprland.conf")) then return "hyprland" end
  if noctalia.fileExists(noctalia.expandPath("~/.config/niri/config.kdl")) then return "niri" end
  if noctalia.fileExists(noctalia.expandPath("~/.config/umbriel/config.toml")) then return "umbriel" end
  return nil
end

local function currentRequest()
  local compositor = detectCompositor()
  if compositor == nil then return nil end
  if compositor == "mango" then
    local root = normalizePath(expandEnvironment(configString("mango_config", "~/.config/mango/config.conf")))
    if lower(root):sub(-5) == ".conf" and not noctalia.fileExists(root) then
      local tomlRoot = root:sub(1, -6) .. ".toml"
      if noctalia.fileExists(tomlRoot) then root = tomlRoot end
    end
    return {
      compositor = compositor,
      parser = "mango",
      root = root,
    }
  end
  if compositor == "niri" then
    return {
      compositor = compositor,
      parser = "niri",
      root = normalizePath(expandEnvironment(configString("niri_config", "~/.config/niri/config.kdl"))),
    }
  end
  if compositor == "umbriel" then
    return {
      compositor = compositor,
      parser = "umbriel",
      root = normalizePath(expandEnvironment(configString("umbriel_config", "~/.config/umbriel/config.toml"))),
    }
  end
  if compositor == "hyprland" then
    local mode = configString("hyprland_parser", "auto")
    local luaPath = configString("hyprland_lua_config", "~/.config/hypr/hyprland.lua")
    local useLua = mode == "lua" or (mode == "auto" and noctalia.fileExists(noctalia.expandPath(luaPath)))
    local root = useLua and luaPath or configString("hyprland_config", "~/.config/hypr/hyprland.conf")
    return {
      compositor = compositor,
      parser = useLua and "hypr-lua" or "hypr-conf",
      root = normalizePath(expandEnvironment(root)),
    }
  end
  return nil
end

local function requestsMatch(left, right)
  return type(left) == "table" and type(right) == "table"
    and left.compositor == right.compositor
    and left.parser == right.parser
    and left.root == right.root
end

local function normalizedCache(decoded)
  if type(decoded) ~= "table" or decoded.schema ~= CACHE_SCHEMA or type(decoded.request) ~= "table"
    or type(decoded.bindings) ~= "table" or type(decoded.sources) ~= "table"
    or type(decoded.globs) ~= "table" then
    return nil
  end

  local cachedBindings = {}
  for _, item in ipairs(decoded.bindings) do
    if type(item) ~= "table" or type(item.key) ~= "string" or type(item.action) ~= "string"
      or type(item.modifiers) ~= "table" then
      return nil
    end
    local modifiers = {}
    for _, modifier in ipairs(item.modifiers) do
      if type(modifier) ~= "string" then return nil end
      table.insert(modifiers, modifier)
    end
    addBinding(cachedBindings, {
      compositor = type(item.compositor) == "string" and item.compositor or decoded.request.compositor,
      bindingType = type(item.bindingType) == "string" and item.bindingType or "bind",
      modifiers = modifiers,
      key = item.key,
      action = item.action,
      description = type(item.description) == "string" and item.description or "",
      category = type(item.category) == "string" and item.category or "",
      categoryOrder = tonumber(item.categoryOrder),
      sourceFile = type(item.sourceFile) == "string" and item.sourceFile or "",
      sourceLine = tonumber(item.sourceLine) or 0,
      submap = type(item.submap) == "string" and item.submap or "",
    })
  end

  local warnings = {}
  for _, warning in ipairs(type(decoded.warnings) == "table" and decoded.warnings or {}) do
    if type(warning) == "string" then table.insert(warnings, warning) end
  end
  return {
    schema = CACHE_SCHEMA,
    request = {
      compositor = decoded.request.compositor,
      parser = decoded.request.parser,
      root = decoded.request.root,
    },
    bindings = cachedBindings,
    warnings = warnings,
    sources = decoded.sources,
    globs = decoded.globs,
  }
end

local function cachePath()
  local directory, err = noctalia.pluginDataDir()
  if directory == nil then
    noctalia.log("Could not resolve plugin data directory: " .. (err or "unknown error"))
    return nil
  end
  return directory .. "/" .. BINDINGS_CACHE_FILE
end

local function readBindingCache()
  local path = cachePath()
  if path == nil then return nil end
  local raw = noctalia.readFile(path)
  if raw == nil or raw == "" then return nil end
  local decoded = noctalia.json.decode(raw)
  return normalizedCache(decoded)
end

local function cachedBindingValue(binding)
  return {
    compositor = binding.compositor,
    bindingType = binding.bindingType,
    modifiers = binding.modifiers,
    key = binding.key,
    action = binding.action,
    description = binding.description,
    category = binding.baseCategory or binding.category,
    categoryOrder = binding.categoryOrder,
    sourceFile = binding.sourceFile,
    sourceLine = binding.sourceLine,
    submap = binding.submap,
  }
end

local function saveBindingCache(cache)
  local path = cachePath()
  if path == nil then return end
  local serializedBindings = {}
  for _, binding in ipairs(cache.bindings) do
    table.insert(serializedBindings, cachedBindingValue(binding))
  end
  local encoded, encodeError = noctalia.json.encode({
    schema = CACHE_SCHEMA,
    request = cache.request,
    bindings = serializedBindings,
    warnings = cache.warnings,
    sources = cache.sources,
    globs = cache.globs,
  }, false)
  if encoded == nil then
    noctalia.log("Could not encode keybind cache: " .. (encodeError or "unknown error"))
    return
  end

  local temporary = path .. ".tmp"
  local written, writeError = noctalia.writeFile(temporary, encoded)
  if not written then
    noctalia.log("Could not write keybind cache: " .. (writeError or "unknown error"))
    return
  end
  local renamed, renameError = noctalia.renameFile(temporary, path)
  if not renamed then
    noctalia.removeFile(temporary)
    noctalia.log("Could not commit keybind cache: " .. (renameError or "unknown error"))
  end
end

-- ── Fcitx input-method hotkeys ──────────────────────────────────────────────
-- Fcitx owns these keys instead of the compositor, so they cannot be
-- discovered from the compositor config. Read them from the Fcitx5 INI files
-- on every refresh and expose them as virtual "System" rows in the cheatsheet.
local FCITX_HOTKEY_MODIFIERS = {
  control = "CTRL",
  ctrl = "CTRL",
  shift = "SHIFT",
  alt = "ALT",
  super = "SUPER",
  meta = "SUPER",
  logo = "SUPER",
  mod1 = "ALT",
  mod4 = "SUPER",
  mod5 = "MOD5",
}

local FCITX_KEY_LABELS = {
  ["return"] = "Return",
  enter = "Return",
  escape = "Escape",
  esc = "Escape",
  period = ".",
  comma = ",",
  slash = "/",
  semicolon = ";",
  apostrophe = "'",
  grave = "`",
  minus = "-",
  equal = "=",
  bracketleft = "[",
  bracketright = "]",
  backslash = "\\",
  space = "space",
  tab = "Tab",
  backspace = "Backspace",
}

local FCITX_LAYOUT_LABELS = {
  de = "German",
  es = "Spanish",
  fr = "French",
  gb = "English (UK)",
  no = "Norwegian",
  us = "English (US)",
}

local function parseIniFile(path)
  local content = noctalia.readFile(normalizePath(expandEnvironment(path)))
  if content == nil or content == "" then return nil end
  local sections = {}
  local current = nil
  for rawLine in (content .. "\n"):gmatch("(.-)\r?\n") do
    local line = trim(rawLine)
    if line ~= "" and not startsWith(line, "#") and not startsWith(line, ";") then
      local header = line:match("^%[([^%]]+)%]$")
      if header ~= nil then
        current = header
        sections[current] = sections[current] or {}
      elseif current ~= nil then
        local key, value = line:match("^([^=]+)=(.*)$")
        if key ~= nil then
          sections[current][trim(key)] = trim(value)
        end
      end
    end
  end
  return sections
end

local function sectionValues(sections, name)
  local values = {}
  local section = sections ~= nil and sections[name] or nil
  if section == nil then return values end
  local keys = {}
  for key in pairs(section) do table.insert(keys, key) end
  table.sort(keys, function(a, b)
    local left, right = tonumber(a), tonumber(b)
    if left ~= nil and right ~= nil then return left < right end
    return a < b
  end)
  for _, key in ipairs(keys) do
    if section[key] ~= "" then table.insert(values, section[key]) end
  end
  return values
end

local function parseFcitxHotkey(value)
  local parts = {}
  for part in (value or ""):gmatch("[^+]+") do table.insert(parts, part) end
  local key = table.remove(parts)
  if key == nil or key == "" then return nil, nil end
  local modifiers = {}
  for _, part in ipairs(parts) do
    local modifier = FCITX_HOTKEY_MODIFIERS[lower(part)]
    if modifier ~= nil then table.insert(modifiers, modifier) end
  end
  return modifiers, FCITX_KEY_LABELS[lower(key)] or trim(key)
end

local function fcitxInputMethodLabel(name)
  local lowered = lower(name)
  if lowered == "pinyin" then return "Pinyin" end
  if startsWith(lowered, "keyboard-") then
    local layout = lowered:gsub("^keyboard%-", ""):gsub("%-nodeadkeys$", "")
    return FCITX_LAYOUT_LABELS[layout] or ("Keyboard (" .. layout .. ")")
  end
  return name
end

local function fcitxInputMethodNames(sections)
  if sections == nil then return {} end
  local groups = {}
  for sectionName, values in pairs(sections) do
    local groupIndex, itemIndex = sectionName:match("^Groups/(%d+)/Items/(%d+)$")
    if groupIndex ~= nil and values.Name ~= nil and values.Name ~= "" then
      groupIndex = tonumber(groupIndex)
      itemIndex = tonumber(itemIndex)
      groups[groupIndex] = groups[groupIndex] or {}
      groups[groupIndex][itemIndex] = values.Name
    end
  end

  local groupIndexes = {}
  for index in pairs(groups) do table.insert(groupIndexes, index) end
  table.sort(groupIndexes)
  local selected = groups[0] or groups[groupIndexes[1]]
  if selected == nil then return {} end

  local itemIndexes = {}
  for index in pairs(selected) do table.insert(itemIndexes, index) end
  table.sort(itemIndexes)
  local names = {}
  for _, index in ipairs(itemIndexes) do
    table.insert(names, fcitxInputMethodLabel(selected[index]))
  end
  return names
end

local function fcitxConfigDir()
  local configHome = noctalia.getenv("XDG_CONFIG_HOME")
  if type(configHome) ~= "string" or trim(configHome) == "" then
    configHome = "~/.config"
  end
  return pathJoin(normalizePath(expandEnvironment(configHome)), "fcitx5")
end

local function fcitxTriggerDescription(names)
  if #names == 0 then return "Switch input method" end
  if #names == 1 then return "Switch input method (" .. names[1] .. ")" end
  if #names == 2 then return "Switch input method (" .. names[1] .. " ↔ " .. names[2] .. ")" end
  return "Switch input method (" .. names[1] .. " ↔ " .. names[2] .. ", …)"
end

local function fcitxBindings(configDir)
  local result = {}
  configDir = configDir or fcitxConfigDir()
  local configPath = configDir .. "/config"
  local config = parseIniFile(configPath)
  local names = fcitxInputMethodNames(parseIniFile(configDir .. "/profile"))
  local triggerDescription = fcitxTriggerDescription(names)

  local function addHotkey(value, description, sourcePath)
    for chord in (value or ""):gmatch("%S+") do
      local modifiers, key = parseFcitxHotkey(chord)
      if key ~= nil then
        addBinding(result, {
          compositor = "fcitx",
          bindingType = "hotkey",
          modifiers = modifiers,
          key = key,
          action = description,
          description = description,
          category = "System",
          sourceFile = sourcePath or configPath,
          sourceLine = 0,
          submap = "",
        })
      end
    end
  end

  if config ~= nil then
    for _, value in ipairs(sectionValues(config, "Hotkey/TriggerKeys")) do
      addHotkey(value, triggerDescription, configPath)
    end
    for _, value in ipairs(sectionValues(config, "Hotkey/AltTriggerKeys")) do
      addHotkey(value, "Temporarily switch input method", configPath)
    end
    for _, value in ipairs(sectionValues(config, "Hotkey/EnumerateForwardKeys")) do
      addHotkey(value, "Next input method", configPath)
    end
    for _, value in ipairs(sectionValues(config, "Hotkey/EnumerateBackwardKeys")) do
      addHotkey(value, "Previous input method", configPath)
    end
    for _, value in ipairs(sectionValues(config, "Hotkey/EnumerateGroupForwardKeys")) do
      addHotkey(value, "Next input-method group", configPath)
    end
    for _, value in ipairs(sectionValues(config, "Hotkey/EnumerateGroupBackwardKeys")) do
      addHotkey(value, "Previous input-method group", configPath)
    end
  end

  local chttransPath = configDir .. "/conf/chttrans.conf"
  local chttrans = parseIniFile(chttransPath)
  if chttrans ~= nil then
    local chtKeys = sectionValues(chttrans, "Hotkey")
    local pinyinEnabled = false
    for _, name in ipairs(sectionValues(chttrans, "EnabledIM")) do
      if lower(name) == "pinyin" then pinyinEnabled = true end
    end
    -- This hotkey is a Fcitx default and only gets written to the file after
    -- it is changed, so fall back to the default when pinyin is enabled.
    if #chtKeys == 0 and pinyinEnabled then
      chtKeys = { "Control+Shift+F" }
    end
    for _, value in ipairs(chtKeys) do
      addHotkey(value, "Toggle Simplified/Traditional Chinese", chttransPath)
    end
  end

  return result
end

local function withFcitxBindings(bindings)
  local result = {}
  for _, binding in ipairs(bindings or {}) do
    if binding.compositor ~= "fcitx" then table.insert(result, binding) end
  end
  for _, binding in ipairs(fcitxBindings()) do table.insert(result, binding) end
  return result
end

local refresh

local function snapshot(status, request, cache, err, isRefreshing)
  return {
    schema = CACHE_SCHEMA,
    status = status,
    compositor = request ~= nil and request.compositor or "",
    parser = request ~= nil and request.parser or "",
    source = request ~= nil and request.root or "",
    request = request,
    bindings = cache ~= nil and cache.bindings or {},
    warnings = cache ~= nil and cache.warnings or {},
    error = err or "",
    refreshing = isRefreshing == true,
  }
end

local function publish(status, request, cache, err, isRefreshing)
  noctalia.state.set(SNAPSHOT_KEY, snapshot(status, request, cache, err, isRefreshing))
end

local function matchingLastGood(request)
  if requestsMatch(lastGood ~= nil and lastGood.request or nil, request) then
    return lastGood
  end
  return nil
end

local function finishRefresh(generation, request, result, warnings, err, sourceSnapshot)
  if generation ~= refreshGeneration then return end

  refreshing = false
  if err == nil then
    lastGood = {
      schema = CACHE_SCHEMA,
      request = request,
      bindings = withFcitxBindings(result),
      warnings = warnings or {},
      sources = sourceSnapshot ~= nil and sourceSnapshot.sources or {},
      globs = sourceSnapshot ~= nil and sourceSnapshot.globs or {},
    }
    saveBindingCache(lastGood)
    publish("ready", request, lastGood, "", false)
  else
    local previous = matchingLastGood(request)
    if previous ~= nil then
      publish("ready", request, previous, err, false)
    else
      publish("error", request, nil, err, false)
    end
  end

  if refreshQueued then
    refreshQueued = false
    refresh(request)
  end
end

local function configReadError(context)
  if context.rootRead then return nil end
  return tr("missing_config")
end

-- ── Staged niri parse ────────────────────────────────────────────────────────
-- Even with the tokenizer fast-paths, scanning a mid-size config does not fit
-- one CPU-budget window, and the budget accumulates over a coroutine's whole
-- lifetime, so coroutines cannot spread it (verified: 3-op slices still
-- died). The refresh is split into bounded steps instead — read a file, queue
-- its includes, tokenize a slice, walk a slice of tokens, publish — each run
-- in its own state-watch callback: setting PARSE_STEP_KEY fires the watcher
-- as a fresh event with a fresh CPU budget. Strictly event-driven: no timers,
-- no subprocesses, nothing runs while idle.
local TOKENIZE_SLICE = 300 -- tokenizer iterations per budget window
local WALK_SLICE = 150 -- tokens walked per budget window (binding conversion is the heavy half)
local CONF_PARSE_SLICE_SECONDS = 0.004 -- wall-clock cap per line-scan step
local CONF_PARSE_MAX_LINES = 200 -- also cap lines for fast CPUs with coarse clocks
local parseJob = nil
local parseStepCounter = 0

local function scheduleParseStep()
  parseStepCounter += 1
  noctalia.state.set(PARSE_STEP_KEY, parseStepCounter)
end

local function newParseContext()
  return {
    bindings = {},
    variables = {},
    warnings = {},
    visited = {},
    fileCount = 0,
    rootRead = false,
    sources = {},
    globs = {},
    fileOrder = {},
  }
end

local function startNiriParse(generation, request, retried)
  parseJob = {
    generation = generation,
    request = request,
    context = newParseContext(),
    queue = { { pattern = normalizePath(expandEnvironment(request.root)), depth = 0, optional = false, isRoot = true } },
    retried = retried == true,
  }
  scheduleParseStep()
end

-- One iteration of walkConfig's visit: expand a pattern into concrete file
-- entries, or read one file and hand its content to the include/tokenize/walk
-- phases above, each of which runs in its own budget window.
local function parseStepFile(job, entry)
  local context = job.context
  if entry.depth > MAX_PARSE_DEPTH then
    table.insert(context.warnings, "Include depth exceeded at " .. entry.pattern)
    return
  end
  if context.fileCount >= MAX_PARSE_FILES then
    table.insert(context.warnings, "File limit reached at " .. (entry.pattern or entry.file))
    return
  end
  if entry.file == nil then
    local files = expandGlob(entry.pattern, context)
    if #files == 0 then
      if not entry.optional then
        table.insert(context.warnings, "Could not read " .. entry.pattern)
      end
      return
    end
    for index, file in ipairs(files) do
      table.insert(job.queue, { file = normalizePath(file), depth = entry.depth, optional = entry.optional, isRoot = entry.isRoot, order = niriFileOrder(entry.order, index) })
    end
    return
  end
  local file = entry.file
  if context.visited[file] then
    return
  end
  context.visited[file] = true
  context.fileCount += 1
  context.fileOrder[file] = entry.order
  local content, err = noctalia.readFile(file)
  if content == nil then
    if not entry.optional then
      table.insert(context.warnings, err or ("Could not read " .. file))
    end
    return
  end
  local info = noctalia.fileInfo(file)
  if info ~= nil then
    table.insert(context.sources, { path = file, size = info.size, mtime = info.mtime })
  end
  if entry.isRoot then
    context.rootRead = true
  end
  job.content = content
  job.file = file
  job.depth = entry.depth
end

local function startConfParse(generation, request, kind, retried)
  parseJob = {
    mode = "conf",
    kind = kind,
    generation = generation,
    request = request,
    context = newParseContext(),
    queue = { { pattern = normalizePath(expandEnvironment(request.root)), depth = 0, optional = false, isRoot = true } },
    retried = retried == true,
  }
  scheduleParseStep()
end

-- Process one queued pattern or file for Mango and Hyprland classic configs.
-- Include entries are pushed in reverse so the LIFO queue keeps walkConfig's
-- depth-first pre-order.
local function confQueueEntry(job, entry)
  local context = job.context
  if entry.file == nil then
    if entry.depth > MAX_PARSE_DEPTH then
      table.insert(context.warnings, "Include depth exceeded at " .. entry.pattern)
      return
    end
    if context.fileCount >= MAX_PARSE_FILES then
      table.insert(context.warnings, "File limit reached at " .. entry.pattern)
      return
    end
    local files = expandGlob(entry.pattern, context)
    if #files == 0 then
      if not entry.optional then
        table.insert(context.warnings, "Could not read " .. entry.pattern)
      end
      return
    end
    for index = #files, 1, -1 do
      table.insert(job.queue, {
        file = normalizePath(files[index]),
        depth = entry.depth,
        optional = entry.optional,
        isRoot = entry.isRoot,
      })
    end
    return
  end

  local file = entry.file
  if context.visited[file] or context.fileCount >= MAX_PARSE_FILES then
    return
  end
  context.visited[file] = true
  context.fileCount += 1
  local content, err = noctalia.readFile(file)
  if content == nil then
    if not entry.optional then
      table.insert(context.warnings, err or ("Could not read " .. file))
    end
    return
  end
  local info = noctalia.fileInfo(file)
  if info ~= nil then
    table.insert(context.sources, { path = file, size = info.size, mtime = info.mtime })
  end
  if entry.isRoot then
    context.rootRead = true
  end
  if job.kind == "mango" then
    if mangoConfigIsToml(file, content) then
      job.tomlScan = newMangoTomlScanState(content, file, context)
    else
      job.lineScan = newMangoScan(content, file, context)
    end
  else
    job.lineScan = newHyprConfScan(content, file, context)
  end
  job.file = file
  job.depth = entry.depth
end

local function finishConfFile(job, includes)
  local file = job.file
  local depth = job.depth
  job.lineScan = nil
  job.tomlScan = nil
  for index = #includes, 1, -1 do
    local include = includes[index]
    table.insert(job.queue, {
      pattern = resolvePath(include.path, file),
      depth = depth + 1,
      optional = include.optional == true,
      isRoot = false,
    })
  end
end

local function confParseStep(job)
  local context = job.context
  if job.tomlScan ~= nil then
    if mangoTomlScanStep(job.tomlScan, CONF_PARSE_SLICE_SECONDS, CONF_PARSE_MAX_LINES) then
      finishConfFile(job, job.tomlScan.includes)
    end
    scheduleParseStep()
    return
  end
  if job.lineScan ~= nil then
    local done
    if job.kind == "mango" then
      done = mangoScanStep(job.lineScan, CONF_PARSE_SLICE_SECONDS, CONF_PARSE_MAX_LINES)
    else
      done = hyprConfScanStep(job.lineScan, CONF_PARSE_SLICE_SECONDS, CONF_PARSE_MAX_LINES)
    end
    if done then
      finishConfFile(job, job.lineScan.includes)
    end
    scheduleParseStep()
    return
  end

  local entry = table.remove(job.queue)
  if entry == nil then
    if not context.rootRead and not job.retried then
      -- Same second chance readConfig gave a transiently unreadable root.
      startConfParse(job.generation, job.request, job.kind, true)
      return
    end
    parseJob = nil
    finishRefresh(job.generation, job.request, context.bindings, context.warnings, configReadError(context), context)
    return
  end
  confQueueEntry(job, entry)
  scheduleParseStep()
end

local function parseStep()
  local job = parseJob
  if job == nil then return end
  if job.generation ~= refreshGeneration then
    parseJob = nil
    return
  end
  if job.mode == "conf" then
    confParseStep(job)
    return
  end
  local context = job.context
  if job.walk ~= nil then
    if niriWalkStep(job.walk, context, WALK_SLICE) then
      job.walk = nil
      job.file = nil
    end
    scheduleParseStep()
    return
  end
  if job.tokenizer ~= nil then
    if niriTokenizeStep(job.tokenizer, TOKENIZE_SLICE) then
      job.walk = newNiriWalk(job.tokenizer.tokens, job.file)
      job.tokenizer = nil
    end
    scheduleParseStep()
    return
  end
  if job.content ~= nil then
    -- The include scan is a whole-file pass of its own, so it gets its own
    -- budget window before tokenizing starts.
    for _, include in ipairs(niriIncludes(job.content)) do
      table.insert(job.queue, { pattern = resolvePath(include.path, job.file), depth = job.depth + 1, optional = include.optional == true, isRoot = false, order = niriOrder(context.fileOrder[job.file], include.line) })
    end
    job.tokenizer = newNiriTokenizer(job.content)
    job.content = nil
    scheduleParseStep()
    return
  end
  local entry = table.remove(job.queue, 1)
  if entry == nil then
    if not context.rootRead and not job.retried then
      -- Same second chance readConfig gave a transiently unreadable root.
      startNiriParse(job.generation, job.request, true)
      return
    end
    parseJob = nil
    finishRefresh(job.generation, job.request, niriEffectiveBindings(context.bindings), context.warnings, configReadError(context), context)
    return
  end
  parseStepFile(job, entry)
  scheduleParseStep()
end

noctalia.state.watch(PARSE_STEP_KEY, function(value)
  if tonumber(value) ~= parseStepCounter then return end
  parseStep()
end)

-- Umbriel TOML parsing is staged across state-watch callbacks too: each file
-- is read in one step, scanned in line slices, and its includes are applied
-- depth-first before the including file's keybinds.
local UMBRIEL_STEP_KEY = "keybind-cheatsheet.umbriel-step"
local UMBRIEL_TOML_SLICE_SECONDS = 0.004
local UMBRIEL_TOML_MAX_LINES = 200
local umbrielJob = nil
local umbrielStepCounter = 0

local function scheduleUmbrielStep()
  umbrielStepCounter += 1
  noctalia.state.set(UMBRIEL_STEP_KEY, umbrielStepCounter)
end

local startUmbrielParse

local function umbrielFrame(path, depth, optional, isRoot)
  return {
    path = normalizePath(path),
    depth = depth,
    optional = optional == true,
    isRoot = isRoot == true,
    stage = "load",
  }
end

local function applyUmbrielEntry(job, entry)
  local key = lower(trim(entry.chord))
  if entry.unbind then
    job.entries[key] = nil
  elseif entry.action ~= nil and entry.action ~= "" then
    if job.entries[key] == nil then table.insert(job.order, key) end
    job.entries[key] = entry
  end
end

local function finishUmbrielJob(job)
  local context = job.context
  if not context.rootRead and not job.retried then
    startUmbrielParse(job.generation, job.request, true)
    return
  end
  umbrielJob = nil
  noctalia.state.set(UMBRIEL_STEP_KEY, nil)
  if context.rootRead then
    for _, cacheKey in ipairs(job.order) do
      local entry = job.entries[cacheKey]
      if entry ~= nil then
        local submap, modifiers, key = parseUmbrielChord(entry.chord, job.modKey)
        if key ~= nil and entry.action ~= nil and entry.action ~= "" then
          addBinding(context.bindings, {
            compositor = "umbriel",
            bindingType = "bind",
            modifiers = modifiers or {},
            key = key,
            action = entry.action,
            description = "",
            category = umbrielCategoryFor(entry.action, submap),
            sourceFile = entry.sourceFile,
            sourceLine = entry.sourceLine,
            submap = submap or "",
          })
        end
      end
    end
  else
    noctalia.log("Keybind cheatsheet could not read " .. expandEnvironment(job.request.root)
      .. ": " .. table.concat(context.warnings, "; "))
  end
  finishRefresh(job.generation, job.request, context.bindings, context.warnings, configReadError(context), context)
end

startUmbrielParse = function(generation, request, retried)
  umbrielJob = {
    generation = generation,
    request = request,
    root = normalizePath(expandEnvironment(request.root)),
    retried = retried == true,
    context = {
      bindings = {},
      warnings = {},
      visited = {},
      fileCount = 0,
      rootRead = false,
      sources = {},
      globs = {},
    },
    entries = {},
    order = {},
    modKey = "Super",
    frames = {},
  }
  table.insert(umbrielJob.frames, umbrielFrame(umbrielJob.root, 0, false, true))
  scheduleUmbrielStep()
end

local function umbrielStep()
  local job = umbrielJob
  if job == nil then return end
  if job.generation ~= refreshGeneration then
    umbrielJob = nil
    noctalia.state.set(UMBRIEL_STEP_KEY, nil)
    return
  end
  local frames = job.frames
  local frame = frames[#frames]
  if frame == nil then
    finishUmbrielJob(job)
    return
  end
  local context = job.context

  if frame.stage == "load" then
    if frame.depth > MAX_PARSE_DEPTH then
      table.insert(context.warnings, "Umbriel include depth exceeded at " .. frame.path)
      table.remove(frames)
      scheduleUmbrielStep()
      return
    end
    if context.fileCount >= MAX_PARSE_FILES then
      table.insert(context.warnings, "Umbriel file limit reached at " .. frame.path)
      table.remove(frames)
      scheduleUmbrielStep()
      return
    end
    if context.visited[frame.path] then
      table.remove(frames)
      scheduleUmbrielStep()
      return
    end
    context.visited[frame.path] = true
    context.fileCount += 1
    local content, err = noctalia.readFile(frame.path)
    if content == nil then
      if not frame.optional then
        table.insert(context.warnings, err or ("Could not read " .. frame.path))
      end
      table.remove(frames)
      scheduleUmbrielStep()
      return
    end
    local info = noctalia.fileInfo(frame.path)
    if info ~= nil then
      table.insert(context.sources, { path = frame.path, size = info.size, mtime = info.mtime })
    end
    if frame.isRoot then context.rootRead = true end
    frame.scan = newUmbrielTomlScanState(content, frame.path)
    frame.stage = "scan"
    scheduleUmbrielStep()
    return
  end

  if frame.stage == "scan" then
    if not umbrielTomlScanStep(frame.scan, UMBRIEL_TOML_SLICE_SECONDS, UMBRIEL_TOML_MAX_LINES) then
      scheduleUmbrielStep()
      return
    end
    frame.parsed = frame.scan.result
    frame.scan = nil
    frame.includeIndex = 1
    frame.stage = "includes"
    scheduleUmbrielStep()
    return
  end

  if frame.stage == "includes" then
    local includes = frame.parsed.includes
    if frame.includeIndex <= #includes then
      local include = includes[frame.includeIndex]
      frame.includeIndex += 1
      table.insert(frames, umbrielFrame(resolvePath(include.path, frame.path), frame.depth + 1, include.optional == true, false))
    else
      frame.stage = "apply"
    end
    scheduleUmbrielStep()
    return
  end

  if frame.stage == "apply" then
    local parsed = frame.parsed
    if parsed.modKey ~= nil and parsed.modKey ~= "" then
      job.modKey = parsed.modKey
    end
    for _, entry in ipairs(parsed.keybinds) do
      applyUmbrielEntry(job, entry)
    end
    table.remove(frames)
    scheduleUmbrielStep()
    return
  end
end

noctalia.state.watch(UMBRIEL_STEP_KEY, function(value)
  if tonumber(value) ~= umbrielStepCounter then return end
  umbrielStep()
end)

-- The Hyprland Lua refresh is staged across several state-watch callbacks:
-- one ~25 ms Luau CPU budget cannot cover decoding the full `hyprctl binds -j`
-- payload, building every binding, running the Lua category scan, categorizing,
-- and writing the cache in a single callback — on mid-size configs the callback
-- is killed mid-flight and the panel is left on "Reading keybinds..." forever
-- (#606, #663). scheduleHyprStep pings HYPR_STEP_KEY after each phase (decode,
-- each HYPR_BINDING_SLICE-sized build/categorize slice, scan, finish), and each
-- state-watch callback continues the job with a fresh budget window.
local HYPR_STEP_KEY = "keybind-cheatsheet.hypr-step"
local HYPR_BINDING_SLICE = 16
local hyprJob = nil
local hyprStepCounter = 0

local function scheduleHyprStep(job, raw)
  hyprStepCounter += 1
  local value = { generation = job.generation, request = job.request, step = hyprStepCounter }
  if raw ~= nil then value.raw = raw end
  noctalia.state.set(HYPR_STEP_KEY, value)
end

local function finishHyprJob(job)
  if job.generation ~= refreshGeneration or hyprJob ~= job then return end
  local scan = job.scan
  local warnings = scan ~= nil and scan.warnings or {}
  local sourceSnapshot = scan
  local result = job.bindings or {}
  local err = job.error
  hyprJob = nil
  noctalia.state.set(HYPR_STEP_KEY, nil)
  finishRefresh(job.generation, job.request, result, warnings, err, sourceSnapshot)
end

local function hyprStep(value)
  local job = hyprJob
  if job == nil or type(value) ~= "table"
    or value.generation ~= refreshGeneration
    or value.generation ~= job.generation
    or value.step ~= hyprStepCounter
    or not requestsMatch(value.request, job.request) then
    return
  end

  if job.phase == "decode" then
    job.raw = value.raw or ""
    if job.result.exitCode ~= 0 or job.result.timedOut then
      job.error = trim(job.result.stderr)
      if job.error == "" then job.error = tr("hyprctl_failed") end
      job.phase = "scan"
      scheduleHyprStep(job)
      return
    end
    local decoded, err = parseHyprJsonEntries(job.raw)
    if decoded == nil then
      job.error = err
      job.phase = "scan"
      scheduleHyprStep(job)
      return
    end
    job.entries = decoded
    job.raw = nil
    job.index = 1
    job.bindings = {}
    job.phase = "build"
  end

  if job.phase == "build" then
    local limit = math.min(#job.entries, job.index + HYPR_BINDING_SLICE - 1)
    while job.index <= limit do
      local binding = hyprBindingFromEntry(job.entries[job.index])
      if binding ~= nil then table.insert(job.bindings, binding) end
      job.index += 1
    end
    if job.index <= #job.entries then
      scheduleHyprStep(job)
      return
    end
    job.phase = "scan"
    scheduleHyprStep(job)
    return
  end

  if job.phase == "scan" then
    -- Scan one file or one line slice per budget window. Includes are pushed
    -- in reverse onto a LIFO stack so traversal stays depth-first like the
    -- synchronous scanHyprLua wrapper.
    if job.scan == nil then
      local root = normalizePath(expandEnvironment(job.request.root))
      job.scan = {
        bindings = {},
        variables = {},
        warnings = {},
        visited = {},
        fileCount = 0,
        rootRead = false,
        rules = {},
        luaRoot = pathDirname(root),
        sources = {},
        globs = {},
      }
      job.scanQueue = { { path = root, depth = 0, isRoot = true } }
    end
    local scan = job.scan
    if job.lineScan ~= nil then
      if hyprLuaScanStep(job.lineScan, CONF_PARSE_SLICE_SECONDS, CONF_PARSE_MAX_LINES) then
        local includes = job.lineScan.includes
        local depth = job.scanDepth or 0
        for index = #includes, 1, -1 do
          table.insert(job.scanQueue, {
            path = normalizePath(includes[index].path),
            depth = depth + 1,
            isRoot = false,
          })
        end
        job.lineScan = nil
      end
      scheduleHyprStep(job)
      return
    end
    local entry = table.remove(job.scanQueue)
    if entry ~= nil then
      local path = normalizePath(entry.path)
      if entry.depth > MAX_PARSE_DEPTH or scan.fileCount >= MAX_PARSE_FILES then
        table.insert(scan.warnings, "Lua include limit reached at " .. path)
      elseif not scan.visited[path] then
        scan.visited[path] = true
        scan.fileCount += 1
        local content, err = noctalia.readFile(path)
        if content == nil then
          table.insert(scan.warnings, err or ("Could not read " .. path))
        else
          local info = noctalia.fileInfo(path)
          if info ~= nil then
            table.insert(scan.sources, { path = path, size = info.size, mtime = info.mtime })
          end
          if entry.isRoot then scan.rootRead = true end
          job.lineScan = newHyprLuaScanState(content, path, scan)
          job.scanDepth = entry.depth
        end
      end
      scheduleHyprStep(job)
      return
    end
    if job.error ~= nil then
      job.bindings = {}
      job.phase = "finish"
      scheduleHyprStep(job)
      return
    end
    job.index = 1
    job.phase = "categorize"
    scheduleHyprStep(job)
    return
  end

  if job.phase == "categorize" then
    local bindings = job.bindings or {}
    local limit = math.min(#bindings, job.index + HYPR_BINDING_SLICE - 1)
    while job.index <= limit do
      local binding = bindings[job.index]
      if binding ~= nil and binding.description ~= "" then
        local category, categoryOrder = categoryFromHyprRules(binding.description, job.scan.rules)
        binding.category = category
        binding.categoryOrder = categoryOrder
        binding.baseCategory = binding.category
      end
      job.index += 1
    end
    if job.index <= #bindings then
      scheduleHyprStep(job)
      return
    end
    job.phase = "finish"
    scheduleHyprStep(job)
    return
  end

  if job.phase == "finish" then
    finishHyprJob(job)
  end
end

noctalia.state.watch(HYPR_STEP_KEY, hyprStep)

local function refreshHyprLua(generation, request)
  if not noctalia.commandExists("hyprctl") then
    finishRefresh(generation, request, {}, {}, tr("hyprctl_missing"), nil)
    return
  end

  -- The completion callback only stashes the raw output; parsing continues
  -- in the staged HYPR_STEP_KEY callbacks above (fresh budget per phase).
  local accepted = noctalia.runAsync("hyprctl binds -j", function(result)
    if generation ~= refreshGeneration then return end
    hyprJob = {
      generation = generation,
      request = request,
      result = result,
      phase = "decode",
    }
    scheduleHyprStep(hyprJob, result.stdout or "")
  end, 10000)

  if not accepted then
    finishRefresh(generation, request, {}, {}, tr("hyprctl_failed"), nil)
  end
end

local function performRefresh(generation, request)
  if request == nil then
    finishRefresh(generation, { compositor = "", parser = "", root = "" }, {}, {}, tr("unsupported"), nil)
  elseif request.parser == "mango" then
    startConfParse(generation, request, "mango")
  elseif request.parser == "niri" then
    startNiriParse(generation, request)
  elseif request.parser == "hypr-lua" then
    refreshHyprLua(generation, request)
  elseif request.parser == "hypr-conf" then
    startConfParse(generation, request, "hypr")
  elseif request.parser == "umbriel" then
    startUmbrielParse(generation, request)
  else
    finishRefresh(generation, request, {}, {}, tr("unsupported"), nil)
  end
end

refresh = function(request)
  if refreshing then
    refreshQueued = true
    return
  end

  request = request or currentRequest()
  refreshGeneration += 1
  local generation = refreshGeneration
  refreshing = true
  local previous = matchingLastGood(request)
  if previous == nil then
    publish("loading", request, nil, "", true)
  end
  performRefresh(generation, request)
end

local function loadCachedSnapshot(request)
  local cached = readBindingCache()
  if requestsMatch(cached ~= nil and cached.request or nil, request) then
    cached.bindings = withFcitxBindings(cached.bindings)
    lastGood = cached
    publish("ready", request, cached, "", true)
  else
    lastGood = nil
    publish("loading", request, nil, "", true)
  end
end

local function bootstrap()
  local request = currentRequest()
  loadCachedSnapshot(request)
  refresh(request)
end

local function lifecycleState()
  local current = noctalia.state.get(SNAPSHOT_KEY)
  return {
    refreshing = refreshing,
    refreshQueued = refreshQueued,
    bindingCount = type(current) == "table" and type(current.bindings) == "table" and #current.bindings or 0,
    cacheLoaded = lastGood ~= nil,
  }
end

local function resetForTests()
  refreshGeneration += 1
  refreshing = false
  refreshQueued = false
  lastGood = nil
  bootstrap()
end

local function containsAll(values, required)
  local found = {}
  for _, value in ipairs(values) do found[value] = true end
  for _, value in ipairs(required or {}) do
    if not found[value] then return false, value end
  end
  return true, nil
end

-- The self-test runs one fixture case per SELF_TEST_STEP_KEY callback: all
-- five in one budget window no longer fit on the instrumented runtime, even
-- with byte-sized fixtures.
local SELF_TEST_CASES = { "mango", "mango_toml", "hypr_conf", "niri", "hypr_lua", "fcitx", "umbriel" }
local selfTestJob = nil
local selfTestStepCounter = 0

local function scheduleSelfTestStep()
  selfTestStepCounter += 1
  noctalia.state.set(SELF_TEST_STEP_KEY, selfTestStepCounter)
end

local function selfTestCaseBindings(name, fixtureRoot)
  if name == "mango" then
    return walkConfig(fixtureRoot .. "/mango/main.conf", parseMangoContent).bindings
  elseif name == "mango_toml" then
    return walkConfig(fixtureRoot .. "/mango/toml/config.toml", parseMangoContent).bindings
  elseif name == "hypr_conf" then
    return walkConfig(fixtureRoot .. "/hypr/hyprland.conf", parseHyprContent).bindings
  elseif name == "niri" then
    return niriEffectiveBindings(walkConfig(fixtureRoot .. "/niri/config.kdl", parseNiriContent).bindings)
  elseif name == "fcitx" then
    return fcitxBindings(fixtureRoot .. "/fcitx")
  elseif name == "umbriel" then
    return parseUmbrielConfig(fixtureRoot .. "/umbriel/config.toml").bindings
  else
    local scan = scanHyprLua(fixtureRoot .. "/hypr/hyprland.lua")
    local raw = noctalia.readFile(fixtureRoot .. "/hypr/binds.json") or "[]"
    return parseHyprJson(raw, scan.rules) or {}
  end
end

local function finishSelfTest(report)
  local encoded = noctalia.json.encode(report, true) or "{}"
  local dataDir = noctalia.pluginDataDir()
  if dataDir ~= nil then noctalia.writeFile(dataDir .. "/selftest.json", encoded) end
  noctalia.log("Keybind cheatsheet self-test: " .. encoded)
  if report.passed then
    noctalia.notify(tr("title"), "Parser self-test passed")
  else
    noctalia.notifyError(tr("title"), "Parser self-test failed; see the Noctalia log")
  end
end

local function selfTestStep()
  local job = selfTestJob
  if job == nil then return end
  local report = job.report
  local name = SELF_TEST_CASES[job.index]
  if name == nil or report.error ~= nil then
    selfTestJob = nil
    finishSelfTest(report)
    return
  end
  job.index += 1
  local parsed = selfTestCaseBindings(name, job.fixtureRoot)
  local expectedCase = job.expected[name]
  local descriptions = {}
  local categories = {}
  local keys = {}
  for _, binding in ipairs(parsed) do
    table.insert(descriptions, binding.description)
    table.insert(keys, binding.key)
    table.insert(
      categories,
      binding.description == "" and binding.compositor ~= "umbriel" and tr("without_description")
        or (binding.category ~= "" and binding.category or tr("other"))
    )
  end
  local descriptionsOk, missingDescription = containsAll(descriptions, expectedCase.descriptions)
  local categoriesOk, missingCategory = containsAll(categories, expectedCase.categories)
  local keysOk, missingKey = containsAll(keys, expectedCase.keys)
  local passed = #parsed == expectedCase.count and descriptionsOk and categoriesOk and keysOk
  report.cases[name] = {
    passed = passed,
    expectedCount = expectedCase.count,
    actualCount = #parsed,
    missingDescription = missingDescription,
    missingCategory = missingCategory,
    missingKey = missingKey,
  }
  if not passed then report.passed = false end
  scheduleSelfTestStep()
end

noctalia.state.watch(SELF_TEST_STEP_KEY, function(value)
  if tonumber(value) ~= selfTestStepCounter then return end
  selfTestStep()
end)

local function runSelfTest()
  local pluginDir = noctalia.pluginDir() or "."
  local expectedRaw = noctalia.readFile(pluginDir .. "/tests/expected.json")
  local expected = expectedRaw ~= nil and noctalia.json.decode(expectedRaw) or nil
  local report = { passed = true, cases = {} }
  if type(expected) ~= "table" then
    report.passed = false
    report.error = "Could not read tests/expected.json"
  end
  selfTestJob = { index = 1, fixtureRoot = pluginDir .. "/tests/fixtures", expected = expected, report = report }
  scheduleSelfTestStep()
end

function onConfigChanged()
  local request = currentRequest()
  local current = noctalia.state.get(SNAPSHOT_KEY)
  if requestsMatch(type(current) == "table" and current.request or nil, request) then
    return
  end
  refreshGeneration += 1
  refreshing = false
  refreshQueued = false
  loadCachedSnapshot(request)
  refresh(request)
end

function onIpc(event, _payload)
  if event == "refresh" then
    refresh()
  elseif event == "self-test" then
    runSelfTest()
  end
end

function onExit(_signal)
  refreshGeneration += 1
  refreshing = false
  refreshQueued = false
end

noctalia.state.watch(REFRESH_REQUEST_KEY, function(_request)
  refresh()
end)

noctalia.state.watch(SELF_TEST_REQUEST_KEY, function(_request)
  runSelfTest()
end)

bootstrap()

return {
  parseMangoContent = parseMangoContent,
  mangoCategoryFromComment = mangoCategoryFromComment,
  parseHyprContent = parseHyprContent,
  parseNiriContent = parseNiriContent,
  parseHyprJson = parseHyprJson,
  scanHyprLua = scanHyprLua,
  walkConfig = walkConfig,
  configReadError = configReadError,
  currentRequest = currentRequest,
  requestsMatch = requestsMatch,
  normalizedCache = normalizedCache,
  refresh = refresh,
  bootstrap = bootstrap,
  resetForTests = resetForTests,
  lifecycleState = lifecycleState,
  onConfigChanged = onConfigChanged,
  onIpc = onIpc,
  onExit = onExit,
  runSelfTest = runSelfTest,
  snapshotKey = SNAPSHOT_KEY,
  refreshRequestKey = REFRESH_REQUEST_KEY,
  parseUmbrielConfig = parseUmbrielConfig,
  umbrielCategoryFor = umbrielCategoryFor,
  parseMangoTomlContent = parseMangoTomlContent,
}
