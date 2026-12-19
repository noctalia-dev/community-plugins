--!nonstrict
-- Reads Umbriel's config (and, optionally, its includes) into the effective
-- keybind list plus the group names and assignments written by Umbriel Settings.

local toml = require("./toml.luau")

local M = {}

local MAX_FILES = 50
local MAX_ATTEMPTS = 64
local MAX_BYTES = 1024 * 1024
local MAX_TOTAL_BYTES = 4 * 1024 * 1024
local GROUP_MARKER = "# Umbriel Config GUI keybind groups: "

local function trim(value)
  local text = value or ""
  text = text:gsub("^%s+", "")
  text = text:gsub("%s+$", "")
  return text
end

-- Lexical POSIX normalization only: no symlink or realpath resolution.
local function normalize(path)
  if type(path) ~= "string" or path == "" then return path end
  local absolute = path:sub(1, 1) == "/"
  local parts = {}
  for part in path:gmatch("[^/]+") do
    if part == "." then
      -- skip
    elseif part == ".." then
      if #parts > 0 and parts[#parts] ~= ".." then
        parts[#parts] = nil
      elseif not absolute then
        parts[#parts + 1] = ".."
      end
    else
      parts[#parts + 1] = part
    end
  end
  local joined = table.concat(parts, "/")
  if absolute then
    return "/" .. joined
  end
  if joined == "" then return "." end
  return joined
end

local function dirname(path)
  return path:match("^(.*)/[^/]*$") or "/"
end

local function expand(path, base)
  path = trim(path)
  if path == "" then
    return path
  end
  path = path:gsub("%${([%w_]+)}", function(name)
    return noctalia.getenv(name) or ""
  end)
  path = path:gsub("%$([%w_]+)", function(name)
    return noctalia.getenv(name) or ""
  end)
  if path == "~" or path:sub(1, 2) == "~/" then
    path = (noctalia.getenv("HOME") or "") .. path:sub(2)
  elseif path:sub(1, 1) ~= "/" then
    path = (base or "") .. "/" .. path
  end
  return normalize(path)
end

-- Noctalia's reader reads to EOF, so check metadata before opening the file.
-- A directory or an oversized regular file is rejected without being read; the
-- post-read cap still catches a file that grows between the check and the read.
local function read(path, remaining)
  local info, infoError = noctalia.fileInfo(path)
  if type(info) ~= "table" then
    return nil, infoError or "unreadable"
  end
  if info.isDir == true then
    return nil, "path is a directory"
  end
  local size = tonumber(info.size)
  if size == nil then
    return nil, "cannot determine file size"
  end
  if size > MAX_BYTES then
    return nil, "file is larger than 1 MiB"
  end
  if remaining ~= nil and size > remaining then
    return nil, "total include size budget reached", "budget"
  end

  local text, err = noctalia.readFile(path)
  if not text then
    return nil, err or "unreadable"
  end
  if #text > MAX_BYTES then
    return nil, "file is larger than 1 MiB"
  end
  if remaining ~= nil and #text > remaining then
    return nil, "total include size budget reached", "budget"
  end
  return text
end

local function parseBind(chord, raw, source)
  local row = { chord = chord, chord_text = chord, source = source }

  if type(raw) == "string" then
    row.action = raw
  elseif type(raw) == "table" then
    if type(raw.action) == "string" then
      row.action = raw.action
    end
    if type(raw.release) == "string" then
      row.release = raw.release
    end
    if type(raw.submap) == "string" then
      row.submap_transition = raw.submap
    end
    row["repeat"] = raw["repeat"]
    row.allow_when_locked = raw.allow_when_locked == true
    row.allow_when_inhibited = raw.allow_when_inhibited == true
    row.cooldown = tonumber(raw.cooldown_ms)
  else
    return nil
  end

  if row.action == nil and row.release == nil then
    return nil
  end

  local submap, text = chord:match("^submap%[([^%]]*)%],(.*)$")
  if submap then
    row.submap = submap
    row.chord_text = text
  end
  return row
end

local function groupsFrom(text)
  local start = string.find(text, GROUP_MARKER, 1, true)
  if start == nil then
    return nil
  end
  local newline = string.find(text, "\n", start, true) or #text + 1
  local json = string.sub(text, start + #GROUP_MARKER, newline - 1)

  local ok, decoded, decodeError = pcall(noctalia.json.decode, json)
  if not ok then
    return nil, tostring(decoded)
  end
  if type(decoded) ~= "table" then
    return nil, decodeError or "not a JSON object"
  end

  local groups = {}
  if type(decoded.groups) == "table" then
    for _, name in ipairs(decoded.groups) do
      if type(name) == "string" then
        groups[#groups + 1] = trim(name)
      end
    end
  end

  local assignments = {}
  if type(decoded.assignments) == "table" then
    for chord, name in pairs(decoded.assignments) do
      if type(chord) == "string" and type(name) == "string" then
        assignments[chord] = trim(name)
      end
    end
  end

  return { groups = groups, assignments = assignments }
end

local function candidatePaths()
  local candidates = {}
  local seen = {}

  local function add(path, fromSystem)
    path = normalize(trim(path))
    if path == "" or seen[path] then
      return
    end
    seen[path] = true
    candidates[#candidates + 1] = { path = path, system = fromSystem == true }
  end

  local home = noctalia.getenv("HOME") or ""
  local dataHome = noctalia.getenv("XDG_DATA_HOME")
  local configHome = noctalia.getenv("XDG_CONFIG_HOME")

  local savedFiles = {}
  if dataHome and dataHome ~= "" then
    savedFiles[#savedFiles + 1] = normalize(dataHome .. "/umbriel-settings/gui-config-path")
  end
  if home ~= "" then
    savedFiles[#savedFiles + 1] = normalize(home .. "/.local/share/umbriel-settings/gui-config-path")
  end
  for _, file in ipairs(savedFiles) do
    local saved = read(file)
    if saved then
      saved = trim(saved)
      if saved ~= "" then
        add(expand(saved, home), false)
      end
    end
  end

  if configHome and configHome ~= "" then
    add(configHome .. "/umbriel/config.toml", false)
  end
  if home ~= "" then
    add(home .. "/.config/umbriel/config.toml", false)
  end

  local dirs = noctalia.getenv("XDG_CONFIG_DIRS") or "/etc/xdg"
  for dir in dirs:gmatch("[^:]+") do
    add(dir .. "/umbriel/config.toml", true)
  end
  add("/usr/share/umbriel/config.toml", true)

  return candidates
end

-- Resolve the main config without reading or parsing it. Cached reads use this
-- to notice a new saved path or a newly created higher-priority config.
function M.resolve(options)
  options = options or {}

  local requested = trim(options.path)
  local tested = {}
  local fromSystem = false
  local mainPath

  if requested ~= "" then
    mainPath = normalize(noctalia.expandPath(requested))
    tested[1] = mainPath
  else
    for _, candidate in ipairs(candidatePaths()) do
      tested[#tested + 1] = candidate.path
      if noctalia.fileExists(candidate.path) then
        mainPath = candidate.path
        fromSystem = candidate.system
        break
      end
    end
  end

  return mainPath, tested, fromSystem
end

function M.load(options)
  options = options or {}

  local warnings = {}
  local files = {}
  local checked = {}
  local binds = {}
  local bindOrder = {}
  local used = {}
  local mainPath
  local tested
  local fromSystem
  local mainText
  local attempts = 0
  local acceptedBytes = 0
  local scanStopped = false

  local function warn(kind, data)
    data.kind = kind
    warnings[#warnings + 1] = data
  end

  local function applyKeybinds(entries, path)
    for _, entry in ipairs(entries) do
      local chord = entry.key
      if type(chord) == "string" then
        local row = parseBind(chord, entry.value, path)
        if row then
          if binds[chord] == nil then
            bindOrder[#bindOrder + 1] = chord
          end
          binds[chord] = row
        end
      end
    end
  end

  local function scan(path, optional, from)
    path = normalize(path)
    if scanStopped then return false end
    if used[path] then
      warn("cycle", { path = path, from = from })
      return false
    end
    if attempts >= MAX_ATTEMPTS then
      warn("limit", { path = path, from = from })
      scanStopped = true
      return false
    end
    if #files >= MAX_FILES then
      warn("limit", { path = path, from = from })
      scanStopped = true
      return false
    end
    attempts = attempts + 1
    used[path] = true
    checked[#checked + 1] = path

    local text, readError, budgetHit = read(path, MAX_TOTAL_BYTES - acceptedBytes)
    if not text then
      if budgetHit == "budget" then
        warn("budget", { path = path, from = from })
        scanStopped = true
        return false
      end
      warn(optional and "missing_optional" or "missing_required", {
        path = path,
        from = from,
        error = readError,
      })
      return false
    end
    files[#files + 1] = path
    acceptedBytes = acceptedBytes + #text
    if path == mainPath then mainText = text end

    local doc, parseError = toml.read(text, options.scanIncludes == true)
    if not doc then
      warn("parse", {
        path = path,
        from = from,
        line = parseError.line,
        col = parseError.col,
        message = parseError.message,
      })
      return false
    end

    if options.scanIncludes == true then
      local base = dirname(path)

      local function scanList(entries, isOptional)
        for _, entry in ipairs(entries or {}) do
          if scanStopped then break end
          if type(entry) == "string" and trim(entry) ~= "" then
            scan(expand(entry, base), isOptional, path)
          end
        end
      end

      scanList(doc.includes, false)
      scanList(doc.optional, true)
    end

    -- The including file is applied last, so it wins over its includes.
    applyKeybinds(doc.keybinds, path)
    return true
  end

  local resolvedByCaller = options.tested ~= nil
  mainPath = options.mainPath
  tested = options.tested or {}
  fromSystem = options.fromSystem == true
  if mainPath == nil then
    if not resolvedByCaller then
      mainPath, tested, fromSystem = M.resolve(options)
    end
  else
    mainPath = normalize(mainPath)
  end

  if mainPath == nil then
    return nil, { kind = "missing", tried = tested }
  end

  if not scan(mainPath, false, nil) then
    for _, warning in ipairs(warnings) do
      if warning.path == mainPath and (warning.kind == "parse" or warning.kind == "missing_required") then
        if warning.kind == "parse" then
          return nil, {
            kind = "parse",
            path = mainPath,
            line = warning.line,
            col = warning.col,
            message = warning.message,
            tried = tested,
          }
        end
        return nil, {
          kind = "missing",
          path = mainPath,
          message = warning.error,
          tried = tested,
        }
      end
    end
  end

  if fromSystem then
    warn("used_fallback", { path = mainPath })
  end

  local meta
  if mainText then
    local markerError
    meta, markerError = groupsFrom(mainText)
    if markerError then
      warn("marker", { message = markerError })
    end
  end

  local groupList = {}
  local seenGroups = {}
  local function addGroup(name)
    name = trim(name)
    if name == "" or seenGroups[name] then
      return
    end
    seenGroups[name] = true
    groupList[#groupList + 1] = name
  end

  if meta then
    for _, name in ipairs(meta.groups) do
      addGroup(name)
    end

    local extra = {}
    for _, name in pairs(meta.assignments) do
      if name ~= "" and not seenGroups[name] then
        extra[name] = true
      end
    end
    local extraNames = {}
    for name in pairs(extra) do
      extraNames[#extraNames + 1] = name
    end
    table.sort(extraNames)
    for _, name in ipairs(extraNames) do
      addGroup(name)
    end
  end

  local assignments = meta and meta.assignments or {}
  local byGroup = {}
  for _, name in ipairs(groupList) do
    byGroup[name] = {}
  end

  local ungrouped = {}
  for _, chord in ipairs(bindOrder) do
    local row = binds[chord]
    local group = assignments[chord]
    if group and byGroup[group] then
      byGroup[group][#byGroup[group] + 1] = row
    else
      ungrouped[#ungrouped + 1] = row
    end
  end

  local groups = {}
  for _, name in ipairs(groupList) do
    if #byGroup[name] > 0 then
      groups[#groups + 1] = { key = "group:" .. name, name = name, rows = byGroup[name] }
    end
  end
  if #ungrouped > 0 then
    groups[#groups + 1] = { key = "group:__ungrouped", ungrouped = true, rows = ungrouped }
  end

  return {
    path = mainPath,
    groups = groups,
    rows = #bindOrder,
    files = files,
    checked = checked,
    warnings = warnings,
  }
end

return M
