--!nonstrict
-- Noctalia launcher provider: cross-layout, transliteration, diacritic folding,
-- phonetic, custom-alias, and UTF-8 case-insensitive fallback search for .desktop apps.

local utf8_lower = require("./lib/utf8_lower.luau")
local layouts = require("./lib/layouts.luau")
local translit = require("./lib/translit.luau")
local desktop_index = require("./lib/desktop_index.luau")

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
local GENERIC_PHONETIC_BASE = 130

-- Strict single-token fuzzy threshold to eliminate scattered cross-word noise
local MIN_FUZZY_LEN = 3
local MIN_FUZZY_SCORE = 0.0
local MIN_FUZZY_DENSITY = 0.45

-- Soft wall-clock budget guard for very large app lists (300+ entries).
local hasClock = type(os) == "table" and type(os.clock) == "function"
local QUERY_BUDGET_SECONDS = 0.014
local FUZZY_BUDGET_SECONDS = 0.008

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
local activeSysFull = "en"
local activeSysLang = "en"
local activeLocalesKey = ""
local includeGreekLat = false
local compiledAliases: { AliasEntry } = {}

local function trim(s: string): string
  local len = #s
  if len == 0 then
    return ""
  end
  local i = 1
  while i <= len do
    local b = string.byte(s, i)
    if b == 32 or b == 9 or b == 13 or b == 10 then
      i += 1
    else
      break
    end
  end
  if i > len then
    return ""
  end
  local j = len
  while j >= i do
    local b = string.byte(s, j)
    if b == 32 or b == 9 or b == 13 or b == 10 then
      j -= 1
    else
      break
    end
  end
  if i == 1 and j == len then
    return s
  end
  return string.sub(s, i, j)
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
        for _, swapped in ipairs(layouts.swapVariants(kl, activeLayoutIds)) do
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
  activeLocales, activeSysFull, activeSysLang = layouts.getActiveLocales(activeLayoutIds)
  activeLocalesKey = table.concat(activeLocales, ",")

  compileAliases(cfg.aliases)
  return prevLocalesKey ~= "" and prevLocalesKey ~= activeLocalesKey
end

-- Decode Desktop Entry string escapes (\s, \n, \t, \r, \\)
local function decodeDesktopExec(exec: string): string
  return (string.gsub(exec, "\\(.)", function(ch)
    if ch == "s" then return " " end
    if ch == "n" then return "\n" end
    if ch == "t" then return "\t" end
    if ch == "r" then return "\r" end
    return ch
  end))
end

-- Strip desktop field codes (%f %F %u %U %d %D %n %N %i %c %k) and Flatpak @@u ... @@ markers
local function stripFieldCodes(exec: string): string
  local s = string.gsub(exec, "%%([fFuUdDnNick%%])", function(ch)
    if ch == "%" then return "%" end
    return ""
  end)
  s = string.gsub(s, "@@u%s*@@", "")
  s = string.gsub(s, "%s+", " ")
  return trim(s)
end

-- Minimal shell-like argv splitter for Exec= fallback when gio is unavailable
local function splitExecWords(cmd: string): { string }
  local args = {}
  local cur = {}
  local inSingle = false
  local inDouble = false
  local len = #cmd
  local i = 1
  while i <= len do
    local ch = string.sub(cmd, i, i)
    if ch == "\\" and inDouble and i < len then
      local nextCh = string.sub(cmd, i + 1, i + 1)
      if nextCh == '"' or nextCh == "`" or nextCh == "$" or nextCh == "\\" then
        table.insert(cur, nextCh)
        i += 2
        continue
      end
    end
    if ch == "'" and not inDouble then
      inSingle = not inSingle
    elseif ch == '"' and not inSingle then
      inDouble = not inDouble
    elseif ch == " " and not inSingle and not inDouble then
      if #cur > 0 then
        table.insert(args, table.concat(cur))
        cur = {}
      end
    else
      table.insert(cur, ch)
    end
    i += 1
  end
  if #cur > 0 then
    table.insert(args, table.concat(cur))
  end
  return args
end

-- Extract the first UTF-8 codepoint (1..4 bytes) for accurate prefiltering.
local function firstUtf8Char(s: string): string
  if s == "" then
    return ""
  end
  local b = string.byte(s, 1)
  if b < 0x80 then
    return string.sub(s, 1, 1)
  elseif b < 0xE0 then
    return string.sub(s, 1, 2)
  elseif b < 0xF0 then
    return string.sub(s, 1, 3)
  end
  return string.sub(s, 1, 4)
end

