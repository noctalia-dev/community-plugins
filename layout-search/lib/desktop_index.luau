--!strict
-- Asynchronous XDG .desktop indexer with locale- and mtime-validated JSON cache (index_v2.json).
-- Reads files with concurrency = 2 via noctalia.readFileAsync and uses O(n) byte scanning
-- without regex-trim to stay comfortably inside Noctalia's 25 ms per-callback CPU budget.

local utf8_lower = require("./utf8_lower.luau")
local translit = require("./translit.luau")
local exec_util = require("./exec.luau")

local M = {}

local CACHE_VERSION = 2
local CACHE_FILE = "/index_v2.json"
local BATCH_CONCURRENCY = 2
local MAX_PHONETIC_WORDS = 5
local MAX_PHONETIC_WORD_BYTES = 28
local MAX_SUBDIR_DEPTH = 3
local REFRESH_CHECK_INTERVAL = 5
local REFRESH_TTL_SECONDS = 300
local SCAN_WATCHDOG_SECONDS = 30

export type DesktopEntry = {
  id: string,
  path: string,
  displayName: string,
  displayGenericName: string,
  icon: string,
  exec: string,
  terminal: boolean,
  -- Matching fields derived strictly from Name / Name[*] (never Exec/Keywords/id)
  displayNameLower: string,
  displayNameFolded: string,
  displayNameTokens: { string },
  displayNameFoldedTokens: { string },
  namesLower: { string },
  namesFolded: { string },
  namesTokens: { string },
  namesFoldedTokens: { string },
  -- Low-priority GenericName fields
  genericLower: string,
  genericFolded: string,
  genericTokens: { string },
  -- Phonetic keys for words (length >= 3)
  phoneticKeys: { string },
  altPhoneticKeys: { string },
  -- ASCII-lowercased fields used ONLY for deduplication against Noctalia's AppProvider
  idLower: string,
  execLower: string,
  nativeFields: { string },
}

local trim = utf8_lower.trim

local function trimRange(s: string, startIdx: number, endIdx: number): string
  local i = startIdx
  while i <= endIdx do
    local b = string.byte(s, i)
    if b == 32 or b == 9 or b == 13 or b == 10 then
      i += 1
    else
      break
    end
  end
  if i > endIdx then
    return ""
  end
  local j = endIdx
  while j >= i do
    local b = string.byte(s, j)
    if b == 32 or b == 9 or b == 13 or b == 10 then
      j -= 1
    else
      break
    end
  end
  return string.sub(s, i, j)
end

local function parseBool(val: string): boolean
  local l = string.lower(val)
  return l == "true" or l == "1"
end

local function splitSemi(val: string): { string }
  local out = {}
  if val == "" then
    return out
  end
  local len = #val
  local pos = 1
  while pos <= len do
    local semi = string.find(val, ";", pos, true)
    local segEnd = if semi ~= nil then semi - 1 else len
    local t = trimRange(val, pos, segEnd)
    if t ~= "" then
      table.insert(out, t)
    end
    if semi == nil then
      break
    end
    pos = semi + 1
  end
  return out
end

local function getCurrentDesktops(): { [string]: boolean }
  local set: { [string]: boolean } = {}
  local raw = noctalia.getenv("XDG_CURRENT_DESKTOP")
  if raw == nil or raw == "" then
    return set
  end
  local len = #raw
  local pos = 1
  while pos <= len do
    local colon = string.find(raw, ":", pos, true)
    local segEnd = if colon ~= nil then colon - 1 else len
    local name = string.lower(trimRange(raw, pos, segEnd))
    if name ~= "" then
      set[name] = true
    end
    if colon == nil then
      break
    end
    pos = colon + 1
  end
  return set
end

local function desktopEnvKey(current: { [string]: boolean }): string
  local keys: { string } = {}
  for k, v in pairs(current) do
    if v then
      table.insert(keys, k)
    end
  end
  table.sort(keys)
  return table.concat(keys, ",")
end

local function desktopMatchesEnv(onlyShowIn: { string }, notShowIn: { string }, current: { [string]: boolean }): boolean
  if #onlyShowIn > 0 then
    local matched = false
    for _, env in ipairs(onlyShowIn) do
      if current[string.lower(env)] then
        matched = true
        break
      end
    end
    if not matched then
      return false
    end
  end
  for _, env in ipairs(notShowIn) do
    if current[string.lower(env)] then
      return false
    end
  end
  return true
end

local function stripTrailingSlashes(path: string): string
  local j = #path
  while j > 0 and string.byte(path, j) == 47 do -- '/'
    j -= 1
  end
  return if j == #path then path else string.sub(path, 1, j)
end

local function getApplicationDirs(): { string }
  local dirs = {}
  local seen: { [string]: boolean } = {}

  local function addDir(base: string?, requireAbsolute: boolean?)
    if base == nil or base == "" then
      return
    end
    local clean = stripTrailingSlashes(base)
    if clean == "" then
      return
    end
    if requireAbsolute and string.byte(clean, 1) ~= 47 then -- '/'
      return
    end
    local appDir = clean .. "/applications"
    if not seen[appDir] then
      seen[appDir] = true
      table.insert(dirs, appDir)
    end
  end

  local dataHome = noctalia.getenv("XDG_DATA_HOME")
  if dataHome ~= nil and dataHome ~= "" and string.byte(dataHome, 1) == 47 then -- '/'
    addDir(dataHome)
  else
    addDir(noctalia.expandPath("~/.local/share"))
  end

  addDir(noctalia.expandPath("~/.local/share/flatpak/exports/share"))

  local dataDirs = noctalia.getenv("XDG_DATA_DIRS")
  if dataDirs ~= nil and dataDirs ~= "" then
    local len = #dataDirs
    local pos = 1
    while pos <= len do
      local colon = string.find(dataDirs, ":", pos, true)
      local segEnd = if colon ~= nil then colon - 1 else len
      addDir(trimRange(dataDirs, pos, segEnd), true)
      if colon == nil then
        break
      end
      pos = colon + 1
    end
  end

  addDir("/var/lib/flatpak/exports/share")
  addDir("/var/lib/snapd/desktop")
  addDir(noctalia.expandPath("~/.nix-profile/share"))
  addDir("/run/current-system/sw/share")
  addDir("/usr/local/share")
  addDir("/usr/share")

  return dirs
