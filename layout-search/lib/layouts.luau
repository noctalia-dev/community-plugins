--!strict
-- Bidirectional keyboard layout translation maps (native <-> US QWERTY).
-- Supports RU, UK, BE, DE (QWERTZ), FR (AZERTY), EL, HE, AR, Dvorak, and Colemak.

local utf8_lower = require("./utf8_lower.luau")

local M = {}

export type LayoutDef = {
  id: string,
  locale: string?,
  toLat: { [string]: string },
  toNative: { [string]: string },
  toLatDigraphs: { { string } }?,
}

local function buildReverse(map: { [string]: string }, overrides: { [string]: string }?): { [string]: string }
  local rev: { [string]: string } = {}
  for k, v in pairs(map) do
    if #v > 0 and rev[v] == nil then
      rev[v] = k
    end
  end
  if overrides ~= nil then
    for k, v in pairs(overrides) do
      rev[k] = v
    end
  end
  return rev
end

-- Russian ЙЦУКЕН -> US QWERTY
local RU_TO_EN: { [string]: string } = {
  ["й"] = "q", ["ц"] = "w", ["у"] = "e", ["к"] = "r", ["е"] = "t", ["н"] = "y",
  ["г"] = "u", ["ш"] = "i", ["щ"] = "o", ["з"] = "p", ["х"] = "[", ["ъ"] = "]",
  ["ф"] = "a", ["ы"] = "s", ["в"] = "d", ["а"] = "f", ["п"] = "g", ["р"] = "h",
  ["о"] = "j", ["л"] = "k", ["д"] = "l", ["ж"] = ";", ["э"] = "'",
  ["я"] = "z", ["ч"] = "x", ["с"] = "c", ["м"] = "v", ["и"] = "b", ["т"] = "n",
  ["ь"] = "m", ["б"] = ",", ["ю"] = ".", ["."] = "/", ["ё"] = "`",
}
local EN_TO_RU = buildReverse(RU_TO_EN, {
  ["/"] = ".", ["`"] = "ё", ["["] = "х", ["]"] = "ъ",
  [";"] = "ж", ["'"] = "э", [","] = "б", ["."] = "ю",
})

-- Ukrainian ЙЦУКЕН -> US QWERTY
local UK_TO_EN: { [string]: string } = {
  ["й"] = "q", ["ц"] = "w", ["у"] = "e", ["к"] = "r", ["е"] = "t", ["н"] = "y",
  ["г"] = "u", ["ш"] = "i", ["щ"] = "o", ["з"] = "p", ["х"] = "[", ["ї"] = "]",
  ["ф"] = "a", ["і"] = "s", ["в"] = "d", ["а"] = "f", ["п"] = "g", ["р"] = "h",
  ["о"] = "j", ["л"] = "k", ["д"] = "l", ["ж"] = ";", ["є"] = "'",
  ["я"] = "z", ["ч"] = "x", ["с"] = "c", ["м"] = "v", ["и"] = "b", ["т"] = "n",
  ["ь"] = "m", ["б"] = ",", ["ю"] = ".", ["."] = "/", ["'"] = "`", ["ґ"] = "\\",
}
local EN_TO_UK = buildReverse(UK_TO_EN, {
  ["/"] = ".", ["`"] = "'", ["["] = "х", ["]"] = "ї",
  [";"] = "ж", ["'"] = "є", [","] = "б", ["."] = "ю", ["\\"] = "ґ",
})

