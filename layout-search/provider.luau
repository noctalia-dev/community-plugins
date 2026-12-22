--!strict
-- Noctalia launcher provider: cross-layout, transliteration, diacritic folding,
-- phonetic, custom-alias, and UTF-8 case-insensitive fallback search for .desktop apps.

local utf8_lower = require("./lib/utf8_lower.luau")
local layouts = require("./lib/layouts.luau")
local translit = require("./lib/translit.luau")
local desktop_index = require("./lib/desktop_index.luau")
local exec_util = require("./lib/exec.luau")

-- Scoring hierarchy (Noctalia native AppProvider exact/prefix sits around 3000)
local BASE_ALIAS = 3100
local BASE_UTF8_CASE = 2950
local BASE_LAYOUT_PREFIX = 2800
local BASE_LAYOUT_INWORD = 2400
local BASE_DIACRITIC_PREFIX = 2750
local BASE_DIACRITIC_INWORD = 2350
local BASE_TRANSLIT_PREFIX = 2600
local BASE_TRANSLIT_INWORD = 2200
local BASE_PHONETIC = 2300
local MAX_FRECENCY_BONUS = 50

-- Small tiebreakers so displayName matches always beat secondary Name[*] matches
local BOOST_DISPLAY_NAME = 25
local BOOST_FULL_PREFIX = 25
local BOOST_WORD_PREFIX = 10

-- GenericName-only match scores (intentionally capped at 100..500)
local GENERIC_PREFIX_BASE = 450
local GENERIC_WORD_PREFIX_BASE = 340
local GENERIC_INWORD_BASE = 210

-- Strict single-token fuzzy threshold to eliminate scattered cross-word noise
local MIN_FUZZY_LEN = 3
local MIN_FUZZY_SCORE = 0.0
local MIN_FUZZY_DENSITY = 0.45

-- Soft wall-clock budget guard for very large app lists (300+ entries).
local hasNowMs = type(noctalia.nowMs) == "function"
local QUERY_BUDGET_MS = 14
local FUZZY_BUDGET_MS = 10

local lastQuery: string? = nil
local usageMap: { [string]: number } = {}
local hasGio = noctalia.commandExists("gio")

type AliasEntry = {
  rawKey: string,
  targetRaw: string,
  targetLower: string,
  targetFolded: string,
  keysLower: { string },
}

type PreparedEntry = {
  nameBlob: string,
  foldBlob: string?,
  altFoldedName: string?,
  altFoldedTokens: { string }?,
  altFoldedNames: { string }?,
  altFoldedNameTokens: { string }?,
  genericLower: string,
  genericFolded: string,
  hasGenericDiacritic: boolean,
  genericFoldedTokens: { string }?,
  phonBlob: string?,
}

type VariantInfo = {
  text: string,
  len: number,
  byteLen: number,
  firstChar: string,
  lastChar: string,
  hint: string,
  differsFromRaw: boolean,
}

local cfg = {
  primaryLayout = "auto",
  extraLayouts = {} :: { string },
  enableTranslit = true,
  enablePhonetic = true,
  enableDiacritics = true,
  enableUtf8Case = true,
  showMatchHint = true,
  minQueryLen = 2,
  maxResults = 12,
  trackFrecency = true,
  aliases = {} :: { [string]: string },
}

local activeLayoutIds: { string } = {}
local autoScriptFallback = false
local activeLocales: { string } = {}
local activeDisplayLocales: { string } = { "en" }
local activeLocalesKey = ""
local includeGreekLat = false
local compiledAliases: { AliasEntry } = {}

local trim = utf8_lower.trim
local firstUtf8Char = utf8_lower.firstChar
local lastUtf8Char = utf8_lower.lastChar

local prepared: { PreparedEntry } = {}
local preparedForEntries: { any }? = nil

local function buildBlob(primary: string?, extra: { string }?): string
  local hasExtra = type(extra) == "table" and #extra > 0
  local base = primary or ""
  if not hasExtra then
    return "\0" .. base .. "\0"
  end
  return "\0" .. base .. "\0" .. table.concat(extra :: { string }, "\0") .. "\0"
end