end

-- Exact IEEE-754 polynomial hash (mod 2^31-1) over sorted directory entries.
-- Detects additions, deletions, and renames even when mtime is pinned (e.g. NixOS/Guix).
local function hashDirNames(names: { string }): string
  local sorted = table.clone(names)
  table.sort(sorted)
  local h = 5381
  local n = #sorted
  for i = 1, n do
    local s = sorted[i]
    for j = 1, #s do
      h = (h * 131 + string.byte(s, j)) % 2147483647
    end
    h = (h * 131 + 10) % 2147483647
  end
  return tostring(n) .. ":" .. tostring(h)
end

local function computeDirSnapshot(
  candidateRoots: { string },
  extraSubdirs: { string }?
): ({ [string]: number }, { [string]: string }, { string }, { [string]: { string } })
  local mtimes: { [string]: number } = {}
  local sigs: { [string]: string } = {}
  local existingRoots = {}
  local dirNames: { [string]: { string } } = {}
  local seen: { [string]: boolean } = {}

  local function inspect(dir: string, isRoot: boolean)
    if seen[dir] then
      return
    end
    seen[dir] = true
    local info = noctalia.fileInfo(dir)
    if info ~= nil and info.isDir then
      mtimes[dir] = info.mtime or 0
      local names = noctalia.listDir(dir)
      if type(names) == "table" then
        dirNames[dir] = names
        sigs[dir] = hashDirNames(names)
      else
        sigs[dir] = ""
      end
      if isRoot then
        table.insert(existingRoots, dir)
      end
    end
  end

  for _, dir in ipairs(candidateRoots) do
    inspect(dir, true)
  end
  if extraSubdirs ~= nil then
    for _, dir in ipairs(extraSubdirs) do
      inspect(dir, false)
    end
  end

  return mtimes, sigs, existingRoots, dirNames
end

local function mapsEqual<T>(a: { [string]: T }?, b: { [string]: T }): boolean
  if type(a) ~= "table" then
    return false
  end
  for k, v in pairs(b) do
    if a[k] ~= v then
      return false
    end
  end
  for k, _ in pairs(a) do
    if b[k] == nil then
      return false
    end
  end
  return true
end

-- Normalizes a locale tag inside Name[xx] (e.g. "ru_RU@latin" -> "ru_RU@latin", "ru").
local function normalizeLocaleTag(tag: string): (string, string)
  local at = string.find(tag, "@", 1, true)
  local mod = if at ~= nil then string.sub(tag, at) else ""
  local clean = if at ~= nil then string.sub(tag, 1, at - 1) else tag
  local us = string.find(clean, "_", 1, true)
  if us ~= nil then
    local lang = string.lower(string.sub(clean, 1, us - 1))
    local region = string.upper(string.sub(clean, us + 1))
    return lang .. "_" .. region .. mod, lang
  end
  local lang = string.lower(clean)
  return lang .. mod, lang
end

local function pickLocalizedValue(
  baseVal: string,
  map: { [string]: string },
  displayLocales: { string },
  fallback: string
): string
  for _, loc in ipairs(displayLocales) do
    local v = map[loc]
    if v ~= nil and v ~= "" then
      return v
    end
    if loc == "en" and baseVal ~= "" then
      return baseVal
    end
  end
  if baseVal ~= "" then
    return baseVal
  end
  local enVal = map["en"]
  if enVal ~= nil and enVal ~= "" then
    return enVal
  end
  return fallback
end

local function addUnique(list: { string }, seen: { [string]: boolean }, value: string)
  if value ~= "" and not seen[value] then
    seen[value] = true
    table.insert(list, value)
  end
end

local function addPhoneticKeys(
  tokens: { string },
  out: { string },
  seen: { [string]: boolean },
  maxCount: number
)
  for _, tok in ipairs(tokens) do
    if #out >= maxCount then
      return
    end
    if
      #tok <= MAX_PHONETIC_WORD_BYTES
      and utf8_lower.len(tok) >= 3
      and (utf8_lower.hasLatin(tok) or utf8_lower.hasCyrillic(tok) or utf8_lower.hasGreek(tok))
    then
      local key = translit.phoneticKey(tok)
      if #key >= 3 and not seen[key] then
        seen[key] = true
        table.insert(out, key)
      end
    end
  end
end

local function basename(path: string): string
  local len = #path
  local lastSlash = 0
  for i = len, 1, -1 do
    if string.byte(path, i) == 47 then -- '/'
      lastSlash = i
      break
    end
  end
  return if lastSlash > 0 then string.sub(path, lastSlash + 1) else path
end