-- Belarusian ЙЦУКЕН -> US QWERTY
local BE_TO_EN: { [string]: string } = {
  ["й"] = "q", ["ц"] = "w", ["у"] = "e", ["к"] = "r", ["е"] = "t", ["н"] = "y",
  ["г"] = "u", ["ш"] = "i", ["ў"] = "o", ["з"] = "p", ["х"] = "[", ["'"] = "]",
  ["ф"] = "a", ["ы"] = "s", ["в"] = "d", ["а"] = "f", ["п"] = "g", ["р"] = "h",
  ["о"] = "j", ["л"] = "k", ["д"] = "l", ["ж"] = ";", ["э"] = "'",
  ["я"] = "z", ["ч"] = "x", ["с"] = "c", ["м"] = "v", ["і"] = "b", ["т"] = "n",
  ["ь"] = "m", ["б"] = ",", ["ю"] = ".", ["."] = "/", ["ё"] = "`",
}
local EN_TO_BE = buildReverse(BE_TO_EN, {
  ["/"] = ".", ["`"] = "ё", ["["] = "х", ["]"] = "'",
  [";"] = "ж", ["'"] = "э", [","] = "б", ["."] = "ю",
})

-- German QWERTZ -> US QWERTY
local DE_TO_EN: { [string]: string } = {
  ["z"] = "y", ["y"] = "z",
  ["ü"] = "[", ["ö"] = ";", ["ä"] = "'",
  ["ß"] = "-", ["-"] = "/",
}
local EN_TO_DE = buildReverse(DE_TO_EN, {
  ["z"] = "y", ["y"] = "z",
  ["["] = "ü", [";"] = "ö", ["'"] = "ä",
  ["-"] = "ß", ["/"] = "-",
})

-- French AZERTY -> US QWERTY
local FR_TO_EN: { [string]: string } = {
  ["a"] = "q", ["z"] = "w", ["q"] = "a", ["w"] = "z",
  ["m"] = ";", [","] = "m", [";"] = ",", [":"] = ".", ["!"] = "/",
}
local EN_TO_FR = buildReverse(FR_TO_EN)

-- Greek (standard QWERTY) -> US QWERTY (includes accented vowels; keeps final sigma ς -> w)
local EL_TO_EN: { [string]: string } = {
  [";"] = "q", ["ς"] = "w", ["ε"] = "e", ["έ"] = "e", ["ρ"] = "r", ["τ"] = "t",
  ["υ"] = "y", ["ύ"] = "y", ["ϋ"] = "y", ["ΰ"] = "y", ["θ"] = "u",
  ["ι"] = "i", ["ί"] = "i", ["ϊ"] = "i", ["ΐ"] = "i", ["ο"] = "o", ["ό"] = "o", ["π"] = "p",
  ["α"] = "a", ["ά"] = "a", ["σ"] = "s", ["δ"] = "d", ["φ"] = "f", ["γ"] = "g", ["η"] = "h", ["ή"] = "h",
  ["ξ"] = "j", ["κ"] = "k", ["λ"] = "l",
  ["ζ"] = "z", ["χ"] = "x", ["ψ"] = "c", ["ω"] = "v", ["ώ"] = "v", ["β"] = "b", ["ν"] = "n", ["μ"] = "m",
}
local EN_TO_EL = buildReverse(EL_TO_EN, {
  ["w"] = "ς", ["e"] = "ε", ["y"] = "υ", ["i"] = "ι", ["o"] = "ο",
  ["a"] = "α", ["h"] = "η", ["v"] = "ω",
})

-- Hebrew (SI-1452) -> US QWERTY
local HE_TO_EN: { [string]: string } = {
  ["/"] = "q", ["'"] = "w", ["ק"] = "e", ["ר"] = "r", ["א"] = "t", ["ט"] = "y",
  ["ו"] = "u", ["ן"] = "i", ["ם"] = "o", ["פ"] = "p",
  ["ש"] = "a", ["ד"] = "s", ["ג"] = "d", ["כ"] = "f", ["ע"] = "g", ["י"] = "h",
  ["ח"] = "j", ["ל"] = "k", ["ך"] = "l", ["ף"] = ";", [","] = "'",
  ["ז"] = "z", ["ס"] = "x", ["ב"] = "c", ["ה"] = "v", ["נ"] = "b", ["מ"] = "n",
  ["צ"] = "m", ["ת"] = ",", ["ץ"] = ".", ["."] = "/",
}
local EN_TO_HE = buildReverse(HE_TO_EN, {
  ["q"] = "/", ["w"] = "'", ["'"] = ",", [","] = "ת", ["."] = "ץ", ["/"] = ".",
})