-- Returns true if Noctalia's built-in AppProvider (ASCII lowercase + fzy) already matches.
local function nativeAppProviderMatches(rawAsciiLower: string, entry): boolean
  local patLen = #rawAsciiLower
  if patLen == 0 then
    return false
  end
  -- Both rawAsciiLower and nativeFields are ASCII-lowercased only (non-ASCII case preserved),
  -- matching AppProvider's byte-level fzy comparison.
  local firstChar = firstUtf8Char(rawAsciiLower)
  if entry.nativeFields ~= nil then
    for _, field in ipairs(entry.nativeFields) do
      if #field >= patLen and string.find(field, firstChar, 1, true) ~= nil then
        if noctalia.fuzzyScore(rawAsciiLower, field) ~= nil then
          return true
        end
      end
    end
  end
  local idLower = entry.idLower
  if #idLower >= patLen and string.find(idLower, firstChar, 1, true) ~= nil then
    if noctalia.fuzzyScore(rawAsciiLower, idLower) ~= nil then
      return true
    end
  end
  local execLower = entry.execLower
  if #execLower >= patLen and string.find(execLower, firstChar, 1, true) ~= nil then
    if noctalia.fuzzyScore(rawAsciiLower, execLower) ~= nil then
      return true
    end
  end
  return false
end