local function extractExecToken(execLine: string): string
  if execLine == "" then
    return ""
  end
  local words = exec_util.splitExecWords(execLine)
  if #words == 0 then
    return ""
  end
  local firstBase = string.lower(basename(words[1]))
  if firstBase == "flatpak" and #words >= 3 and words[2] == "run" then
    for i = 3, #words do
      local arg = words[i]
      if arg ~= "" and string.byte(arg, 1) ~= 45 then -- not '-'
        return string.lower(arg)
      end
    end
  end
  return firstBase
end

local function parseDesktopContent(
  id: string,
  path: string,
  content: string,
  currentDesktops: { [string]: boolean },
  activeLocaleSet: { [string]: boolean },
  displayLocales: { string },
  tryExecCache: { [string]: boolean },
  hasGio: boolean
): (DesktopEntry?, boolean)
  local inDesktopEntry = false
  local entryType = ""
  local baseName = ""
  local locNames: { [string]: string } = {}
  local extraLocNames: { string } = {}
  local baseGeneric = ""
  local locGenerics: { [string]: string } = {}
  local keywordsRaw = ""
  local icon = ""
  local execLine = ""
  local tryExec = ""
  local dbusActivatable = false
  local terminal = false
  local noDisplay = false
  local hidden = false
  local onlyShowInRaw = ""
  local notShowInRaw = ""

  local len = #content
  local pos = 1
  while pos <= len do
    local nl = string.find(content, "\n", pos, true)
    local lineEnd = if nl ~= nil then nl - 1 else len
    if lineEnd >= pos and string.byte(content, lineEnd) == 13 then
      lineEnd -= 1
    end

    -- Skip leading spaces/tabs in O(1) without allocating substrings
    local lineStart = pos
    while lineStart <= lineEnd do
      local b = string.byte(content, lineStart)
      if b == 32 or b == 9 then
        lineStart += 1
      else
        break
      end
    end

    if lineStart <= lineEnd then
      local fb = string.byte(content, lineStart)
      if fb == 91 then -- '['
        local section = trimRange(content, lineStart, lineEnd)
        if section == "[Desktop Entry]" then
          inDesktopEntry = true
        elseif inDesktopEntry then
          break
        end
      elseif inDesktopEntry and fb ~= 35 then -- not '#'
        -- Only inspect keys starting with D, E, G, H, I, K, N, O, T (fast-skips Comment, MimeType, Categories, X-*, etc.)
        if fb == 68 or fb == 69 or fb == 71 or fb == 72 or fb == 73 or fb == 75 or fb == 78 or fb == 79 or fb == 84 then
          local eq = string.find(content, "=", lineStart, true)
          if eq ~= nil and eq <= lineEnd then
            local key = trimRange(content, lineStart, eq - 1)
            local klen = #key
            if fb == 78 then -- 'N'
              if key == "Name" then
                baseName = trimRange(content, eq + 1, lineEnd)
              elseif key == "NoDisplay" then
                noDisplay = parseBool(trimRange(content, eq + 1, lineEnd))
              elseif key == "NotShowIn" then
                notShowInRaw = trimRange(content, eq + 1, lineEnd)
              elseif klen > 6 and string.sub(key, 1, 5) == "Name[" and string.byte(key, klen) == 93 then
                local rawTag = string.sub(key, 6, klen - 1)
                local normTag, langOnly = normalizeLocaleTag(rawTag)
                if activeLocaleSet[normTag] then
                  local val = trimRange(content, eq + 1, lineEnd)
                  if val ~= "" then
                    locNames[normTag] = val
                  end
                elseif activeLocaleSet[langOnly] then
                  local val = trimRange(content, eq + 1, lineEnd)
                  if val ~= "" then
                    table.insert(extraLocNames, val)
                  end
                end
              end
            elseif fb == 71 then -- 'G'
              if key == "GenericName" then
                baseGeneric = trimRange(content, eq + 1, lineEnd)
              elseif klen > 13 and string.sub(key, 1, 12) == "GenericName[" and string.byte(key, klen) == 93 then
                local rawTag = string.sub(key, 13, klen - 1)
                local normTag = normalizeLocaleTag(rawTag)
                if activeLocaleSet[normTag] then
                  local val = trimRange(content, eq + 1, lineEnd)
                  if val ~= "" then
                    locGenerics[normTag] = val
                  end
                end
              end
            elseif fb == 84 then -- 'T'
              if key == "Type" then
                entryType = trimRange(content, eq + 1, lineEnd)
              elseif key == "Terminal" then
                terminal = parseBool(trimRange(content, eq + 1, lineEnd))
              elseif key == "TryExec" then
                tryExec = trimRange(content, eq + 1, lineEnd)
              end
            elseif fb == 68 and key == "DBusActivatable" then -- 'D'
              dbusActivatable = parseBool(trimRange(content, eq + 1, lineEnd))
            elseif fb == 69 and key == "Exec" then -- 'E'
              execLine = trimRange(content, eq + 1, lineEnd)
            elseif fb == 73 and key == "Icon" then -- 'I'
              icon = trimRange(content, eq + 1, lineEnd)
            elseif fb == 75 and key == "Keywords" then -- 'K'
              keywordsRaw = trimRange(content, eq + 1, lineEnd)
            elseif fb == 72 and key == "Hidden" then -- 'H'
              hidden = parseBool(trimRange(content, eq + 1, lineEnd))
            elseif fb == 79 and key == "OnlyShowIn" then -- 'O'
              onlyShowInRaw = trimRange(content, eq + 1, lineEnd)
            end
          end
        end
      end
    end

    if nl == nil then
      break
    end
    pos = nl + 1
  end

  -- Hidden / NoDisplay entries still claim their XDG stem so user overrides suppress system entries.
  if hidden or noDisplay then
    return nil, true
  end
  if entryType ~= "Application" or (execLine == "" and (not dbusActivatable or not hasGio)) then
    return nil, true
  end
  if tryExec ~= "" then
    local cachedOk = tryExecCache[tryExec]
    if cachedOk == nil then
      if string.find(tryExec, "/", 1, true) ~= nil then
        local info = noctalia.fileInfo(tryExec)
        local fi: any = info
        cachedOk = info ~= nil
          and not info.isDir
          and fi.isExecutable ~= false
          and fi.executable ~= false
      else
        cachedOk = noctalia.commandExists(tryExec) == true
      end
      tryExecCache[tryExec] = cachedOk
    end
    if not cachedOk then
      return nil, true
    end
  end
  if baseName == "" and next(locNames) == nil then
    return nil, true
  end
  if not desktopMatchesEnv(splitSemi(onlyShowInRaw), splitSemi(notShowInRaw), currentDesktops) then
    return nil, true
  end

  -- Resolve displayName using ordered gettext/XDG displayLocales chain -> base Name -> id
  local displayName = pickLocalizedValue(baseName, locNames, displayLocales, id)
  local displayGenericName = pickLocalizedValue(baseGeneric, locGenerics, displayLocales, "")

  local displayNameLower = utf8_lower.lower(displayName)
  local displayNameFolded = utf8_lower.foldDiacritics(displayNameLower)
  local displayNameTokens = utf8_lower.tokenize(displayNameLower)
  local displayNameFoldedTokens = {}
  local dispFoldTokSeen: { [string]: boolean } = {}
  for _, tok in ipairs(displayNameTokens) do
    addUnique(displayNameFoldedTokens, dispFoldTokSeen, utf8_lower.foldDiacritics(tok))
  end

  -- Secondary Name / Name[*] values (excluding displayName itself)
  local namesLower = {}
  local namesLowerSeen: { [string]: boolean } = { [displayNameLower] = true }
  local namesFolded = {}
  local namesFoldedSeen: { [string]: boolean } = { [displayNameFolded] = true }
  local namesTokens = {}
  local namesTokSeen: { [string]: boolean } = {}
  for _, tok in ipairs(displayNameTokens) do
    namesTokSeen[tok] = true
  end
  local namesFoldedTokens = {}
  local namesFoldTokSeen: { [string]: boolean } = {}
  for _, tok in ipairs(displayNameFoldedTokens) do
    namesFoldTokSeen[tok] = true
  end

  -- Native ASCII-lowercased fields for AppProvider deduplication only
  local nativeFields = {}
  local nativeSeen: { [string]: boolean } = {}

  local function registerName(raw: string, includeForMatch: boolean)
    if raw == "" then
      return
    end
    addUnique(nativeFields, nativeSeen, string.lower(raw))
    if not includeForMatch then
      return
    end
    local low = utf8_lower.lower(raw)
    if not namesLowerSeen[low] then
      namesLowerSeen[low] = true
      table.insert(namesLower, low)
      local folded = utf8_lower.foldDiacritics(low)
      if not namesFoldedSeen[folded] then
        namesFoldedSeen[folded] = true
        table.insert(namesFolded, folded)
      end
      local toks = utf8_lower.tokenize(low)
      for _, tok in ipairs(toks) do
        addUnique(namesTokens, namesTokSeen, tok)
        addUnique(namesFoldedTokens, namesFoldTokSeen, utf8_lower.foldDiacritics(tok))
      end
    end
  end

  registerName(displayName, false)
  registerName(baseName, true)
  for _, val in pairs(locNames) do
    registerName(val, true)
  end
  for _, val in ipairs(extraLocNames) do
    registerName(val, true)
  end

  -- GenericName (low-priority match + AppProvider dedup)
  local genericLower = utf8_lower.lower(displayGenericName)
  local genericFolded = utf8_lower.foldDiacritics(genericLower)
  local genericTokens = utf8_lower.tokenize(genericLower)
  if displayGenericName ~= "" then
    addUnique(nativeFields, nativeSeen, string.lower(displayGenericName))
  end
  if baseGeneric ~= "" then
    addUnique(nativeFields, nativeSeen, string.lower(baseGeneric))
  end
  for _, val in pairs(locGenerics) do
    addUnique(nativeFields, nativeSeen, string.lower(val))
  end

  -- Keywords go strictly to nativeFields (AppProvider dedup), NEVER to layout/translit/phonetic
  for _, kw in ipairs(splitSemi(keywordsRaw)) do
    addUnique(nativeFields, nativeSeen, string.lower(kw))
  end

  -- Phonetic keys strictly from displayName words and secondary Name[*] words
  local phoneticKeys = {}
  local phoneticSeen: { [string]: boolean } = {}
  addPhoneticKeys(displayNameTokens, phoneticKeys, phoneticSeen, MAX_PHONETIC_WORDS)

  local altPhoneticKeys = {}
  local altPhoneticSeen: { [string]: boolean } = {}
  for k, v in pairs(phoneticSeen) do
    altPhoneticSeen[k] = v
  end
  addPhoneticKeys(namesTokens, altPhoneticKeys, altPhoneticSeen, MAX_PHONETIC_WORDS)

  local entry: DesktopEntry = {
    id = id,
    path = path,
    displayName = displayName,
    displayGenericName = displayGenericName,
    icon = icon,
    exec = execLine,
    terminal = terminal,
    displayNameLower = displayNameLower,
    displayNameFolded = displayNameFolded,
    displayNameTokens = displayNameTokens,
    displayNameFoldedTokens = displayNameFoldedTokens,
    namesLower = namesLower,
    namesFolded = namesFolded,
    namesTokens = namesTokens,
    namesFoldedTokens = namesFoldedTokens,
    genericLower = genericLower,
    genericFolded = genericFolded,
    genericTokens = genericTokens,
    phoneticKeys = phoneticKeys,
    altPhoneticKeys = altPhoneticKeys,
    idLower = string.lower(id),
    execLower = extractExecToken(execLine),
    nativeFields = nativeFields,
  }

  return entry, true
