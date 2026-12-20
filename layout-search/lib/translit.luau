--!strict
-- Bidirectional Cyrillic (RU/UK/BE) <-> Latin and Greek (Greeklish) <-> Latin
-- transliteration plus phonetic key normalization with leading-vowel preservation.

local utf8_lower = require("./utf8_lower.luau")

local M = {}

local CYR_TO_LAT: { [string]: string } = {
  ["а"] = "a", ["б"] = "b", ["в"] = "v", ["г"] = "g", ["ґ"] = "g", ["д"] = "d",
  ["е"] = "e", ["ё"] = "e", ["є"] = "ye", ["ж"] = "zh", ["з"] = "z", ["и"] = "i",
  ["і"] = "i", ["ї"] = "yi", ["й"] = "i", ["к"] = "k", ["л"] = "l", ["м"] = "m",
  ["н"] = "n", ["о"] = "o", ["п"] = "p", ["р"] = "r", ["с"] = "s", ["т"] = "t",
  ["у"] = "u", ["ў"] = "u", ["ф"] = "f", ["х"] = "h", ["ц"] = "c", ["ч"] = "ch",
  ["ш"] = "sh", ["щ"] = "sch", ["ъ"] = "", ["ы"] = "y", ["ь"] = "", ["э"] = "e",
  ["ю"] = "yu", ["я"] = "ya",
}

local LAT_CYR_DIGRAPHS: { { string } } = {
  { "sch", "щ" }, { "sh", "ш" }, { "ch", "ч" }, { "zh", "ж" },
  { "kh", "х" }, { "ts", "ц" }, { "ya", "я" }, { "yu", "ю" },
  { "yo", "ё" }, { "ye", "е" }, { "yi", "ї" }, { "ph", "ф" },
  { "ck", "к" }, { "th", "т" }, { "qu", "кв" }, { "oo", "у" },
  { "ee", "и" },
}

local LAT_TO_CYR: { [string]: string } = {
  ["a"] = "а", ["b"] = "б", ["c"] = "к", ["d"] = "д", ["e"] = "е",
  ["f"] = "ф", ["g"] = "г", ["h"] = "х", ["i"] = "и", ["j"] = "дж",
  ["k"] = "к", ["l"] = "л", ["m"] = "м", ["n"] = "н", ["o"] = "о",
  ["p"] = "п", ["q"] = "к", ["r"] = "р", ["s"] = "с", ["t"] = "т",
  ["u"] = "у", ["v"] = "в", ["w"] = "в", ["x"] = "кс", ["y"] = "и",
  ["z"] = "з",
}

local GR_TO_LAT: { [string]: string } = {
  ["α"] = "a", ["β"] = "v", ["γ"] = "g", ["δ"] = "d", ["ε"] = "e", ["ζ"] = "z",
  ["η"] = "i", ["θ"] = "th", ["ι"] = "i", ["κ"] = "k", ["λ"] = "l", ["μ"] = "m",
  ["ν"] = "n", ["ξ"] = "x", ["ο"] = "o", ["π"] = "p", ["ρ"] = "r", ["σ"] = "s",
  ["ς"] = "s", ["τ"] = "t", ["υ"] = "u", ["φ"] = "f", ["χ"] = "ch", ["ψ"] = "ps",
  ["ω"] = "o",
}

local LAT_GR_DIGRAPHS: { { string } } = {
  { "th", "θ" }, { "ch", "χ" }, { "kh", "χ" }, { "ps", "ψ" },
  { "ph", "φ" }, { "ou", "ου" },
}

local LAT_TO_GR: { [string]: string } = {
  ["a"] = "α", ["b"] = "β", ["c"] = "κ", ["d"] = "δ", ["e"] = "ε",
  ["f"] = "φ", ["g"] = "γ", ["h"] = "η", ["i"] = "ι", ["j"] = "ζ",
  ["k"] = "κ", ["l"] = "λ", ["m"] = "μ", ["n"] = "ν", ["o"] = "ο",
  ["p"] = "π", ["q"] = "κ", ["r"] = "ρ", ["s"] = "σ", ["t"] = "τ",
  ["u"] = "υ", ["v"] = "β", ["w"] = "ω", ["x"] = "ξ", ["y"] = "υ",
  ["z"] = "ζ",
}

function M.cyrToLat(lowerText: string): string
  if not utf8_lower.hasCyrillic(lowerText) then
    return lowerText
  end
  local chars = utf8_lower.splitChars(lowerText)
  local changed = false
  for i = 1, #chars do
    local mapped = CYR_TO_LAT[chars[i]]
    if mapped ~= nil then
      chars[i] = mapped
      changed = true
    end
  end
  if not changed then
    return lowerText
  end
  return table.concat(chars)
end

-- Backwards-compatible alias
M.ruToLat = M.cyrToLat