-- Arabic (101) -> US QWERTY (note: "لا" ligature on US 'b')
local AR_TO_EN: { [string]: string } = {
  ["ض"] = "q", ["ص"] = "w", ["ث"] = "e", ["ق"] = "r", ["ف"] = "t", ["غ"] = "y",
  ["ع"] = "u", ["ه"] = "i", ["خ"] = "o", ["ح"] = "p", ["ج"] = "[", ["د"] = "]",
  ["ش"] = "a", ["س"] = "s", ["ي"] = "d", ["ب"] = "f", ["ل"] = "g", ["ا"] = "h",
  ["ت"] = "j", ["ن"] = "k", ["م"] = "l", ["ك"] = ";", ["ط"] = "'",
  ["ئ"] = "z", ["ء"] = "x", ["ؤ"] = "c", ["ر"] = "v", ["ى"] = "n", ["ة"] = "m",
  ["و"] = ",", ["ز"] = ".", ["ظ"] = "/",
}
local EN_TO_AR = buildReverse(AR_TO_EN, { ["b"] = "لا" })
local AR_DIGRAPHS: { { string } } = { { "لا", "b" } }

-- US Dvorak -> US QWERTY
local DVORAK_TO_EN: { [string]: string } = {
  ["["] = "-", ["]"] = "=",
  ["'"] = "q", [","] = "w", ["."] = "e", ["p"] = "r", ["y"] = "t", ["f"] = "y",
  ["g"] = "u", ["c"] = "i", ["r"] = "o", ["l"] = "p", ["/"] = "[", ["="] = "]",
  ["o"] = "s", ["e"] = "d", ["u"] = "f", ["i"] = "g", ["d"] = "h", ["h"] = "j",
  ["t"] = "k", ["n"] = "l", ["s"] = ";", ["-"] = "'",
  [";"] = "z", ["q"] = "x", ["j"] = "c", ["k"] = "v", ["x"] = "b", ["b"] = "n",
  ["w"] = ",", ["v"] = ".", ["z"] = "/",
}
local EN_TO_DVORAK = buildReverse(DVORAK_TO_EN)

-- Colemak -> US QWERTY
local COLEMAK_TO_EN: { [string]: string } = {
  ["f"] = "e", ["p"] = "r", ["g"] = "t", ["j"] = "y", ["l"] = "u", ["u"] = "i",
  ["y"] = "o", [";"] = "p",
  ["r"] = "s", ["s"] = "d", ["t"] = "f", ["d"] = "g", ["n"] = "j", ["e"] = "k",
  ["i"] = "l", ["o"] = ";",
  ["k"] = "n",
}
local EN_TO_COLEMAK = buildReverse(COLEMAK_TO_EN)

M.LAYOUTS = {
  ru = { id = "ru", locale = "ru", toLat = RU_TO_EN, toNative = EN_TO_RU },
  uk = { id = "uk", locale = "uk", toLat = UK_TO_EN, toNative = EN_TO_UK },
  be = { id = "be", locale = "be", toLat = BE_TO_EN, toNative = EN_TO_BE },
  de = { id = "de", locale = "de", toLat = DE_TO_EN, toNative = EN_TO_DE },
  fr = { id = "fr", locale = "fr", toLat = FR_TO_EN, toNative = EN_TO_FR },
  el = { id = "el", locale = "el", toLat = EL_TO_EN, toNative = EN_TO_EL },
  he = { id = "he", locale = "he", toLat = HE_TO_EN, toNative = EN_TO_HE },
  ar = { id = "ar", locale = "ar", toLat = AR_TO_EN, toNative = EN_TO_AR, toLatDigraphs = AR_DIGRAPHS },
  dvorak = { id = "dvorak", locale = nil, toLat = DVORAK_TO_EN, toNative = EN_TO_DVORAK },
  colemak = { id = "colemak", locale = nil, toLat = COLEMAK_TO_EN, toNative = EN_TO_COLEMAK },
}