end

local function compactList(list: { string }?): { string }?
  if type(list) == "table" and #list > 0 then
    return list
  end
  return nil
end

local function compactStr(s: string?): string?
  if s ~= nil and s ~= "" then
    return s
  end
  return nil
end

-- Strips derived/redundant fields before persisting to index_v2.json.
-- Never serializes folded fields or prepared fields (recomputed deterministically on hydrate).
local function compactEntryForCache(e: DesktopEntry): { [string]: any }
  local out: { [string]: any } = {
    id = e.id,
    path = e.path,
  }
  out.displayName = compactStr(e.displayName)
  out.displayGenericName = compactStr(e.displayGenericName)
  out.icon = compactStr(e.icon)
  out.exec = compactStr(e.exec)
  if e.terminal then
    out.terminal = true
  end

  out.displayNameLower = compactStr(e.displayNameLower)
  out.displayNameTokens = compactList(e.displayNameTokens)
  out.namesLower = compactList(e.namesLower)
  out.namesTokens = compactList(e.namesTokens)
  out.genericLower = compactStr(e.genericLower)
  out.genericTokens = compactList(e.genericTokens)
  out.phoneticKeys = compactList(e.phoneticKeys)
  out.altPhoneticKeys = compactList(e.altPhoneticKeys)
  out.nativeFields = compactList(e.nativeFields)
  return out