-- Checks if a custom alias matches the query and targets this entry.
-- Returns the matched raw alias key or nil.
local function matchAlias(
  entry,
  queryCandidates: { string }
): string?
  if #compiledAliases == 0 then
    return nil
  end
  for _, alias in ipairs(compiledAliases) do
    local keyMatched = false
    for _, q in ipairs(queryCandidates) do
      for _, ak in ipairs(alias.keysLower) do
        if q == ak then
          keyMatched = true
          break
        end
      end
      if keyMatched then
        break
      end
    end
    if keyMatched then
      local tgt = alias.targetLower
      local tgtFold = alias.targetFolded
      if entry.idLower == tgt then
        return alias.rawKey
      end
      if entry.displayNameLower == tgt or entry.displayNameFolded == tgtFold then
        return alias.rawKey
      end
      if string.sub(entry.displayNameLower, 1, #tgt) == tgt then
        return alias.rawKey
      end
      for _, nm in ipairs(entry.namesLower or {}) do
        if nm == tgt or string.sub(nm, 1, #tgt) == tgt then
          return alias.rawKey
        end
      end
    end
  end
  return nil
end

-- Matches pattern strictly against a full name or individual words (never jumping across spaces).
-- Returns (kind: "prefix" | "word_prefix" | "inword" | nil, bonus: number).
local function matchNameAndTokens(
  pattern: string,
  patCharLen: number,
  fullName: string,
  tokens: { string },
  allowFuzzy: boolean?
): (string?, number)
  if pattern == "" then
    return nil, 0
  end

  local patByteLen = #pattern
  if fullName ~= "" and string.sub(fullName, 1, patByteLen) == pattern then
    local exactBonus = if fullName == pattern then 20 else 0
    return "prefix", BOOST_FULL_PREFIX + exactBonus
  end

  local useFuzzy = (allowFuzzy ~= false) and patCharLen >= MIN_FUZZY_LEN
  local firstChar = if useFuzzy then firstUtf8Char(pattern) else ""
  local bestKind: string? = nil
  local bestBonus = 0

  for _, tok in ipairs(tokens) do
    local tokByteLen = #tok
    if tokByteLen >= patByteLen then
      if string.sub(tok, 1, patByteLen) == pattern then
        local bonus = BOOST_WORD_PREFIX + (if tok == pattern then 15 else 0)
        if bestKind ~= "word_prefix" or bonus > bestBonus then
          bestKind = "word_prefix"
          bestBonus = bonus
        end
      elseif bestKind ~= "word_prefix" then
        if string.find(tok, pattern, 1, true) ~= nil then
          local density = math.min(patByteLen / math.max(tokByteLen, 1), 1.0)
          local bonus = math.floor(density * 12)
          if bestKind ~= "inword" or bonus > bestBonus then
            bestKind = "inword"
            bestBonus = bonus
          end
        elseif useFuzzy and bestKind == nil and string.find(tok, firstChar, 1, true) ~= nil then
          local s = noctalia.fuzzyScore(pattern, tok)
          if s ~= nil and s >= MIN_FUZZY_SCORE then
            local density = patCharLen / math.max(utf8_lower.len(tok), 1)
            if density >= MIN_FUZZY_DENSITY or s >= 1.5 then
              local bonus = math.max(0, math.min(math.floor(s * 2), 10))
              if bestKind == nil or bonus > bestBonus then
                bestKind = "inword"
                bestBonus = bonus
              end
            end
          end
        end
      end
    end
  end

  return bestKind, bestBonus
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
  patCharLen: number,
  entry,
  useFolded: boolean,
  prefixBase: number,
  inwordBase: number,
  allowFuzzy: boolean?
): number?
  local best: number? = nil

  local dName = if useFolded then entry.displayNameFolded else entry.displayNameLower
  local dToks = if useFolded then entry.displayNameFoldedTokens else entry.displayNameTokens
  local k1, b1 = matchNameAndTokens(pattern, patCharLen, dName or "", dToks or {}, allowFuzzy)
  local s1 = scoreWithBase(k1, b1, prefixBase, inwordBase, true)
  if s1 ~= nil then
    best = s1
  end

  local altNames = if useFolded then entry.namesFolded else entry.namesLower
  local altToks = if useFolded then entry.namesFoldedTokens else entry.namesTokens
  if altNames ~= nil then
    for _, nm in ipairs(altNames) do
      if string.sub(nm, 1, #pattern) == pattern then
        local exactBonus = if nm == pattern then 20 else 0
        local s = prefixBase + BOOST_FULL_PREFIX + exactBonus
        if best == nil or s > best then
          best = s
        end
        break
      end
    end
  end
  if altToks ~= nil and #altToks > 0 then
    local k2, b2 = matchNameAndTokens(pattern, patCharLen, "", altToks, false)
    local s2 = scoreWithBase(k2, b2, prefixBase, inwordBase, false)
    if s2 ~= nil and (best == nil or s2 > best) then
      best = s2
    end
  end

  return best
end

local function scoreGenericFields(
  pattern: string,
  patCharLen: number,
  entry,
  useFolded: boolean
): number?
  local gName = if useFolded then entry.genericFolded else entry.genericLower
  if gName == nil or gName == "" then
    return nil
  end
  local kind, bonus = matchNameAndTokens(pattern, patCharLen, gName, entry.genericTokens or {}, false)
  if kind == "prefix" then
    return math.min(500, GENERIC_PREFIX_BASE + bonus)
  elseif kind == "word_prefix" then
    return math.min(400, GENERIC_WORD_PREFIX_BASE + bonus)
  elseif kind == "inword" then
    return math.min(280, GENERIC_INWORD_BASE + bonus)
  end
  return nil
end

local function matchPhoneticKeys(queryPhonetic: string, keys: { string }?): (number, boolean)
  if keys == nil then
    return 0, false
  end
  local qlen = #queryPhonetic
  local best = 0
  local matched = false
  for _, key in ipairs(keys) do
    if key == queryPhonetic then
      return 30, true
    elseif #key > qlen and string.sub(key, 1, qlen) == queryPhonetic then
      if 10 > best then
        best = 10
        matched = true
      end
    end
  end
  return best, matched
end

local function matchEntry(
  entry,
  rawUtf8Lower: string,
  rawCharLen: number,
  rawHasUtf8: boolean,
  foldedVariants: { { text: string, len: number } },
  layoutVariants: { { text: string, len: number } },
  translitVariants: { { text: string, len: number } },
  queryPhonetic: string,
  phoneticHintText: string,
  allowFuzzy: boolean?
): (number?, string?)
  local bestScore: number? = nil
  local bestHint: string? = nil

  local function consider(score: number?, hint: string?)
    if score ~= nil and (bestScore == nil or score > bestScore) then
      bestScore = score
      bestHint = hint
    end
  end

  -- 1. UTF-8 lowercase fallback (fixes non-ASCII case missed by AppProvider's ASCII toLower)
  if cfg.enableUtf8Case and rawHasUtf8 then
    local s = scoreNameFields(rawUtf8Lower, rawCharLen, entry, false, BASE_UTF8_CASE, BASE_UTF8_CASE - 250, allowFuzzy)
    if s ~= nil then
      -- Keep strictly below Noctalia's native AppProvider exact/prefix score (3000)
      consider(math.min(s, 2995), nil)
    elseif bestScore == nil then
      consider(scoreGenericFields(rawUtf8Lower, rawCharLen, entry, false), nil)
    end
  end

  -- 2. Keyboard layout swap (bidirectional against US QWERTY)
  for _, v in ipairs(layoutVariants) do
    local s = scoreNameFields(v.text, v.len, entry, false, BASE_LAYOUT_PREFIX, BASE_LAYOUT_INWORD, allowFuzzy)
    if s ~= nil then
      consider(s, "⇄ " .. v.text)
    elseif bestScore == nil then
      consider(scoreGenericFields(v.text, v.len, entry, false), "⇄ " .. v.text)
    end
  end

  -- 3. Diacritics folding (e.g. uber -> Über, cafe -> Café, muenchen -> München)
  if cfg.enableDiacritics then
    local entryHasDiacritic = (entry.displayNameFolded ~= entry.displayNameLower)
    for _, fv in ipairs(foldedVariants) do
      if entryHasDiacritic or fv.text ~= rawUtf8Lower then
        local s = scoreNameFields(fv.text, fv.len, entry, true, BASE_DIACRITIC_PREFIX, BASE_DIACRITIC_INWORD, allowFuzzy)
        if s ~= nil then
          consider(s, "≈ " .. fv.text)
        elseif bestScore == nil and (entry.genericFolded ~= entry.genericLower or fv.text ~= rawUtf8Lower) then
          consider(scoreGenericFields(fv.text, fv.len, entry, true), "≈ " .. fv.text)
        end
      end
    end
  end

  -- 4. Transliteration (Cyrillic RU/UK/BE <-> Latin, Greek <-> Latin)
  if cfg.enableTranslit then
    for _, v in ipairs(translitVariants) do
      local s = scoreNameFields(v.text, v.len, entry, false, BASE_TRANSLIT_PREFIX, BASE_TRANSLIT_INWORD, allowFuzzy)
      if s ~= nil then
        consider(s, "≈ " .. v.text)
      elseif bestScore == nil then
        consider(scoreGenericFields(v.text, v.len, entry, false), "≈ " .. v.text)
      end
    end
  end

  -- 5. Phonetic word match (strictly requires query len >= 3 and phonetic key len >= 3)
  if cfg.enableTranslit and cfg.enablePhonetic and rawCharLen >= 3 and #queryPhonetic >= 3 then
    local pBonus, pMatched = matchPhoneticKeys(queryPhonetic, entry.phoneticKeys)
    if pMatched then
      consider(BASE_PHONETIC + pBonus + BOOST_DISPLAY_NAME, "≈ " .. phoneticHintText)
    else
      local aBonus, aMatched = matchPhoneticKeys(queryPhonetic, entry.altPhoneticKeys)
      if aMatched then
        consider(BASE_PHONETIC + aBonus, "≈ " .. phoneticHintText)
      end
    end
  end

  return bestScore, bestHint
end

local runQuery: (string) -> ()

local indexer = desktop_index.new(function(_entries)
  if lastQuery ~= nil and lastQuery ~= "" then
    runQuery(lastQuery)
    return true
  end
  return false
end)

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

runQuery = function(text: string)
  local callbackStart = if hasClock then os.clock() else 0
  lastQuery = text
  local entries = indexer.getEntries()
  local trimmed = trim(text)
  if trimmed == "" then
    if #entries > 0 then
      -- Flush deferred cache write on empty query where no matching runs.
      if not indexer.flushCache() then
        -- Run full directory signature check on empty query where no matching runs.
        indexer.maybeRefresh(activeLocales, activeSysFull, activeSysLang, true)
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
    launcher.setResults(text, {})
    return
  end

  if #entries == 0 then
    indexer.startScan(activeLocales, activeSysFull, activeSysLang, false)
    launcher.setResults(text, {})
    return
  end

  local rawAsciiLower = string.lower(trimmed)
  local rawUtf8Lower = utf8_lower.lower(trimmed)
  local rawHasUtf8 = (rawUtf8Lower ~= rawAsciiLower) or utf8_lower.hasNonAscii(rawUtf8Lower)

  local foldedVariants = {}
  if cfg.enableDiacritics then
    local fBase = utf8_lower.foldDiacritics(rawUtf8Lower)
    table.insert(foldedVariants, { text = fBase, len = utf8_lower.len(fBase) })
    local fAlt = utf8_lower.foldDiacriticsAlt(rawUtf8Lower)
    if fAlt ~= nil and fAlt ~= fBase then
      table.insert(foldedVariants, { text = fAlt, len = utf8_lower.len(fAlt) })
    end
  end

  local queryLayoutIds = activeLayoutIds
  if autoScriptFallback then
    local detected = layouts.detectLayoutsFromQuery(rawUtf8Lower)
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
      queryLayoutIds = merged
    end
  end

  local rawLayoutStrings = layouts.swapVariants(rawUtf8Lower, queryLayoutIds)
  local layoutVariants = {}
  local skipTranslit: { [string]: boolean } = { [rawUtf8Lower] = true }
  for _, v in ipairs(rawLayoutStrings) do
    skipTranslit[v] = true
    table.insert(layoutVariants, { text = v, len = utf8_lower.len(v) })
  end

  local queryIncludeGreek = includeGreekLat
  if not queryIncludeGreek and autoScriptFallback and utf8_lower.hasGreek(rawUtf8Lower) then
    queryIncludeGreek = true
  end

  local translitVariants = {}
  local queryTranslitHint = rawUtf8Lower
  if cfg.enableTranslit then
    local rawTranslit = translit.queryVariants(rawUtf8Lower, queryIncludeGreek, skipTranslit)
    for _, v in ipairs(rawTranslit) do
      table.insert(translitVariants, { text = v, len = utf8_lower.len(v) })
    end
    local toLat = translit.toLatin(rawUtf8Lower)
    if toLat ~= "" then
      queryTranslitHint = toLat
    end
  end

  local queryPhonetic = ""
  if cfg.enableTranslit and cfg.enablePhonetic and rawCharLen >= 3 then
    queryPhonetic = translit.phoneticKey(rawUtf8Lower)
  end

  -- Candidates used to match custom alias keys (lower, diacritic-folded, layout-swapped)
  local aliasQueryCandidates = { rawUtf8Lower }
  for _, fv in ipairs(foldedVariants) do
    if fv.text ~= rawUtf8Lower then
      table.insert(aliasQueryCandidates, fv.text)
    end
  end
  for _, v in ipairs(rawLayoutStrings) do
    table.insert(aliasQueryCandidates, v)
  end

  local results = {}
  entryById = {}
  local strongHits = 0
  local fuzzyEnabled = true

  for idx, entry in ipairs(entries) do
    if hasClock and (idx % 16 == 0) then
      local elapsed = os.clock() - callbackStart
      if elapsed > QUERY_BUDGET_SECONDS then
        break
      elseif elapsed > FUZZY_BUDGET_SECONDS then
        fuzzyEnabled = false
      end
    end
    local score: number? = nil
    local hint: string? = nil
    local allowFuzzy = fuzzyEnabled and strongHits < cfg.maxResults

    -- 0. Custom aliases always take precedence (even if native AppProvider matches)
    local aliasKey = matchAlias(entry, aliasQueryCandidates)
    if aliasKey ~= nil then
      score = BASE_ALIAS
      hint = "★ " .. aliasKey
    else
      score, hint = matchEntry(
        entry,
        rawUtf8Lower,
        rawCharLen,
        rawHasUtf8,
        foldedVariants,
        layoutVariants,
        translitVariants,
        queryPhonetic,
        queryTranslitHint,
        allowFuzzy
      )
      -- Lazy deduplication: only probe AppProvider when matchEntry actually matched.
      if score ~= nil and nativeAppProviderMatches(rawAsciiLower, entry) then
        score = nil
        hint = nil
      end
    end

    if score ~= nil then
      if score >= BASE_TRANSLIT_PREFIX then
        strongHits += 1
      end
      entryById[entry.id] = entry
      local title = if entry.displayName ~= nil and entry.displayName ~= "" then entry.displayName else entry.id
      local generic = entry.displayGenericName or ""
      table.insert(results, {
        id = entry.id,
        title = title,
        subtitle = formatSubtitle(hint, generic),
        icon = if entry.icon ~= "" then entry.icon else nil,
        score = score + frecencyBonus(entry.id),
      })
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

  if not hasClock or (os.clock() - callbackStart) < QUERY_BUDGET_SECONDS then
    indexer.maybeRefresh(activeLocales, activeSysFull, activeSysLang, false)
  end
end

function onQuery(text)
  runQuery(text or "")
end

function onConfigChanged()
  local localesChanged = loadConfig()
  if localesChanged then
    indexer.startScan(activeLocales, activeSysFull, activeSysLang, false)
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

  local decodedExec = decodeDesktopExec(entry.exec)
  local cleanExec = stripFieldCodes(decodedExec)

  if entry.terminal then
    if cleanExec ~= "" then
      noctalia.runInTerminal(cleanExec)
    end
    return
  end

  if hasGio and entry.path ~= "" then
    if noctalia.runAsync({ "gio", "launch", entry.path }) then
      return
    end
  end

  if cleanExec ~= "" then
    local argv = splitExecWords(cleanExec)
    if #argv > 0 then
      noctalia.runAsync(argv)
    end
  end
end

-- Initialize config, usage history, and start cached/background index scan on load
loadConfig()
loadUsage()
indexer.startScan(activeLocales, activeSysFull, activeSysLang, false)