-- Returns (fullLocale, langCode) from LC_ALL / LC_MESSAGES / LANG, preserving @modifier in full
-- (e.g. ("sr_RS@latin", "sr")).
function M.detectSystemLocale(): (string, string)
  local raw = noctalia.getenv("LC_ALL")
  if raw == nil or raw == "" then
    raw = noctalia.getenv("LC_MESSAGES")
  end
  if raw == nil or raw == "" then
    raw = noctalia.getenv("LANG")
  end
  if raw == nil or raw == "" then
    return "en", "en"
  end

  local mod = ""
  local at = string.find(raw, "@", 1, true)
  if at ~= nil then
    mod = string.sub(raw, at)
    raw = string.sub(raw, 1, at - 1)
  end
  local dot = string.find(raw, ".", 1, true)
  if dot ~= nil then
    raw = string.sub(raw, 1, dot - 1)
  end
  raw = utf8_lower.trim(raw)
  mod = utf8_lower.trim(mod)

  if raw == "" or raw == "C" or raw == "POSIX" then
    return "en", "en"
  end

  local us = string.find(raw, "_", 1, true)
  local lang = if us ~= nil then string.lower(string.sub(raw, 1, us - 1)) else string.lower(raw)
  local full = if us ~= nil
    then (lang .. "_" .. string.upper(string.sub(raw, us + 1)) .. mod)
    else (lang .. mod)
  return full, lang
end

-- Extracts the effective locale from LC_ALL / LC_MESSAGES / LANG (stripped of @modifier and .codeset).
local function getEffectiveLocaleClean(): string
  local lcAllEnv = noctalia.getenv("LC_ALL")
  local lcMsgEnv = noctalia.getenv("LC_MESSAGES")
  local langEnv = noctalia.getenv("LANG")
  local effLocale = if lcAllEnv ~= nil and lcAllEnv ~= ""
    then lcAllEnv
    elseif lcMsgEnv ~= nil and lcMsgEnv ~= ""
    then lcMsgEnv
    else langEnv
  if effLocale == nil or effLocale == "" then
    return ""
  end
  local at = string.find(effLocale, "@", 1, true)
  local clean = if at ~= nil then string.sub(effLocale, 1, at - 1) else effLocale
  local dot = string.find(clean, ".", 1, true)
  clean = if dot ~= nil then string.sub(clean, 1, dot - 1) else clean
  return utf8_lower.trim(clean)
end

-- Returns the primary language code considering LANGUAGE (unless effective locale is C/POSIX
-- or the first LANGUAGE entry is C/POSIX), falling back to detectSystemLocale().
local function detectPrimaryLanguage(): string
  local effClean = getEffectiveLocaleClean()
  if effClean ~= "C" and effClean ~= "POSIX" then
    local languageEnv = noctalia.getenv("LANGUAGE")
    if languageEnv ~= nil and languageEnv ~= "" then
      local len = #languageEnv
      local pos = 1
      while pos <= len do
        local colon = string.find(languageEnv, ":", pos, true)
        local segEnd = if colon ~= nil then colon - 1 else len
        local raw = string.sub(languageEnv, pos, segEnd)
        local at = string.find(raw, "@", 1, true)
        if at ~= nil then
          raw = string.sub(raw, 1, at - 1)
        end
        local dot = string.find(raw, ".", 1, true)
        if dot ~= nil then
          raw = string.sub(raw, 1, dot - 1)
        end
        raw = utf8_lower.trim(raw)
        if raw == "C" or raw == "POSIX" then
          return "en"
        end
        if raw ~= "" then
          local us = string.find(raw, "_", 1, true)
          return if us ~= nil then string.lower(string.sub(raw, 1, us - 1)) else string.lower(raw)
        end
        if colon == nil then
          break
        end
        pos = colon + 1
      end
    end
  end
  local _, lang = M.detectSystemLocale()
  return lang