end

-- Restores omitted fields on load and deterministically recomputes *Folded fields.
local function hydrateEntry(raw: any): DesktopEntry
  local id: string = if type(raw.id) == "string" then raw.id else ""
  local path: string = if type(raw.path) == "string" then raw.path else ""
  local exec: string = if type(raw.exec) == "string" then raw.exec else ""
  local displayNameLower: string = if type(raw.displayNameLower) == "string" then raw.displayNameLower else ""
  local displayNameTokens: { string } = if type(raw.displayNameTokens) == "table" then raw.displayNameTokens else {}
  local namesLower: { string } = if type(raw.namesLower) == "table" then raw.namesLower else {}
  local namesTokens: { string } = if type(raw.namesTokens) == "table" then raw.namesTokens else {}
  local genericLower: string = if type(raw.genericLower) == "string" then raw.genericLower else ""

  local displayNameFolded = utf8_lower.foldDiacritics(displayNameLower)
  local displayNameFoldedTokens: { string } = {}
  local dispFoldTokSeen: { [string]: boolean } = {}
  for _, tok in ipairs(displayNameTokens) do
    addUnique(displayNameFoldedTokens, dispFoldTokSeen, utf8_lower.foldDiacritics(tok))
  end

  local namesFolded: { string } = {}
  local namesFoldedSeen: { [string]: boolean } = { [displayNameFolded] = true }
  for _, nm in ipairs(namesLower) do
    local folded = utf8_lower.foldDiacritics(nm)
    if not namesFoldedSeen[folded] then
      namesFoldedSeen[folded] = true
      table.insert(namesFolded, folded)
    end
  end

  local namesFoldedTokens: { string } = {}
  local namesFoldTokSeen: { [string]: boolean } = {}
  for _, tok in ipairs(displayNameFoldedTokens) do
    namesFoldTokSeen[tok] = true
  end
  for _, tok in ipairs(namesTokens) do
    addUnique(namesFoldedTokens, namesFoldTokSeen, utf8_lower.foldDiacritics(tok))
  end

  local genericFolded = utf8_lower.foldDiacritics(genericLower)

  return {
    id = id,
    path = path,
    displayName = if type(raw.displayName) == "string" then raw.displayName else "",
    displayGenericName = if type(raw.displayGenericName) == "string" then raw.displayGenericName else "",
    icon = if type(raw.icon) == "string" then raw.icon else "",
    exec = exec,
    terminal = raw.terminal == true,
    displayNameLower = displayNameLower,
    displayNameFolded = displayNameFolded,
    displayNameTokens = displayNameTokens,
    displayNameFoldedTokens = displayNameFoldedTokens,
    namesLower = namesLower,
    namesFolded = namesFolded,
    namesTokens = namesTokens,
    namesFoldedTokens = namesFoldedTokens,
    genericLower = genericLower,
    genericFolded = genericFolded,
    genericTokens = if type(raw.genericTokens) == "table" then raw.genericTokens else {},
    phoneticKeys = if type(raw.phoneticKeys) == "table" then raw.phoneticKeys else {},
    altPhoneticKeys = if type(raw.altPhoneticKeys) == "table" then raw.altPhoneticKeys else {},
    idLower = if type(raw.idLower) == "string" then raw.idLower else string.lower(id),
    execLower = if type(raw.execLower) == "string" then raw.execLower else extractExecToken(exec),
    nativeFields = if type(raw.nativeFields) == "table" then raw.nativeFields else {},
  }
end