local function rebuildPrepared(entries: { any })
  local count = #entries
  local out = table.create(count)
  for i = 1, count do
    local entry = entries[i]
    -- Ensure derived fields exist even if loaded from an older or compact cache.
    if entry.displayNameLower == nil then
      entry.displayNameLower = ""
    end
    if entry.displayNameFolded == nil then
      entry.displayNameFolded = entry.displayNameLower
    end
    if entry.displayNameTokens == nil then
      entry.displayNameTokens = {}
    end
    if entry.displayNameFoldedTokens == nil then
      entry.displayNameFoldedTokens = entry.displayNameTokens
    end
    if entry.namesLower == nil then
      entry.namesLower = {}
    end
    if entry.namesFolded == nil then
      entry.namesFolded = entry.namesLower
    end
    if entry.namesTokens == nil then
      entry.namesTokens = {}
    end
    if entry.namesFoldedTokens == nil then
      entry.namesFoldedTokens = entry.namesTokens
    end
    if entry.genericLower == nil then
      entry.genericLower = ""
    end
    if entry.genericFolded == nil then
      entry.genericFolded = entry.genericLower
    end
    if entry.genericTokens == nil then
      entry.genericTokens = {}
    end
    if entry.idLower == nil then
      entry.idLower = string.lower(entry.id or "")
    end
    if entry.execLower == nil then
      entry.execLower = string.lower(entry.exec or "")
    end

    local nameBlob = buildBlob(entry.displayNameLower, entry.namesLower)
    local altFoldedName = utf8_lower.foldDiacriticsAlt(entry.displayNameLower)
    local altFoldedTokens: { string }? = if altFoldedName ~= nil
      then utf8_lower.tokenize(altFoldedName)
      else nil

    local altFoldedNames: { string }? = nil
    local altFoldedNameTokens: { string }? = nil
    local altFoldTokSeen: { [string]: boolean }? = nil
    for j = 1, #entry.namesLower do
      local alt = utf8_lower.foldDiacriticsAlt(entry.namesLower[j])
      if alt ~= nil then
        if altFoldedNames == nil then
          altFoldedNames = {}
          altFoldedNameTokens = {}
          altFoldTokSeen = {}
        end
        table.insert(altFoldedNames :: { string }, alt)
        local toks = utf8_lower.tokenize(alt)
        for k = 1, #toks do
          local tok = toks[k]
          if not (altFoldTokSeen :: { [string]: boolean })[tok] then
            (altFoldTokSeen :: { [string]: boolean })[tok] = true
            table.insert(altFoldedNameTokens :: { string }, tok)
          end
        end
      end
    end

    local foldBlobCandidate = buildBlob(entry.displayNameFolded, entry.namesFolded)
    if altFoldedName ~= nil then
      foldBlobCandidate = foldBlobCandidate .. altFoldedName .. "\0"
    end
    if altFoldedNames ~= nil then
      foldBlobCandidate = foldBlobCandidate .. table.concat(altFoldedNames, "\0") .. "\0"
    end
    local foldBlob: string? = if foldBlobCandidate ~= nameBlob then foldBlobCandidate else nil

    local genericLower = entry.genericLower
    local genericFolded = entry.genericFolded
    local hasGenericDiacritic = genericFolded ~= genericLower
    local genericFoldedTokens = if hasGenericDiacritic
      then utf8_lower.tokenize(genericFolded)
      else entry.genericTokens

    local pk = entry.phoneticKeys
    local apk = entry.altPhoneticKeys
    local hasPk = type(pk) == "table" and #pk > 0
    local hasApk = type(apk) == "table" and #apk > 0
    local phonBlob: string? = nil
    if hasPk and hasApk then
      phonBlob = "\0" .. table.concat(pk, "\0") .. "\0" .. table.concat(apk, "\0") .. "\0"
    elseif hasPk then
      phonBlob = "\0" .. table.concat(pk, "\0") .. "\0"
    elseif hasApk then
      phonBlob = "\0" .. table.concat(apk, "\0") .. "\0"
    end

    out[i] = {
      nameBlob = nameBlob,
      foldBlob = foldBlob,
      altFoldedName = altFoldedName,
      altFoldedTokens = altFoldedTokens,
      altFoldedNames = altFoldedNames,
      altFoldedNameTokens = altFoldedNameTokens,
      genericLower = genericLower,
      genericFolded = genericFolded,
      hasGenericDiacritic = hasGenericDiacritic,
      genericFoldedTokens = genericFoldedTokens,
      phonBlob = phonBlob,
    }
  end
  prepared = out
  preparedForEntries = entries
end

local function usagePath(): string?
  local dataDir = noctalia.pluginDataDir()
  if dataDir == nil or dataDir == "" then
    return nil
  end
  return dataDir .. "/usage.json"
end

local function loadUsage()
  local path = usagePath()
  if path == nil then
    return
  end
  local raw = noctalia.readFile(path)
  if raw == nil or raw == "" then
    return
  end
  local ok, decoded = pcall(noctalia.json.decode, raw)
  if ok and type(decoded) == "table" then
    usageMap = decoded
  end
end

local function saveUsage()
  local path = usagePath()
  if path == nil then
    return
  end
  local ok, encoded = pcall(noctalia.json.encode, usageMap)
  if ok and type(encoded) == "string" then
    noctalia.writeFile(path, encoded)
  end
end

local function frecencyBonus(id: string): number
  if not cfg.trackFrecency then
    return 0
  end
  local count = usageMap[id] or 0
  if count <= 0 then
    return 0
  end
  return math.min(count * 5, MAX_FRECENCY_BONUS)
end

local function compileAliases(rawMap: { [string]: string })
  local out: { AliasEntry } = {}
  for k, v in pairs(rawMap) do
    if type(k) == "string" and type(v) == "string" then
      local tk = trim(k)
      local tv = trim(v)
      if tk ~= "" and tv ~= "" then
        local kl = utf8_lower.lower(tk)
        local kf = utf8_lower.foldDiacritics(kl)
        local keys = {}
        local seen: { [string]: boolean } = {}
        local function addKey(s: string)
          if s ~= "" and not seen[s] then
            seen[s] = true
            table.insert(keys, s)
          end
        end
        addKey(kl)
        addKey(kf)
        local aliasLayoutIds = activeLayoutIds
        if autoScriptFallback then
          local detected = layouts.detectLayoutsFromQuery(kl)
          if #detected > 0 then
            local merged = {}
            local seenLayout: { [string]: boolean } = {}
            for _, id in ipairs(activeLayoutIds) do
              seenLayout[id] = true
              table.insert(merged, id)
            end
            for _, id in ipairs(detected) do
              if not seenLayout[id] then
                seenLayout[id] = true
                table.insert(merged, id)
              end
            end
            aliasLayoutIds = merged
          end
        end
        for _, swapped in ipairs(layouts.swapVariants(kl, aliasLayoutIds)) do
          addKey(swapped)
          addKey(utf8_lower.foldDiacritics(swapped))
        end
        local tl = utf8_lower.lower(tv)
        table.insert(out, {
          rawKey = tk,
          targetRaw = tv,
          targetLower = tl,
          targetFolded = utf8_lower.foldDiacritics(tl),
          keysLower = keys,
        })
      end
    end
  end
  compiledAliases = out
end