end

-- Resolves active layout IDs from primary_layout ("auto", "none", or layout id) + extra_layouts.
function M.resolveActiveLayouts(primaryLayout: string?, extraLayouts: { string }?): { string }
  local ids = {}
  local seen: { [string]: boolean } = {}

  local function add(id: string?)
    if id == nil or id == "" or id == "none" then
      return
    end
    local lower = string.lower(id)
    if M.LAYOUTS[lower] ~= nil and not seen[lower] then
      seen[lower] = true
      table.insert(ids, lower)
    end
  end

  local primary = if primaryLayout ~= nil and primaryLayout ~= "" then string.lower(primaryLayout) else "auto"
  if primary == "auto" then
    local lang = detectPrimaryLanguage()
    if M.LAYOUTS[lang] ~= nil then
      add(lang)
    end
  elseif primary ~= "none" then
    add(primary)
  end

  if type(extraLayouts) == "table" then
    for _, id in ipairs(extraLayouts) do
      if type(id) == "string" then
        add(id)
      end
    end
  end

  return ids
end

-- Returns true if the detected primary language (respecting LANGUAGE) maps directly to a built-in layout.
function M.hasLocaleLayout(): boolean
  return M.LAYOUTS[detectPrimaryLanguage()] ~= nil
end

-- Detects likely layout IDs from the script of a lowered query.
-- Used as a fallback when primary_layout == "auto" and system locale has no layout (e.g. en_US).
function M.detectLayoutsFromQuery(lowerText: string): { string }
  local ids = {}
  if not utf8_lower.hasNonAscii(lowerText) then
    return ids
  end
  if utf8_lower.hasCyrillic(lowerText) then
    table.insert(ids, "ru")
    if utf8_lower.hasUkrainianSpecific(lowerText) then
      table.insert(ids, "uk")
    end
    if utf8_lower.hasBelarusianSpecific(lowerText) or string.find(lowerText, "і", 1, true) ~= nil then
      table.insert(ids, "be")
    end
  end
  if utf8_lower.hasGreek(lowerText) then
    table.insert(ids, "el")
  end
  if utf8_lower.hasHebrew(lowerText) then
    table.insert(ids, "he")
  end
  if utf8_lower.hasArabic(lowerText) then
    table.insert(ids, "ar")
  end
  return ids
end