function M.new(onUpdated: (({ DesktopEntry }) -> boolean?)?, hasGioArg: boolean?)
  local hasGio = if hasGioArg ~= nil then hasGioArg else (noctalia.commandExists("gio") == true)
  local entries: { DesktopEntry } = {}
  local scanning = false
  local scanStartedAt = 0
  local scanGeneration = 0
  local cacheDirty = false
  local pendingRescan = false
  local pendingRescanOpts: { locales: { string }, displayLocales: { string }, force: boolean }? = nil

  local pendingPaths: { { id: string, path: string } } = {}
  local candidatesByStem: { [string]: { string } } = {}
  local seenIds: { [string]: boolean } = {}
  local inFlight = 0
  local nextIndex = 1
  local buildEntries: { DesktopEntry } = {}
  local buildMtimes: { [string]: number } = {}
  local buildSigs: { [string]: string } = {}
  local buildSubdirs: { string } = {}
  local lastMtimes: { [string]: number } = {}
  local lastSigs: { [string]: string } = {}
  local lastSubdirs: { string } = {}
  local lastCheckTime = 0
  local lastScanTime = 0
  local buildLocalesKey = ""
  local activeLocalesKey = ""
  local buildDesktopEnvKey = ""
  local activeDesktopEnvKey = ""
  local activeLocaleSet: { [string]: boolean } = {}
  local activeDisplayLocales: { string } = { "en" }
  local currentDesktops: { [string]: boolean } = {}
  local tryExecCache: { [string]: boolean } = {}

  local function cachePath(): string?
    local dataDir = noctalia.pluginDataDir()
    if dataDir == nil or dataDir == "" then
      return nil
    end
    return dataDir .. CACHE_FILE
  end

  local function saveCache()
    local path = cachePath()
    if path == nil then
      return
    end
    local compactEntries = table.create(#entries)
    for i = 1, #entries do
      compactEntries[i] = compactEntryForCache(entries[i])
    end
    local ok, encoded = pcall(noctalia.json.encode, {
      version = CACHE_VERSION,
      locales_key = activeLocalesKey,
      desktop_env = activeDesktopEnvKey,
      dir_mtimes = lastMtimes,
      dir_sigs = lastSigs,
      subdirs = lastSubdirs,
      entries = compactEntries,
    })
    if ok and type(encoded) == "string" then
      noctalia.writeFile(path, encoded)
    end
  end

  local function loadCache(): (string?, string?, { [string]: number }?, { [string]: string }?, { string }?, { DesktopEntry }?)
    local path = cachePath()
    if path == nil then
      return nil, nil, nil, nil, nil, nil
    end
    local raw = noctalia.readFile(path)
    if raw == nil or raw == "" then
      return nil, nil, nil, nil, nil, nil
    end
    local ok, decoded = pcall(noctalia.json.decode, raw)
    if not ok or type(decoded) ~= "table" then
      return nil, nil, nil, nil, nil, nil
    end
    if decoded.version ~= CACHE_VERSION or type(decoded.entries) ~= "table" then
      return nil, nil, nil, nil, nil, nil
    end
    local rawEntries = decoded.entries
    local hydrated: { DesktopEntry } = table.create(#rawEntries)
    for i = 1, #rawEntries do
      if type(rawEntries[i]) == "table" then
        table.insert(hydrated, hydrateEntry(rawEntries[i]))
      end
    end
    local desktopEnv = if type(decoded.desktop_env) == "string" then decoded.desktop_env else nil
    local subdirs = if type(decoded.subdirs) == "table" then decoded.subdirs else nil
    local sigs = if type(decoded.dir_sigs) == "table" then decoded.dir_sigs else nil
    return decoded.locales_key, desktopEnv, decoded.dir_mtimes, sigs, subdirs, hydrated
  end

  local pumpBatch: () -> ()
  type DirSnapshot = {
    mtimes: { [string]: number },
    sigs: { [string]: string },
    existingRoots: { string },
    dirNames: { [string]: { string } },
  }
  local startScan: ({ string }, { string }, boolean?, DirSnapshot?) -> ()

  local function abortScan()
    scanGeneration += 1
    scanning = false
    scanStartedAt = 0
    inFlight = 0
    pendingPaths = {}
    candidatesByStem = {}
    buildEntries = {}
    buildMtimes = {}
    buildSigs = {}
    buildSubdirs = {}
    buildLocalesKey = ""
    buildDesktopEnvKey = ""
    seenIds = {}
    tryExecCache = {}
    nextIndex = 1
  end

  local function checkScanWatchdog(now: number)
    if scanStartedAt > now then
      scanStartedAt = now
    end
    if scanning and scanStartedAt > 0 and (now - scanStartedAt) > SCAN_WATCHDOG_SECONDS then
      abortScan()
    end
  end

  local function flushCache(): boolean
    if not cacheDirty or scanning then
      return false
    end
    cacheDirty = false
    saveCache()
    return true
  end

  local function finishScan()
    scanning = false
    scanStartedAt = 0
    entries = buildEntries
    activeLocalesKey = buildLocalesKey
    activeDesktopEnvKey = buildDesktopEnvKey
    lastMtimes = buildMtimes
    lastSigs = buildSigs
    lastSubdirs = buildSubdirs
    lastScanTime = os.time()
    lastCheckTime = lastScanTime
    buildEntries = {}
    pendingPaths = {}
    candidatesByStem = {}
    seenIds = {}
    tryExecCache = {}
    cacheDirty = true
    if onUpdated ~= nil then
      onUpdated(entries)
    else
      flushCache()
    end
    if pendingRescan and pendingRescanOpts ~= nil then
      local opts = pendingRescanOpts
      pendingRescan = false
      pendingRescanOpts = nil
      startScan(opts.locales, opts.displayLocales, opts.force)
    end
  end

  pumpBatch = function()
    while inFlight < BATCH_CONCURRENCY and nextIndex <= #pendingPaths do
      local item = pendingPaths[nextIndex]
      nextIndex += 1

      if not seenIds[item.id] then
        inFlight += 1
        local myGen = scanGeneration
        local accepted = noctalia.readFileAsync(item.path, function(content, err)
          if myGen ~= scanGeneration then
            return
          end
          inFlight -= 1
          if err == nil and type(content) == "string" and not seenIds[item.id] then
            local entry, claim = parseDesktopContent(
              item.id,
              item.path,
              content,
              currentDesktops,
              activeLocaleSet,
              activeDisplayLocales,
              tryExecCache,
              hasGio
            )
            if claim then
              seenIds[item.id] = true
            end
            if entry ~= nil then
              table.insert(buildEntries, entry)
            end
          elseif not seenIds[item.id] then
            local fallbacks = candidatesByStem[item.id]
            if fallbacks ~= nil and #fallbacks > 0 then
              local nextPath = table.remove(fallbacks, 1)
              if nextPath ~= nil then
                table.insert(pendingPaths, { id = item.id, path = nextPath })
              end
            end
          end

          if nextIndex <= #pendingPaths then
            pumpBatch()
          elseif inFlight == 0 then
            finishScan()
          end
        end)

        if not accepted then
          inFlight -= 1
          if inFlight == 0 then
            -- Queue rejected with nothing in flight; abort cleanly and preserve existing entries/cache.
            abortScan()
            return
          else
            nextIndex -= 1
          end
          break
        end
      end
    end

    if nextIndex > #pendingPaths and inFlight == 0 and scanning then
      finishScan()
    end
  end

  local function collectDesktopFiles(
    existingRoots: { string },
    preloaded: DirSnapshot?
  ): ({ { id: string, path: string } }, { [string]: { string } }, { string }, { [string]: number }, { [string]: string })
    local found = {}
    local stemFallbacks: { [string]: { string } } = {}
    local discoveredSubdirs: { string } = {}
    local mtimes: { [string]: number } = {}
    local sigs: { [string]: string } = {}

    local function walkDir(dir: string, idPrefix: string, depth: number)
      local names: { string }? = nil
      if preloaded ~= nil and preloaded.mtimes[dir] ~= nil and preloaded.sigs[dir] ~= nil then
        mtimes[dir] = preloaded.mtimes[dir]
        sigs[dir] = preloaded.sigs[dir]
        names = preloaded.dirNames[dir]
      else
        local info = noctalia.fileInfo(dir)
        if info == nil or not info.isDir then
          return
        end
        mtimes[dir] = info.mtime or 0
        local listed = noctalia.listDir(dir)
        if type(listed) ~= "table" then
          sigs[dir] = ""
          return
        end
        names = listed
        sigs[dir] = hashDirNames(listed)
      end
      if type(names) ~= "table" then
        return
      end
      local sortedNames = table.clone(names)
      table.sort(sortedNames)
      local subdirsHere = {}
      for _, name in ipairs(sortedNames) do
        if name ~= "." and name ~= ".." then
          local fullPath = dir .. "/" .. name
          if string.sub(name, -8) == ".desktop" then
            local baseStem = string.sub(name, 1, -9)
            if baseStem ~= "" then
              local stem = if idPrefix ~= "" then (idPrefix .. "-" .. baseStem) else baseStem
              local fallbacks = stemFallbacks[stem]
              if fallbacks == nil then
                stemFallbacks[stem] = {}
                table.insert(found, { id = stem, path = fullPath })
              else
                table.insert(fallbacks, fullPath)
              end
            end
          elseif depth < MAX_SUBDIR_DEPTH then
            if preloaded ~= nil and preloaded.mtimes[fullPath] ~= nil then
              table.insert(discoveredSubdirs, fullPath)
              local nextPrefix = if idPrefix ~= "" then (idPrefix .. "-" .. name) else name
              table.insert(subdirsHere, { path = fullPath, prefix = nextPrefix })
            else
              local subInfo = noctalia.fileInfo(fullPath)
              if subInfo ~= nil and subInfo.isDir then
                table.insert(discoveredSubdirs, fullPath)
                local nextPrefix = if idPrefix ~= "" then (idPrefix .. "-" .. name) else name
                table.insert(subdirsHere, { path = fullPath, prefix = nextPrefix })
              end
            end
          end
        end
      end
      for _, sub in ipairs(subdirsHere) do
        walkDir(sub.path, sub.prefix, depth + 1)
      end
    end

    for _, dir in ipairs(existingRoots) do
      walkDir(dir, "", 0)
    end
    return found, stemFallbacks, discoveredSubdirs, mtimes, sigs
  end

  startScan = function(locales: { string }, displayLocales: { string }, force: boolean?, snapshot: DirSnapshot?)
    local localesKey = table.concat(locales, ",")
    local now = os.time()
    checkScanWatchdog(now)
    if scanning then
      if localesKey ~= buildLocalesKey or force then
        pendingRescan = true
        pendingRescanOpts = {
          locales = locales,
          displayLocales = displayLocales,
          force = force == true,
        }
      end
      return
    end
    local liveDesktops = getCurrentDesktops()
    local liveDesktopEnvKey = desktopEnvKey(liveDesktops)
    local cachedLocalesKey: string? = nil
    local cachedDesktopEnv: string? = nil
    local cachedMtimes: { [string]: number }? = nil
    local cachedSigs: { [string]: string }? = nil
    local cachedSubdirs: { string }? = nil
    local cachedEntries: { DesktopEntry }? = nil

    if not force or #entries == 0 then
      cachedLocalesKey, cachedDesktopEnv, cachedMtimes, cachedSigs, cachedSubdirs, cachedEntries = loadCache()
    end

    local snap: DirSnapshot
    local checkSubdirs = if #lastSubdirs > 0 then lastSubdirs else cachedSubdirs
    if snapshot ~= nil then
      snap = snapshot
    else
      local allDirs = getApplicationDirs()
      local liveMtimes, liveSigs, existingRoots, dirNames = computeDirSnapshot(allDirs, checkSubdirs)
      snap = {
        mtimes = liveMtimes,
        sigs = liveSigs,
        existingRoots = existingRoots,
        dirNames = dirNames,
      }
    end

    if
      cachedEntries ~= nil
      and #entries == 0
      and cachedLocalesKey == localesKey
      and cachedDesktopEnv == liveDesktopEnvKey
    then
      entries = cachedEntries
      activeLocalesKey = cachedLocalesKey or ""
      activeDesktopEnvKey = liveDesktopEnvKey
      if onUpdated ~= nil then
        onUpdated(entries)
      end
    end

    if
      not force
      and cachedEntries ~= nil
      and cachedLocalesKey == localesKey
      and cachedDesktopEnv == liveDesktopEnvKey
      and mapsEqual(cachedMtimes, snap.mtimes)
      and mapsEqual(cachedSigs, snap.sigs)
    then
      lastMtimes = snap.mtimes
      lastSigs = snap.sigs
      lastSubdirs = checkSubdirs or {}
      lastCheckTime = now
      lastScanTime = now
      if #entries == 0 or activeLocalesKey ~= localesKey or activeDesktopEnvKey ~= liveDesktopEnvKey then
        entries = cachedEntries
        activeLocalesKey = localesKey
        activeDesktopEnvKey = liveDesktopEnvKey
        if onUpdated ~= nil then
          onUpdated(entries)
        end
      end
      return
    end

    -- Collect desktop files before setting scanning=true so a budget abort
    -- can never wedge future refreshes.
    lastCheckTime = now
    local foundPaths, stemFallbacks, discoveredSubdirs, scanMtimes, scanSigs = collectDesktopFiles(snap.existingRoots, snap)

    -- Keep existing working entries live until the background scan completes
    scanGeneration += 1
    scanning = true
    scanStartedAt = now
    pendingRescan = false
    pendingRescanOpts = nil
    buildLocalesKey = localesKey
    buildDesktopEnvKey = liveDesktopEnvKey
    activeLocaleSet = {}
    for _, loc in ipairs(locales) do
      activeLocaleSet[loc] = true
    end
    activeDisplayLocales = displayLocales
    currentDesktops = liveDesktops
    tryExecCache = {}
    buildSubdirs = discoveredSubdirs
    buildMtimes = scanMtimes
    buildSigs = scanSigs
    buildEntries = {}
    seenIds = {}
    pendingPaths = foundPaths
    candidatesByStem = stemFallbacks
    nextIndex = 1
    inFlight = 0

    if #pendingPaths == 0 then
      finishScan()
      return
    end

    pumpBatch()
  end

  local function maybeRefresh(locales: { string }, displayLocales: { string }, fullSigCheck: boolean?): boolean
    local now = os.time()
    checkScanWatchdog(now)
    if lastCheckTime > now then
      lastCheckTime = now
    end
    if lastScanTime > now then
      lastScanTime = now
    end
    if scanning then
      return false
    end
    if lastCheckTime > 0 and (now - lastCheckTime) < REFRESH_CHECK_INTERVAL then
      return false
    end
    lastCheckTime = now

    if fullSigCheck and lastScanTime > 0 and (now - lastScanTime) >= REFRESH_TTL_SECONDS then
      startScan(locales, displayLocales, true, nil)
      return true
    end

    local allDirs = getApplicationDirs()

    -- Only call listDir + hashDirNames when mtime <= 1 (NixOS/Guix pinned mtimes)
    -- or when mtime itself has changed (skip redundant listDir on unchanged dirs even on fullSigCheck).
    local seen: { [string]: boolean } = {}
    local changed = false
    local function checkFast(dir: string)
      if changed or seen[dir] then
        return
      end
      seen[dir] = true
      local info = noctalia.fileInfo(dir)
      local exists = info ~= nil and info.isDir
      if not exists then
        if lastMtimes[dir] ~= nil then
          changed = true
        end
        return
      end
      local mtime = info.mtime or 0
      if lastMtimes[dir] ~= mtime then
        changed = true
        return
      end
      if mtime <= 1 then
        local names = noctalia.listDir(dir)
        local sig = if type(names) == "table" then hashDirNames(names) else ""
        if lastSigs[dir] ~= sig then
          changed = true
        end
      end
    end

    for _, dir in ipairs(allDirs) do
      checkFast(dir)
    end
    for _, dir in ipairs(lastSubdirs) do
      checkFast(dir)
    end
    if not changed then
      for dir, _ in pairs(lastMtimes) do
        if not seen[dir] then
          changed = true
          break
        end
      end
    end

    if changed then
      startScan(locales, displayLocales, true, nil)
      return true
    end

    return false
  end

  return {
    getEntries = function(): { DesktopEntry }
      return entries
    end,
    getLocalesKey = function(): string
      return activeLocalesKey
    end,
    isScanning = function(): boolean
      return scanning
    end,
    flushCache = flushCache,
    startScan = startScan,
    maybeRefresh = maybeRefresh,
  }
end

return M