local function loadConfig(): boolean
  local primary = noctalia.getConfig("primary_layout")
  cfg.primaryLayout = if type(primary) == "string" and primary ~= "" then primary else "auto"

  local extra = noctalia.getConfig("extra_layouts")
  if type(extra) == "table" then
    local list = {}
    for _, item in ipairs(extra) do
      if type(item) == "string" then
        local t = trim(item)
        if t ~= "" then
          table.insert(list, t)
        end
      end
    end
    cfg.extraLayouts = list
  else
    cfg.extraLayouts = {}
  end

  local enTranslit = noctalia.getConfig("enable_translit")
  cfg.enableTranslit = enTranslit ~= false

  local enPhonetic = noctalia.getConfig("enable_phonetic")
  cfg.enablePhonetic = enPhonetic ~= false

  local enDiacritics = noctalia.getConfig("enable_diacritics")
  cfg.enableDiacritics = enDiacritics ~= false

  local enUtf8 = noctalia.getConfig("enable_utf8_case")
  cfg.enableUtf8Case = enUtf8 ~= false

  local showHint = noctalia.getConfig("show_match_hint")
  cfg.showMatchHint = showHint ~= false

  local minLen = noctalia.getConfig("min_query_len")
  cfg.minQueryLen = if type(minLen) == "number" and minLen >= 1 then math.floor(minLen) else 2

  local maxRes = noctalia.getConfig("max_results")
  cfg.maxResults = if type(maxRes) == "number" and maxRes >= 1 then math.floor(maxRes) else 12

  local trackFrec = noctalia.getConfig("track_frecency")
  cfg.trackFrecency = trackFrec ~= false

  local rawAliases = noctalia.getConfig("aliases")
  if type(rawAliases) == "table" then
    cfg.aliases = rawAliases
  else
    cfg.aliases = {}
  end

  activeLayoutIds = layouts.resolveActiveLayouts(cfg.primaryLayout, cfg.extraLayouts)
  autoScriptFallback = string.lower(cfg.primaryLayout) == "auto" and not layouts.hasLocaleLayout()
  includeGreekLat = false
  for _, id in ipairs(activeLayoutIds) do
    if id == "el" then
      includeGreekLat = true
      break
    end
  end

  local prevLocalesKey = activeLocalesKey
  local _, _, displayLocales
  activeLocales, _, _, displayLocales = layouts.getActiveLocales(activeLayoutIds)
  activeDisplayLocales = displayLocales
  activeLocalesKey = table.concat(activeLocales, ",")

  compileAliases(cfg.aliases)
  return prevLocalesKey ~= "" and prevLocalesKey ~= activeLocalesKey
end

-- Returns true if Noctalia's built-in AppProvider (ASCII lowercase + fzy) already matches.
local function nativeAppProviderMatches(rawAsciiLower: string, entry: any): boolean
  local patLen = #rawAsciiLower
  if patLen == 0 then
    return false
  end
  -- Both rawAsciiLower and nativeFields are ASCII-lowercased only (non-ASCII case preserved),
  -- matching AppProvider's byte-level fzy comparison.
  local firstChar = firstUtf8Char(rawAsciiLower)
  local nativeFields = entry.nativeFields
  if type(nativeFields) == "table" then
    for i = 1, #nativeFields do
      local field = nativeFields[i]
      if #field >= patLen and string.find(field, firstChar, 1, true) ~= nil then
        if noctalia.fuzzyScore(rawAsciiLower, field) ~= nil then
          return true
        end
      end
    end
  end
  local idLower = entry.idLower or ""
  if #idLower >= patLen and string.find(idLower, firstChar, 1, true) ~= nil then
    if noctalia.fuzzyScore(rawAsciiLower, idLower) ~= nil then
      return true
    end
  end
  local execLower = entry.execLower or ""
  if #execLower >= patLen and string.find(execLower, firstChar, 1, true) ~= nil then
    if noctalia.fuzzyScore(rawAsciiLower, execLower) ~= nil then
      return true
    end
  end
  return false
end

-- Checks if any pre-filtered custom alias targets this entry.
-- Returns the matched raw alias key or nil.
local function matchAlias(entry: any, matchedAliases: { AliasEntry }): string?
  local dLower = entry.displayNameLower or ""
  local dFolded = entry.displayNameFolded or ""
  local idLower = entry.idLower or ""
  local altNames = entry.namesLower
  local hasAlt = type(altNames) == "table" and #altNames > 0

  for i = 1, #matchedAliases do
    local alias = matchedAliases[i]
    local tgt = alias.targetLower
    local tgtNoExt = if string.sub(tgt, -8) == ".desktop" then string.sub(tgt, 1, -9) else tgt
    local tgtFold = alias.targetFolded
    if idLower == tgt or idLower == tgtNoExt then
      return alias.rawKey
    end
    if dLower == tgt or (tgtFold ~= "" and dFolded == tgtFold) then
      return alias.rawKey
    end
    if string.find(dLower, tgt, 1, true) == 1 or (tgtFold ~= "" and string.find(dFolded, tgtFold, 1, true) == 1) then
      return alias.rawKey
    end
    if hasAlt then
      local altFolded = entry.namesFolded
      for j = 1, #altNames do
        local nm = altNames[j]
        if nm == tgt or string.find(nm, tgt, 1, true) == 1 then
          return alias.rawKey
        end
      end
      if tgtFold ~= "" and type(altFolded) == "table" then
        for j = 1, #altFolded do
          local nm = altFolded[j]
          if nm == tgtFold or string.find(nm, tgtFold, 1, true) == 1 then
            return alias.rawKey
          end
        end
      end
    end
  end
  return nil
end