function M.latToCyr(lowerText: string): string
  if not utf8_lower.hasLatin(lowerText) then
    return lowerText
  end
  local s = lowerText
  for _, pair in ipairs(LAT_CYR_DIGRAPHS) do
    s = string.gsub(s, pair[1], pair[2])
  end
  local chars = utf8_lower.splitChars(s)
  for i = 1, #chars do
    local mapped = LAT_TO_CYR[chars[i]]
    if mapped ~= nil then
      chars[i] = mapped
    end
  end
  return table.concat(chars)
end

M.latToRu = M.latToCyr

function M.grToLat(lowerText: string): string
  if not utf8_lower.hasGreek(lowerText) then
    return lowerText
  end
  local folded = utf8_lower.foldDiacritics(lowerText)
  local chars = utf8_lower.splitChars(folded)
  local changed = false
  for i = 1, #chars do
    local mapped = GR_TO_LAT[chars[i]]
    if mapped ~= nil then
      chars[i] = mapped
      changed = true
    end
  end
  if not changed then
    return folded
  end
  return table.concat(chars)
end

function M.latToGr(lowerText: string): string
  if not utf8_lower.hasLatin(lowerText) then
    return lowerText
  end
  local s = lowerText
  for _, pair in ipairs(LAT_GR_DIGRAPHS) do
    s = string.gsub(s, pair[1], pair[2])
  end
  local chars = utf8_lower.splitChars(s)
  for i = 1, #chars do
    local mapped = LAT_TO_GR[chars[i]]
    if mapped ~= nil then
      chars[i] = mapped
    end
  end
  return table.concat(chars)
end

function M.toLatin(lowerText: string): string
  local s = lowerText
  if utf8_lower.hasCyrillic(s) then
    s = M.cyrToLat(s)
  end
  if utf8_lower.hasGreek(s) then
    s = M.grToLat(s)
  end
  return utf8_lower.foldDiacritics(s)
end

local function collapseConsecutive(s: string): string
  local len = #s
  if len < 2 then
    return s
  end
  local out = {}
  local prev = 0
  local n = 0
  for i = 1, len do
    local b = string.byte(s, i)
    if b ~= prev then
      n += 1
      out[n] = string.sub(s, i, i)
      prev = b
    end
  end
  if n == len then
    return s
  end
  return table.concat(out)
end

-- Normalizes a single word/query into a coarse phonetic key.
-- Keeps any leading vowel so short words like "obs", "edge", "arc" keep 3 chars.
-- Collapses doubled letters BEFORE dropping internal vowels so "google"/"гугл"
-- stay "ggl" (3 chars) instead of collapsing across the dropped vowel to "gl".
function M.phoneticKey(lowerText: string): string
  if lowerText == "" then
    return ""
  end
  local s = M.toLatin(lowerText)
  s = string.gsub(s, "[^a-z0-9]", "")
  if #s < 3 then
    return ""
  end

  -- Collapse common English/Russian phonetic digraphs and consonant equivalences
  s = string.gsub(s, "ph", "f")
  s = string.gsub(s, "ck", "k")
  s = string.gsub(s, "ch", "h")
  s = string.gsub(s, "kh", "h")
  s = string.gsub(s, "sch", "s")
  s = string.gsub(s, "sh", "s")
  s = string.gsub(s, "zh", "z")
  s = string.gsub(s, "th", "t")
  s = string.gsub(s, "qu", "k")
  s = string.gsub(s, "x", "ks")
  s = string.gsub(s, "w", "v")
  s = string.gsub(s, "q", "k")
  s = string.gsub(s, "c([eiy])", "s%1")
  s = string.gsub(s, "c", "k")
  s = string.gsub(s, "ee", "i")
  s = string.gsub(s, "ea", "i")
  s = string.gsub(s, "oo", "u")
  s = string.gsub(s, "y", "i")

  -- Collapse true adjacent duplicates before stripping internal vowels
  s = collapseConsecutive(s)

  -- Preserve leading vowel (if any); drop internal vowels
  local first = string.sub(s, 1, 1)
  local rest = string.sub(s, 2)
  rest = string.gsub(rest, "[aeiou]", "")
  return first .. rest
end

-- Generates deduplicated transliteration variants for a lowered query.
-- Includes Greeklish only when Greek input or the "el" layout is active.
function M.queryVariants(lowerText: string, includeGreekLat: boolean, skipSet: { [string]: boolean }?): { string }
  local out = {}
  local seen: { [string]: boolean } = { [lowerText] = true }
  if skipSet ~= nil then
    for k, v in pairs(skipSet) do
      if v then
        seen[k] = true
      end
    end
  end

  local function add(v: string)
    if v ~= "" and not seen[v] then
      seen[v] = true
      table.insert(out, v)
    end
  end

  if utf8_lower.hasCyrillic(lowerText) then
    add(M.cyrToLat(lowerText))
  end
  if utf8_lower.hasGreek(lowerText) then
    add(M.grToLat(lowerText))
  end
  if utf8_lower.hasLatin(lowerText) then
    add(M.latToCyr(lowerText))
    if includeGreekLat then
      add(M.latToGr(lowerText))
    end
  end

  return out
end

return M