-- Returns ordered deduplicated locale codes used for parsing Name[xx] / GenericName[xx],
-- the highest-priority (fullLocale, langCode) pair, and ordered displayLocales for pickLocalizedValue.
-- Follows GNU gettext priority: LANGUAGE (unless effective locale is C/POSIX) before LC_ALL/LC_MESSAGES/LANG.
function M.getActiveLocales(activeLayoutIds: { string }): ({ string }, string, string, { string })
  local sysFull, sysLang = M.detectSystemLocale()
  local primaryFull = sysFull
  local primaryLang = sysLang
  local locales = {}
  local seen: { [string]: boolean } = {}
  local displayLocales = {}
  local seenDisplay: { [string]: boolean } = {}

  local function add(code: string?)
    if code == nil or code == "" or seen[code] then
      return
    end
    seen[code] = true
    table.insert(locales, code)
  end

  local function addDisplay(code: string?)
    if code == nil or code == "" then
      return
    end
    add(code)
    if not seenDisplay[code] then
      seenDisplay[code] = true
      table.insert(displayLocales, code)
    end
  end

  local effClean = getEffectiveLocaleClean()

  local languageEnv = if effClean == "C" or effClean == "POSIX" then nil else noctalia.getenv("LANGUAGE")
  local hasLanguagePrimary = false
  local stoppedAtC = false
  if languageEnv ~= nil and languageEnv ~= "" then
    local len = #languageEnv
    local pos = 1
    while pos <= len do
      local colon = string.find(languageEnv, ":", pos, true)
      local segEnd = if colon ~= nil then colon - 1 else len
      local raw = string.sub(languageEnv, pos, segEnd)
      local at = string.find(raw, "@", 1, true)
      local mod = ""
      if at ~= nil then
        mod = utf8_lower.trim(string.sub(raw, at))
        raw = string.sub(raw, 1, at - 1)
      end
      local dot = string.find(raw, ".", 1, true)
      if dot ~= nil then
        raw = string.sub(raw, 1, dot - 1)
      end
      raw = utf8_lower.trim(raw)
      if raw == "C" or raw == "POSIX" then
        stoppedAtC = true
        break
      end
      if raw ~= "" then
        local us = string.find(raw, "_", 1, true)
        if us ~= nil then
          local lang = string.lower(string.sub(raw, 1, us - 1))
          local region = string.upper(string.sub(raw, us + 1))
          local fullTag = lang .. "_" .. region .. mod
          if not hasLanguagePrimary then
            primaryFull = fullTag
            primaryLang = lang
            hasLanguagePrimary = true
          end
          addDisplay(fullTag)
          if mod ~= "" then
            addDisplay(lang .. mod)
          end
          addDisplay(lang .. "_" .. region)
          addDisplay(lang)
        else
          local lang = string.lower(raw)
          local fullTag = lang .. mod
          if not hasLanguagePrimary then
            primaryFull = fullTag
            primaryLang = lang
            hasLanguagePrimary = true
          end
          addDisplay(fullTag)
          if mod ~= "" then
            addDisplay(lang)
          end
        end
      end
      if colon == nil then
        break
      end
      pos = colon + 1
    end
  end

  if not stoppedAtC then
    addDisplay(sysFull)
    if sysFull ~= sysLang then
      local at = string.find(sysFull, "@", 1, true)
      if at ~= nil then
        local mod = string.sub(sysFull, at)
        local noMod = string.sub(sysFull, 1, at - 1)
        addDisplay(sysLang .. mod)
        addDisplay(noMod)
      end
      addDisplay(sysLang)
    end
  end
  addDisplay("en")

  for _, id in ipairs(activeLayoutIds) do
    local def = M.LAYOUTS[id]
    if def ~= nil and def.locale ~= nil then
      add(def.locale)
    end
  end

  return locales, primaryFull, primaryLang, displayLocales
end

local function convertWithMap(
  s: string,
  map: { [string]: string },
  digraphs: { { string } }?
): (string, boolean)
  local working = s
  local changed = false
  if digraphs ~= nil then
    for _, pair in ipairs(digraphs) do
      local replaced, count = string.gsub(working, pair[1], pair[2])
      if count > 0 then
        working = replaced
        changed = true
      end
    end
  end
  local chars = utf8_lower.splitChars(working)
  for i = 1, #chars do
    local mapped = map[chars[i]]
    if mapped ~= nil then
      chars[i] = mapped
      changed = true
    end
  end
  if not changed then
    return s, false
  end
  return table.concat(chars), true
end

-- Returns deduplicated layout-swapped variants excluding lowerText itself.
function M.swapVariants(lowerText: string, layoutIds: { string }): { string }
  local out = {}
  if #layoutIds == 0 then
    return out
  end
  local seen: { [string]: boolean } = { [lowerText] = true }

  for _, id in ipairs(layoutIds) do
    local layout = M.LAYOUTS[id]
    if layout ~= nil then
      local toLat, changedLat = convertWithMap(lowerText, layout.toLat, layout.toLatDigraphs)
      if changedLat and not seen[toLat] then
        seen[toLat] = true
        table.insert(out, toLat)
      end

      local toNative, changedNative = convertWithMap(lowerText, layout.toNative, nil)
      if changedNative and not seen[toNative] then
        seen[toNative] = true
        table.insert(out, toNative)
      end
    end
  end

  return out
end

return M