-- Matches pattern strictly against a full name or individual words (never jumping across spaces).
-- Non-fuzzy fast path only; fuzzy scoring runs in Pass 2 via fuzzyScoreTokens.
-- Returns (kind: "prefix" | "word_prefix" | "inword" | nil, bonus: number).
local function matchNameAndTokens(
  pattern: string,
  patByteLen: number,
  fullName: string,
  tokens: { string }?
): (string?, number)
  if pattern == "" then
    return nil, 0
  end

  local bestKind: string? = nil
  local bestBonus = 0

  if fullName ~= "" then
    local pos = string.find(fullName, pattern, 1, true)
    if pos == 1 then
      local exactBonus = if #fullName == patByteLen then 20 else 0
      return "prefix", BOOST_FULL_PREFIX + exactBonus
    elseif pos ~= nil and pos > 1 and string.byte(fullName, pos - 1) == 32 then
      local afterPos = pos + patByteLen
      local isWordEnd = afterPos > #fullName or string.byte(fullName, afterPos) == 32
      if isWordEnd then
        return "word_prefix", BOOST_WORD_PREFIX + 15
      end
      bestKind = "word_prefix"
      bestBonus = BOOST_WORD_PREFIX
    end
  end

  if type(tokens) ~= "table" or #tokens == 0 then
    return bestKind, bestBonus
  end

  for i = 1, #tokens do
    local tok = tokens[i]
    local tokByteLen = #tok
    if tokByteLen >= patByteLen then
      local pos = string.find(tok, pattern, 1, true)
      if pos == 1 then
        local bonus = BOOST_WORD_PREFIX + (if tokByteLen == patByteLen then 15 else 0)
        if bestKind ~= "word_prefix" or bonus > bestBonus then
          bestKind = "word_prefix"
          bestBonus = bonus
        end
      elseif pos ~= nil and bestKind ~= "word_prefix" then
        local density = math.min(patByteLen / math.max(tokByteLen, 1), 1.0)
        local bonus = math.floor(density * 12)
        if bestKind ~= "inword" or bonus > bestBonus then
          bestKind = "inword"
          bestBonus = bonus
        end
      end
    end
  end

  return bestKind, bestBonus
end

-- Pass 2 fuzzy-only scorer for displayName tokens (altNames and generic never use fuzzy).
local function fuzzyScoreTokens(
  pattern: string,
  patCharLen: number,
  firstChar: string,
  tokens: { string }?
): number?
  if type(tokens) ~= "table" or #tokens == 0 then
    return nil
  end
  local patByteLen = #pattern
  local bestBonus: number? = nil
  for i = 1, #tokens do
    local tok = tokens[i]
    if #tok >= patByteLen and string.find(tok, firstChar, 1, true) ~= nil then
      local s = noctalia.fuzzyScore(pattern, tok)
      if s ~= nil and s >= MIN_FUZZY_SCORE then
        local density = patCharLen / math.max(utf8_lower.len(tok), 1)
        if density >= MIN_FUZZY_DENSITY or s >= 1.5 then
          local bonus = math.max(0, math.min(math.floor(s * 2), 10))
          if bestBonus == nil or bonus > bestBonus then
            bestBonus = bonus
          end
        end
      end
    end
  end
  return bestBonus
end

local function scoreWithBase(
  kind: string?,
  bonus: number,
  prefixBase: number,
  inwordBase: number,
  isDisplayName: boolean
): number?
  if kind == nil then
    return nil
  end
  local displayBoost = if isDisplayName then BOOST_DISPLAY_NAME else 0
  if kind == "prefix" or kind == "word_prefix" then
    return prefixBase + bonus + displayBoost
  end
  return inwordBase + bonus + displayBoost
end

local function scoreNameFields(
  pattern: string,
  patByteLen: number,
  entry: any,
  useFolded: boolean,
  prefixBase: number,
  inwordBase: number,
  prep: PreparedEntry?
): number?
  local best: number? = nil

  local dName = if useFolded then entry.displayNameFolded else entry.displayNameLower
  local dToks = if useFolded then entry.displayNameFoldedTokens else entry.displayNameTokens
  local k1, b1 = matchNameAndTokens(pattern, patByteLen, dName or "", dToks)
  local s1 = scoreWithBase(k1, b1, prefixBase, inwordBase, true)
  if s1 ~= nil then
    -- Early exit: displayName prefix with BOOST_DISPLAY_NAME always beats any secondary altName.
    if k1 == "prefix" then
      return s1
    end
    best = s1
  end

  if useFolded and prep ~= nil and prep.altFoldedName ~= nil then
    local ka, ba = matchNameAndTokens(pattern, patByteLen, prep.altFoldedName, prep.altFoldedTokens)
    local sa = scoreWithBase(ka, ba, prefixBase, inwordBase, true)
    if sa ~= nil then
      if ka == "prefix" then
        return sa
      end
      if best == nil or sa > best then
        best = sa
      end
    end
  end

  local altNames = if useFolded then entry.namesFolded else entry.namesLower
  if type(altNames) == "table" and #altNames > 0 then
    for i = 1, #altNames do
      local nm = altNames[i]
      if string.find(nm, pattern, 1, true) == 1 then
        local exactBonus = if #nm == patByteLen then 20 else 0
        local s = prefixBase + BOOST_FULL_PREFIX + exactBonus
        if best == nil or s > best then
          best = s
        end
        if exactBonus > 0 then
          break
        end
      end
    end
  end

  if useFolded and prep ~= nil and prep.altFoldedNames ~= nil then
    local extraAlt = prep.altFoldedNames
    for i = 1, #extraAlt do
      local nm = extraAlt[i]
      if string.find(nm, pattern, 1, true) == 1 then
        local exactBonus = if #nm == patByteLen then 20 else 0
        local s = prefixBase + BOOST_FULL_PREFIX + exactBonus
        if best == nil or s > best then
          best = s
        end
        if exactBonus > 0 then
          break
        end
      end
    end
  end

  local altToks = if useFolded then entry.namesFoldedTokens else entry.namesTokens
  if type(altToks) == "table" and #altToks > 0 then
    local k2, b2 = matchNameAndTokens(pattern, patByteLen, "", altToks)
    local s2 = scoreWithBase(k2, b2, prefixBase, inwordBase, false)
    if s2 ~= nil and (best == nil or s2 > best) then
      best = s2
    end
  end

  if useFolded and prep ~= nil and prep.altFoldedNameTokens ~= nil then
    local k2a, b2a = matchNameAndTokens(pattern, patByteLen, "", prep.altFoldedNameTokens)
    local s2a = scoreWithBase(k2a, b2a, prefixBase, inwordBase, false)
    if s2a ~= nil and (best == nil or s2a > best) then
      best = s2a
    end
  end

  return best
end

local function scoreGenericFields(
  pattern: string,
  patByteLen: number,
  genericName: string,
  genericTokens: { string }?
): number?
  if genericName == "" then
    return nil
  end
  local kind, bonus = matchNameAndTokens(pattern, patByteLen, genericName, genericTokens)
  if kind == "prefix" then
    return math.min(500, GENERIC_PREFIX_BASE + bonus)
  elseif kind == "word_prefix" then
    return math.min(400, GENERIC_WORD_PREFIX_BASE + bonus)
  elseif kind == "inword" then
    return math.min(280, GENERIC_INWORD_BASE + bonus)
  end
  return nil
end

local function matchPhoneticKeys(queryPhonetic: string, qlen: number, keys: { string }?): (number, boolean)
  if type(keys) ~= "table" or #keys == 0 then
    return 0, false
  end
  local best = 0
  local matched = false
  for i = 1, #keys do
    local key = keys[i]
    local klen = #key
    if klen >= qlen and string.find(key, queryPhonetic, 1, true) == 1 then
      if klen == qlen then
        return 30, true
      elseif 10 > best then
        best = 10
        matched = true
      end
    end
  end
  return best, matched
end

local runQuery: (string) -> ()

local indexer = desktop_index.new(function(entries)
  rebuildPrepared(entries)
  if lastQuery ~= nil and lastQuery ~= "" then
    runQuery(lastQuery)
    return true
  end
  return false
end, hasGio)

local entryById: { [string]: any } = {}

local function formatSubtitle(hint: string?, genericName: string): string
  if cfg.showMatchHint and hint ~= nil and hint ~= "" then
    if genericName ~= "" then
      return hint .. " · " .. genericName
    end
    return hint
  end
  return genericName
end

local function makeVariant(text: string, hintPrefix: string, differsFromRaw: boolean): VariantInfo
  return {
    text = text,
    len = utf8_lower.len(text),
    byteLen = #text,
    firstChar = firstUtf8Char(text),
    lastChar = lastUtf8Char(text),
    hint = if hintPrefix ~= "" then (hintPrefix .. text) else "",
    differsFromRaw = differsFromRaw,
  }
end

local function tryVariantPass1(
  entry: any,
  prep: PreparedEntry?,
  blob: string?,
  genericText: string,
  genericTokens: { string }?,
  allowGeneric: boolean,
  v: VariantInfo,
  useFolded: boolean,
  prefixBase: number,
  inwordBase: number,
  bestScore: number?,
  bestHint: string?
): (number?, string?)
  if blob ~= nil and string.find(blob, v.text, 1, true) ~= nil then
    local s = scoreNameFields(v.text, v.byteLen, entry, useFolded, prefixBase, inwordBase, prep)
    if s ~= nil and (bestScore == nil or s > bestScore) then
      bestScore = s
      bestHint = v.hint
    end
  end
  if
    bestScore == nil
    and allowGeneric
    and genericText ~= ""
    and string.find(genericText, v.text, 1, true) ~= nil
  then
    local gs = scoreGenericFields(v.text, v.byteLen, genericText, genericTokens)
    if gs ~= nil then
      return gs, v.hint
    end
  end
  return bestScore, bestHint
end

local function tryVariantPass2(
  targetText: string,
  tokens: { string }?,
  v: VariantInfo,
  inwordBase: number,
  bestScore: number?,
  bestHint: string?
): (number?, string?)
  local p1 = string.find(targetText, v.firstChar, 1, true)
  if p1 ~= nil and string.find(targetText, v.lastChar, p1 + #v.firstChar, true) ~= nil then
    local bonus = fuzzyScoreTokens(v.text, v.len, v.firstChar, tokens)
    if bonus ~= nil then
      local s = inwordBase + bonus + BOOST_DISPLAY_NAME
      if bestScore == nil or s > bestScore then
        return s, v.hint
      end
    end
  end
  return bestScore, bestHint
end

local function pushResult(results: { any }, entry: any, score: number, hint: string?)
  entryById[entry.id] = entry
  local title = if entry.displayName ~= nil and entry.displayName ~= "" then entry.displayName else entry.id
  local generic = entry.displayGenericName or ""
  table.insert(results, {
    id = entry.id,
    title = title,
    subtitle = formatSubtitle(hint, generic),
    icon = if entry.icon ~= nil and entry.icon ~= "" then entry.icon else nil,
    score = score + frecencyBonus(entry.id),
  })
end

runQuery = function(text: string)
  local callbackStart = if hasNowMs then noctalia.nowMs() else 0
  lastQuery = text
  local entries = indexer.getEntries()
  local trimmed = trim(text)
  if trimmed == "" then
    if #entries > 0 then
      -- Flush deferred cache write on empty query where no matching runs.
      if not indexer.flushCache() then
        -- Run full directory signature check on empty query where no matching runs.
        indexer.maybeRefresh(activeLocales, activeDisplayLocales, true)
      end
    end
    launcher.setResults(text, {})
    return
  end

  local rawCharLen = utf8_lower.len(trimmed)
  if rawCharLen < cfg.minQueryLen then
    if #entries > 0 then
      indexer.flushCache()
    end
    if #compiledAliases > 0 and #entries > 0 then
      local shortLower = utf8_lower.lower(trimmed)
      local shortCandidates = { shortLower }
      if cfg.enableDiacritics then
        local fBase = utf8_lower.foldDiacritics(shortLower)
        if fBase ~= shortLower then
          table.insert(shortCandidates, fBase)
        end
        local fAlt = utf8_lower.foldDiacriticsAlt(shortLower)
        if fAlt ~= nil and fAlt ~= fBase and fAlt ~= shortLower then
          table.insert(shortCandidates, fAlt)
        end
      end
      local shortLayoutIds = activeLayoutIds
      if autoScriptFallback then
        local detected = layouts.detectLayoutsFromQuery(shortLower)
        if #detected > 0 then
          local merged = {}
          local seenLayout: { [string]: boolean } = {}
          for i = 1, #activeLayoutIds do
            local id = activeLayoutIds[i]
            seenLayout[id] = true
            table.insert(merged, id)
          end
          for i = 1, #detected do
            local id = detected[i]
            if not seenLayout[id] then
              seenLayout[id] = true
              table.insert(merged, id)
            end
          end
          shortLayoutIds = merged
        end
      end
      for _, s in ipairs(layouts.swapVariants(shortLower, shortLayoutIds)) do
        table.insert(shortCandidates, s)
      end

      local shortMatched: { AliasEntry } = {}
      for i = 1, #compiledAliases do
        local alias = compiledAliases[i]
        local akList = alias.keysLower
        local keyMatched = false
        for j = 1, #shortCandidates do
          local q = shortCandidates[j]
          for k = 1, #akList do
            if q == akList[k] then
              keyMatched = true
              break
            end
          end
          if keyMatched then
            break
          end
        end
        if keyMatched then
          table.insert(shortMatched, alias)
        end
      end

      if #shortMatched > 0 then
        local shortResults = {}
        entryById = {}
        for i = 1, #entries do
          local entry = entries[i]
          local aliasKey = matchAlias(entry, shortMatched)
          if aliasKey ~= nil then
            pushResult(shortResults, entry, BASE_ALIAS, "★ " .. aliasKey)
          end
        end
        table.sort(shortResults, function(a, b)
          if a.score ~= b.score then
            return a.score > b.score
          end
          return a.title < b.title
        end)
        if #shortResults > cfg.maxResults then
          local capped = {}
          for i = 1, cfg.maxResults do
            capped[i] = shortResults[i]
          end
          shortResults = capped
        end
        launcher.setResults(text, shortResults)
        return
      end
    end
    launcher.setResults(text, {})
    return
  end

  if #entries == 0 then
    indexer.startScan(activeLocales, activeDisplayLocales, false)
    launcher.setResults(text, {})
    return
  end

  if preparedForEntries ~= entries then
    rebuildPrepared(entries)
  end

  local rawAsciiLower = string.lower(trimmed)
  local rawUtf8Lower = utf8_lower.lower(trimmed)
  local rawByteLen = #rawUtf8Lower
  local rawFirstChar = firstUtf8Char(rawUtf8Lower)
  local rawLastChar = lastUtf8Char(rawUtf8Lower)
  local rawHasUtf8 = (rawUtf8Lower ~= rawAsciiLower) or utf8_lower.hasNonAscii(rawUtf8Lower)
  local checkUtf8Case = cfg.enableUtf8Case and rawHasUtf8

  local hasFuzzyCandidate = checkUtf8Case and rawCharLen >= MIN_FUZZY_LEN

  local foldedVariants: { VariantInfo } = {}
  if cfg.enableDiacritics then
    local fBase = utf8_lower.foldDiacritics(rawUtf8Lower)
    local fvBase = makeVariant(fBase, "≈ ", fBase ~= rawUtf8Lower)
    foldedVariants[1] = fvBase
    if fvBase.len >= MIN_FUZZY_LEN then
      hasFuzzyCandidate = true
    end
    local fAlt = utf8_lower.foldDiacriticsAlt(rawUtf8Lower)
    if fAlt ~= nil and fAlt ~= fBase then
      local fvAlt = makeVariant(fAlt, "≈ ", fAlt ~= rawUtf8Lower)
      foldedVariants[2] = fvAlt
      if fvAlt.len >= MIN_FUZZY_LEN then
        hasFuzzyCandidate = true
      end
    end
  end

  local queryLayoutIds = activeLayoutIds
  if autoScriptFallback then
    local detected = layouts.detectLayoutsFromQuery(rawUtf8Lower)
    if #detected > 0 then
      local merged = {}
      local seenLayout: { [string]: boolean } = {}
      for i = 1, #activeLayoutIds do
        local id = activeLayoutIds[i]
        seenLayout[id] = true
        table.insert(merged, id)
      end
      for i = 1, #detected do
        local id = detected[i]
        if not seenLayout[id] then
          seenLayout[id] = true
          table.insert(merged, id)
        end
      end
      queryLayoutIds = merged
    end
  end

  local rawLayoutStrings = layouts.swapVariants(rawUtf8Lower, queryLayoutIds)
  local layoutVariants: { VariantInfo } = {}
  local skipTranslit: { [string]: boolean } = { [rawUtf8Lower] = true }
  for i = 1, #rawLayoutStrings do
    local s = rawLayoutStrings[i]
    skipTranslit[s] = true
    local v = makeVariant(s, "⇄ ", true)
    layoutVariants[i] = v
    if v.len >= MIN_FUZZY_LEN then
      hasFuzzyCandidate = true
    end
  end

  local queryIncludeGreek = includeGreekLat
  if not queryIncludeGreek and autoScriptFallback and utf8_lower.hasGreek(rawUtf8Lower) then
    queryIncludeGreek = true
  end

  local translitVariants: { VariantInfo } = {}
  local queryTranslitHint = rawUtf8Lower
  if cfg.enableTranslit then
    local rawTranslit = translit.queryVariants(rawUtf8Lower, queryIncludeGreek, skipTranslit)
    for i = 1, #rawTranslit do
      local v = makeVariant(rawTranslit[i], "≈ ", true)
      translitVariants[i] = v
      if v.len >= MIN_FUZZY_LEN then
        hasFuzzyCandidate = true
      end
    end
    local toLat = translit.toLatin(rawUtf8Lower)
    if toLat ~= "" then
      queryTranslitHint = toLat
    end
  end

  local queryPhonetic = ""
  local queryPhonLen = 0
  local queryPhonNeedle = ""
  local queryPhonHint = ""
  if cfg.enableTranslit and cfg.enablePhonetic and rawCharLen >= 3 then
    queryPhonetic = translit.phoneticKey(rawUtf8Lower)
    queryPhonLen = #queryPhonetic
    if queryPhonLen >= 3 then
      queryPhonNeedle = "\0" .. queryPhonetic
      queryPhonHint = "≈ " .. queryTranslitHint
    end
  end
  local checkPhonetic = queryPhonLen >= 3

  -- Pre-filter custom aliases once before scanning entries.
  local matchedAliases: { AliasEntry } = {}
  if #compiledAliases > 0 then
    local aliasQueryCandidates = { rawUtf8Lower }
    for i = 1, #foldedVariants do
      local fv = foldedVariants[i]
      if fv.differsFromRaw then
        table.insert(aliasQueryCandidates, fv.text)
      end
    end
    for i = 1, #rawLayoutStrings do
      table.insert(aliasQueryCandidates, rawLayoutStrings[i])
    end

    for i = 1, #compiledAliases do
      local alias = compiledAliases[i]
      local akList = alias.keysLower
      local keyMatched = false
      for j = 1, #aliasQueryCandidates do
        local q = aliasQueryCandidates[j]
        for k = 1, #akList do
          if q == akList[k] then
            keyMatched = true
            break
          end
        end
        if keyMatched then
          break
        end
      end
      if keyMatched then
        table.insert(matchedAliases, alias)
      end
    end
  end
  local hasMatchedAliases = #matchedAliases > 0

  local numFolded = #foldedVariants
  local numLayout = #layoutVariants
  local numTranslit = #translitVariants
  local checkDiacritics = cfg.enableDiacritics and numFolded > 0
  local checkTranslit = cfg.enableTranslit and numTranslit > 0

  local results = {}
  entryById = {}
  local matchedIdx: { [number]: boolean } = {}
  local strongHits = 0
  local entryCount = #entries

  -- Pass 1: Fast exact/prefix/inword/phonetic pass with flat C-level blob prefilters.
  for i = 1, entryCount do
    if hasNowMs and (i % 32 == 0) and (noctalia.nowMs() - callbackStart) > QUERY_BUDGET_MS then
      break
    end

    local entry = entries[i]
    local prep = prepared[i]
    local bestScore: number? = nil
    local bestHint: string? = nil

    -- 0. Custom aliases always take precedence (even if native AppProvider matches)
    local isAlias = false
    if hasMatchedAliases then
      local aliasKey = matchAlias(entry, matchedAliases)
      if aliasKey ~= nil then
        bestScore = BASE_ALIAS
        bestHint = "★ " .. aliasKey
        isAlias = true
      end
    end

    if not isAlias then
      local nameBlob = prep.nameBlob
      local foldBlob = prep.foldBlob
      local genericLower = prep.genericLower
      local genericFolded = prep.genericFolded
      local hasGenericDiacritic = prep.hasGenericDiacritic

      -- 1. UTF-8 lowercase fallback
      if checkUtf8Case then
        if string.find(nameBlob, rawUtf8Lower, 1, true) ~= nil then
          local s = scoreNameFields(rawUtf8Lower, rawByteLen, entry, false, BASE_UTF8_CASE, BASE_UTF8_CASE - 250)
          if s ~= nil then
            -- Keep strictly below Noctalia's native AppProvider exact/prefix score (3000)
            local capped = math.min(s, 2995)
            if bestScore == nil or capped > bestScore then
              bestScore = capped
              bestHint = nil
            end
          end
        end
        if bestScore == nil and genericLower ~= "" and string.find(genericLower, rawUtf8Lower, 1, true) ~= nil then
          local gs = scoreGenericFields(rawUtf8Lower, rawByteLen, genericLower, entry.genericTokens)
          if gs ~= nil then
            bestScore = gs
            bestHint = nil
          end
        end
      end

      -- 2. Keyboard layout swap
      for j = 1, numLayout do
        bestScore, bestHint = tryVariantPass1(
          entry,
          prep,
          nameBlob,
          genericLower,
          entry.genericTokens,
          true,
          layoutVariants[j],
          false,
          BASE_LAYOUT_PREFIX,
          BASE_LAYOUT_INWORD,
          bestScore,
          bestHint
        )
      end

      -- 3. Diacritics folding
      if checkDiacritics then
        for j = 1, numFolded do
          local fv = foldedVariants[j]
          local blob: string? = if fv.differsFromRaw then (foldBlob or nameBlob) else foldBlob
          bestScore, bestHint = tryVariantPass1(
            entry,
            prep,
            blob,
            genericFolded,
            prep.genericFoldedTokens,
            hasGenericDiacritic or fv.differsFromRaw,
            fv,
            true,
            BASE_DIACRITIC_PREFIX,
            BASE_DIACRITIC_INWORD,
            bestScore,
            bestHint
          )
        end
      end

      -- 4. Transliteration
      if checkTranslit then
        for j = 1, numTranslit do
          bestScore, bestHint = tryVariantPass1(
            entry,
            prep,
            nameBlob,
            genericLower,
            entry.genericTokens,
            true,
            translitVariants[j],
            false,
            BASE_TRANSLIT_PREFIX,
            BASE_TRANSLIT_INWORD,
            bestScore,
            bestHint
          )
        end
      end

      -- 5. Phonetic word match
      if checkPhonetic then
        local phonBlob = prep.phonBlob
        if phonBlob ~= nil and string.find(phonBlob, queryPhonNeedle, 1, true) ~= nil then
          local pBonus, pMatched = matchPhoneticKeys(queryPhonetic, queryPhonLen, entry.phoneticKeys)
          if pMatched then
            local ps = BASE_PHONETIC + pBonus + BOOST_DISPLAY_NAME
            if bestScore == nil or ps > bestScore then
              bestScore = ps
              bestHint = queryPhonHint
            end
          else
            local aBonus, aMatched = matchPhoneticKeys(queryPhonetic, queryPhonLen, entry.altPhoneticKeys)
            if aMatched then
              local ps = BASE_PHONETIC + aBonus
              if bestScore == nil or ps > bestScore then
                bestScore = ps
                bestHint = queryPhonHint
              end
            end
          end
        end
      end

      if bestScore ~= nil then
        matchedIdx[i] = true
        -- Lazy deduplication: only probe AppProvider when Pass 1 actually matched.
        if nativeAppProviderMatches(rawAsciiLower, entry) then
          bestScore = nil
          bestHint = nil
        end
      end
    else
      matchedIdx[i] = true
    end

    if bestScore ~= nil then
      if bestScore >= BASE_TRANSLIT_PREFIX then
        strongHits += 1
      end
      pushResult(results, entry, bestScore, bestHint)
    end
  end

  -- Pass 2: Fuzzy fallback on displayName tokens only when Pass 1 did not fill strong hits.
  if
    hasFuzzyCandidate
    and strongHits < cfg.maxResults
    and (not hasNowMs or (noctalia.nowMs() - callbackStart) < FUZZY_BUDGET_MS)
  then
    for i = 1, entryCount do
      if not matchedIdx[i] then
        if hasNowMs and (i % 16 == 0) and (noctalia.nowMs() - callbackStart) >= FUZZY_BUDGET_MS then
          break
        end

        local entry = entries[i]
        local dLower = entry.displayNameLower or ""
        local dFolded = entry.displayNameFolded or dLower
        local bestScore: number? = nil
        local bestHint: string? = nil

        -- 1. UTF-8 lowercase fuzzy
        if checkUtf8Case and rawCharLen >= MIN_FUZZY_LEN and dLower ~= "" then
          local p1 = string.find(dLower, rawFirstChar, 1, true)
          if p1 ~= nil and string.find(dLower, rawLastChar, p1 + #rawFirstChar, true) ~= nil then
            local bonus = fuzzyScoreTokens(rawUtf8Lower, rawCharLen, rawFirstChar, entry.displayNameTokens)
            if bonus ~= nil then
              local s = math.min((BASE_UTF8_CASE - 250) + bonus + BOOST_DISPLAY_NAME, 2995)
              if bestScore == nil or s > bestScore then
                bestScore = s
                bestHint = nil
              end
            end
          end
        end

        -- 2. Layout variants fuzzy
        if dLower ~= "" then
          for j = 1, numLayout do
            local v = layoutVariants[j]
            if v.len >= MIN_FUZZY_LEN then
              bestScore, bestHint = tryVariantPass2(
                dLower,
                entry.displayNameTokens,
                v,
                BASE_LAYOUT_INWORD,
                bestScore,
                bestHint
              )
            end
          end
        end

        -- 3. Diacritics variants fuzzy
        if checkDiacritics and dFolded ~= "" then
          local prep = prepared[i]
          local entryHasDiacritic = dFolded ~= dLower
          for j = 1, numFolded do
            local fv = foldedVariants[j]
            if fv.len >= MIN_FUZZY_LEN and (entryHasDiacritic or (prep ~= nil and prep.altFoldedName ~= nil) or fv.differsFromRaw) then
              bestScore, bestHint = tryVariantPass2(
                dFolded,
                entry.displayNameFoldedTokens,
                fv,
                BASE_DIACRITIC_INWORD,
                bestScore,
                bestHint
              )
              if prep ~= nil and prep.altFoldedName ~= nil then
                bestScore, bestHint = tryVariantPass2(
                  prep.altFoldedName,
                  prep.altFoldedTokens,
                  fv,
                  BASE_DIACRITIC_INWORD,
                  bestScore,
                  bestHint
                )
              end
            end
          end
        end

        -- 4. Transliteration variants fuzzy
        if checkTranslit and dLower ~= "" then
          for j = 1, numTranslit do
            local v = translitVariants[j]
            if v.len >= MIN_FUZZY_LEN then
              bestScore, bestHint = tryVariantPass2(
                dLower,
                entry.displayNameTokens,
                v,
                BASE_TRANSLIT_INWORD,
                bestScore,
                bestHint
              )
            end
          end
        end

        if bestScore ~= nil and not nativeAppProviderMatches(rawAsciiLower, entry) then
          pushResult(results, entry, bestScore, bestHint)
        end
      end
    end
  end

  table.sort(results, function(a, b)
    if a.score ~= b.score then
      return a.score > b.score
    end
    return a.title < b.title
  end)

  if #results > cfg.maxResults then
    local capped = {}
    for i = 1, cfg.maxResults do
      capped[i] = results[i]
    end
    results = capped
  end

  launcher.setResults(text, results)

  if not hasNowMs or (noctalia.nowMs() - callbackStart) < QUERY_BUDGET_MS then
    indexer.maybeRefresh(activeLocales, activeDisplayLocales, false)
  end
end

function onQuery(text)
  runQuery(text or "")
end

function onConfigChanged()
  local localesChanged = loadConfig()
  if localesChanged then
    indexer.startScan(activeLocales, activeDisplayLocales, false)
  end
  if lastQuery ~= nil and lastQuery ~= "" then
    runQuery(lastQuery)
  end
end

function onActivate(id)
  local entry = entryById[id]
  if entry == nil then
    for _, e in ipairs(indexer.getEntries()) do
      if e.id == id then
        entry = e
        break
      end
    end
  end
  if entry == nil then
    noctalia.log("layout-search: unknown entry id " .. tostring(id))
    return
  end

  if cfg.trackFrecency then
    usageMap[id] = (usageMap[id] or 0) + 1
    saveUsage()
  end

  if entry.terminal then
    local cleanExec = exec_util.buildTerminalCommand(entry.exec, entry.displayName, entry.path)
    if cleanExec ~= "" then
      noctalia.runInTerminal(cleanExec)
    end
    indexer.flushCache()
    return
  end

  if hasGio and entry.path ~= nil and entry.path ~= "" then
    if noctalia.runAsync({ "gio", "launch", entry.path }) then
      indexer.flushCache()
      return
    end
  end

  local argv = exec_util.buildArgv(entry.exec, entry.displayName, entry.path)
  if #argv > 0 then
    noctalia.runAsync(argv)
  end
  indexer.flushCache()
end

-- Initialize config, usage history, and start cached/background index scan on load
loadConfig()
loadUsage()
indexer.startScan(activeLocales, activeDisplayLocales, false)
