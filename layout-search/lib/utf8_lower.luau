--!strict
-- Fast UTF-8 lowercase, diacritic folding, and O(n) tokenization helpers.
-- Covers ASCII, Cyrillic (RU/UK/BE/extended), Greek, Latin-1 Supplement, and Latin Extended-A.

local M = {}

local LOWER_MAP: { [string]: string } = {
  -- Russian Cyrillic (А-Я, Ё)
  ["А"] = "а", ["Б"] = "б", ["В"] = "в", ["Г"] = "г", ["Д"] = "д", ["Е"] = "е", ["Ё"] = "ё",
  ["Ж"] = "ж", ["З"] = "з", ["И"] = "и", ["Й"] = "й", ["К"] = "к", ["Л"] = "л", ["М"] = "м",
  ["Н"] = "н", ["О"] = "о", ["П"] = "п", ["Р"] = "р", ["С"] = "с", ["Т"] = "т", ["У"] = "у",
  ["Ф"] = "ф", ["Х"] = "х", ["Ц"] = "ц", ["Ч"] = "ч", ["Ш"] = "ш", ["Щ"] = "щ", ["Ъ"] = "ъ",
  ["Ы"] = "ы", ["Ь"] = "ь", ["Э"] = "э", ["Ю"] = "ю", ["Я"] = "я",
  -- Extended Cyrillic (Ukrainian, Belarusian, Serbian, Macedonian)
  ["Ѐ"] = "ѐ", ["Ђ"] = "ђ", ["Ѓ"] = "ѓ", ["Є"] = "є", ["Ѕ"] = "ѕ", ["І"] = "і", ["Ї"] = "ї",
  ["Ј"] = "ј", ["Љ"] = "љ", ["Њ"] = "њ", ["Ћ"] = "ћ", ["Ќ"] = "ќ", ["Ѝ"] = "ѝ", ["Ў"] = "ў",
  ["Џ"] = "џ", ["Ґ"] = "ґ",
  -- Greek (uppercase + monotonic accents + final sigma normalization)
  ["Ά"] = "ά", ["Έ"] = "έ", ["Ή"] = "ή", ["Ί"] = "ί", ["Ό"] = "ό", ["Ύ"] = "ύ", ["Ώ"] = "ώ",
  ["Α"] = "α", ["Β"] = "β", ["Γ"] = "γ", ["Δ"] = "δ", ["Ε"] = "ε", ["Ζ"] = "ζ", ["Η"] = "η",
  ["Θ"] = "θ", ["Ι"] = "ι", ["Κ"] = "κ", ["Λ"] = "λ", ["Μ"] = "μ", ["Ν"] = "ν", ["Ξ"] = "ξ",
  ["Ο"] = "ο", ["Π"] = "π", ["Ρ"] = "ρ", ["Σ"] = "σ", ["Τ"] = "τ", ["Υ"] = "υ", ["Φ"] = "φ",
  ["Χ"] = "χ", ["Ψ"] = "ψ", ["Ω"] = "ω", ["Ϊ"] = "ϊ", ["Ϋ"] = "ϋ",
  -- Latin-1 Supplement (À-Ö, Ø-Þ)
  ["À"] = "à", ["Á"] = "á", ["Â"] = "â", ["Ã"] = "ã", ["Ä"] = "ä", ["Å"] = "å", ["Æ"] = "æ",
  ["Ç"] = "ç", ["È"] = "è", ["É"] = "é", ["Ê"] = "ê", ["Ë"] = "ë", ["Ì"] = "ì", ["Í"] = "í",
  ["Î"] = "î", ["Ï"] = "ï", ["Ð"] = "ð", ["Ñ"] = "ñ", ["Ò"] = "ò", ["Ó"] = "ó", ["Ô"] = "ô",
  ["Õ"] = "õ", ["Ö"] = "ö", ["Ø"] = "ø", ["Ù"] = "ù", ["Ú"] = "ú", ["Û"] = "û", ["Ü"] = "ü",
  ["Ý"] = "ý", ["Þ"] = "þ", ["ẞ"] = "ß",
  -- Latin Extended-A (Ā-Ž)
  ["Ā"] = "ā", ["Ă"] = "ă", ["Ą"] = "ą", ["Ć"] = "ć", ["Ĉ"] = "ĉ", ["Ċ"] = "ċ", ["Č"] = "č",
  ["Ď"] = "ď", ["Đ"] = "đ", ["Ē"] = "ē", ["Ĕ"] = "ĕ", ["Ė"] = "ė", ["Ę"] = "ę", ["Ě"] = "ě",
  ["Ĝ"] = "ĝ", ["Ğ"] = "ğ", ["Ġ"] = "ġ", ["Ģ"] = "ģ", ["Ĥ"] = "ĥ", ["Ħ"] = "ħ", ["Ĩ"] = "ĩ",
  ["Ī"] = "ī", ["Ĭ"] = "ĭ", ["Į"] = "į", ["İ"] = "i", ["Ĳ"] = "ĳ", ["Ĵ"] = "ĵ", ["Ķ"] = "ķ",
  ["Ĺ"] = "ĺ", ["Ļ"] = "ļ", ["Ľ"] = "ľ", ["Ŀ"] = "ŀ", ["Ł"] = "ł", ["Ń"] = "ń", ["Ņ"] = "ņ",
  ["Ň"] = "ň", ["Ŋ"] = "ŋ", ["Ō"] = "ō", ["Ŏ"] = "ŏ", ["Ő"] = "ő", ["Œ"] = "œ", ["Ŕ"] = "ŕ",
  ["Ŗ"] = "ŗ", ["Ř"] = "ř", ["Ś"] = "ś", ["Ŝ"] = "ŝ", ["Ş"] = "ş", ["Š"] = "š", ["Ţ"] = "ţ",
  ["Ť"] = "ť", ["Ŧ"] = "ŧ", ["Ũ"] = "ũ", ["Ū"] = "ū", ["Ŭ"] = "ŭ", ["Ů"] = "ů", ["Ű"] = "ű",
  ["Ų"] = "ų", ["Ŵ"] = "ŵ", ["Ŷ"] = "ŷ", ["Ÿ"] = "ÿ", ["Ź"] = "ź", ["Ż"] = "ż", ["Ž"] = "ž",
  -- Latin Extended-B (Romanian comma-below, Vietnamese horn)
  ["Ș"] = "ș", ["Ț"] = "ț", ["Ơ"] = "ơ", ["Ư"] = "ư",
  -- Vietnamese Latin Extended Additional (U+1EA0..U+1EF9)
  ["Ạ"] = "ạ", ["Ả"] = "ả", ["Ấ"] = "ấ", ["Ầ"] = "ầ", ["Ẩ"] = "ẩ", ["Ẫ"] = "ẫ", ["Ậ"] = "ậ",
  ["Ắ"] = "ắ", ["Ằ"] = "ằ", ["Ẳ"] = "ẳ", ["Ẵ"] = "ẵ", ["Ặ"] = "ặ",
  ["Ẹ"] = "ẹ", ["Ẻ"] = "ẻ", ["Ẽ"] = "ẽ", ["Ế"] = "ế", ["Ề"] = "ề", ["Ể"] = "ể", ["Ễ"] = "ễ", ["Ệ"] = "ệ",
  ["Ỉ"] = "ỉ", ["Ị"] = "ị",
  ["Ọ"] = "ọ", ["Ỏ"] = "ỏ", ["Ố"] = "ố", ["Ồ"] = "ồ", ["Ổ"] = "ổ", ["Ỗ"] = "ỗ", ["Ộ"] = "ộ",
  ["Ớ"] = "ớ", ["Ờ"] = "ờ", ["Ở"] = "ở", ["Ỡ"] = "ỡ", ["Ợ"] = "ợ",
  ["Ụ"] = "ụ", ["Ủ"] = "ủ", ["Ứ"] = "ứ", ["Ừ"] = "ừ", ["Ử"] = "ử", ["Ữ"] = "ữ", ["Ự"] = "ự",
  ["Ỳ"] = "ỳ", ["Ỵ"] = "ỵ", ["Ỷ"] = "ỷ", ["Ỹ"] = "ỹ",
}

-- Base diacritic folding (for lowercase UTF-8 input)
local DIACRITIC_MAP: { [string]: string } = {
  -- Latin-1 Supplement
  ["à"] = "a", ["á"] = "a", ["â"] = "a", ["ã"] = "a", ["ä"] = "a", ["å"] = "a", ["æ"] = "ae",
  ["ç"] = "c", ["è"] = "e", ["é"] = "e", ["ê"] = "e", ["ë"] = "e", ["ì"] = "i", ["í"] = "i",
  ["î"] = "i", ["ï"] = "i", ["ð"] = "d", ["ñ"] = "n", ["ò"] = "o", ["ó"] = "o", ["ô"] = "o",
  ["õ"] = "o", ["ö"] = "o", ["ø"] = "o", ["ù"] = "u", ["ú"] = "u", ["û"] = "u", ["ü"] = "u",
  ["ý"] = "y", ["þ"] = "th", ["ÿ"] = "y", ["ß"] = "ss",
  -- Latin Extended-A
  ["ā"] = "a", ["ă"] = "a", ["ą"] = "a", ["ć"] = "c", ["ĉ"] = "c", ["ċ"] = "c", ["č"] = "c",
  ["ď"] = "d", ["đ"] = "d", ["ē"] = "e", ["ĕ"] = "e", ["ė"] = "e", ["ę"] = "e", ["ě"] = "e",
  ["ĝ"] = "g", ["ğ"] = "g", ["ġ"] = "g", ["ģ"] = "g", ["ĥ"] = "h", ["ħ"] = "h", ["ĩ"] = "i",
  ["ī"] = "i", ["ĭ"] = "i", ["į"] = "i", ["ı"] = "i", ["ĳ"] = "ij", ["ĵ"] = "j", ["ķ"] = "k",
  ["ĺ"] = "l", ["ļ"] = "l", ["ľ"] = "l", ["ŀ"] = "l", ["ł"] = "l", ["ń"] = "n", ["ņ"] = "n",
  ["ň"] = "n", ["ŋ"] = "n", ["ō"] = "o", ["ŏ"] = "o", ["ő"] = "o", ["œ"] = "oe", ["ŕ"] = "r",
  ["ŗ"] = "r", ["ř"] = "r", ["ś"] = "s", ["ŝ"] = "s", ["ş"] = "s", ["š"] = "s", ["ţ"] = "t",
  ["ť"] = "t", ["ŧ"] = "t", ["ũ"] = "u", ["ū"] = "u", ["ŭ"] = "u", ["ů"] = "u", ["ű"] = "u",
  ["ų"] = "u", ["ŵ"] = "w", ["ŷ"] = "y", ["ź"] = "z", ["ż"] = "z", ["ž"] = "z",
  -- Greek monotonic accents & final sigma
  ["ά"] = "α", ["έ"] = "ε", ["ή"] = "η", ["ί"] = "ι", ["ό"] = "ο", ["ύ"] = "υ", ["ώ"] = "ω",
  ["ϊ"] = "ι", ["ϋ"] = "υ", ["ΐ"] = "ι", ["ΰ"] = "υ", ["ς"] = "σ",
  -- Cyrillic diaeresis (optional fold so е/ё match cleanly in diacritic mode)
  ["ё"] = "е", ["ї"] = "и", ["ѝ"] = "и", ["ѐ"] = "е",
  -- Latin Extended-B (Romanian comma-below, Vietnamese horn)
  ["ș"] = "s", ["ț"] = "t", ["ơ"] = "o", ["ư"] = "u",
  -- Vietnamese Latin Extended Additional (U+1EA0..U+1EF9)
  ["ạ"] = "a", ["ả"] = "a", ["ấ"] = "a", ["ầ"] = "a", ["ẩ"] = "a", ["ẫ"] = "a", ["ậ"] = "a",
  ["ắ"] = "a", ["ằ"] = "a", ["ẳ"] = "a", ["ẵ"] = "a", ["ặ"] = "a",
  ["ẹ"] = "e", ["ẻ"] = "e", ["ẽ"] = "e", ["ế"] = "e", ["ề"] = "e", ["ể"] = "e", ["ễ"] = "e", ["ệ"] = "e",
  ["ỉ"] = "i", ["ị"] = "i",
  ["ọ"] = "o", ["ỏ"] = "o", ["ố"] = "o", ["ồ"] = "o", ["ổ"] = "o", ["ỗ"] = "o", ["ộ"] = "o",
  ["ớ"] = "o", ["ờ"] = "o", ["ở"] = "o", ["ỡ"] = "o", ["ợ"] = "o",
  ["ụ"] = "u", ["ủ"] = "u", ["ứ"] = "u", ["ừ"] = "u", ["ử"] = "u", ["ữ"] = "u", ["ự"] = "u",
  ["ỳ"] = "y", ["ỵ"] = "y", ["ỷ"] = "y", ["ỹ"] = "y",
  -- Arabic alef variants and alef maqsura normalization
  ["أ"] = "ا", ["إ"] = "ا", ["آ"] = "ا", ["ى"] = "ي",
}

-- German umlaut digraph expansions (ä -> ae, ö -> oe, ü -> ue)
local UMLAUT_EXPAND_MAP: { [string]: string } = {
  ["ä"] = "ae",
  ["ö"] = "oe",
  ["ü"] = "ue",
}

-- Trim ASCII whitespace (space, tab, CR, LF) in O(n) byte scan without regex.
function M.trim(s: string): string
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

-- Extract the first UTF-8 codepoint (1..4 bytes).
function M.firstChar(s: string): string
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

-- Extract the last UTF-8 codepoint by walking back over continuation bytes (0x80..0xBF).
function M.lastChar(s: string): string
  local len = #s
  if len == 0 then
    return ""
  end
  local i = len
  while i > 1 do
    local b = string.byte(s, i)
    if b >= 0x80 and b <= 0xBF then
      i -= 1
    else
      break
    end
  end
  return string.sub(s, i, len)
end

-- Split a UTF-8 string into individual codepoint byte slices (O(n) byte scan).
function M.splitChars(s: string): { string }
  local chars = {}
  local len = #s
  local i = 1
  local n = 0
  while i <= len do
    local b = string.byte(s, i)
    local step = 1
    if b >= 0xF0 then
      step = 4
    elseif b >= 0xE0 then
      step = 3
    elseif b >= 0xC0 then
      step = 2
    end
    local j = i + step - 1
    n += 1
    chars[n] = string.sub(s, i, j)
    i = j + 1
  end
  return chars
end

function M.len(s: string): number
  local len = #s
  local i = 1
  local count = 0
  while i <= len do
    local b = string.byte(s, i)
    if b >= 0xF0 then
      i += 4
    elseif b >= 0xE0 then
      i += 3
    elseif b >= 0xC0 then
      i += 2
    else
      i += 1
    end
    count += 1
  end
  return count
end

function M.lower(s: string): string
  if s == "" then
    return ""
  end
  -- Fast path: pure ASCII
  if not string.find(s, "[\128-\255]") then
    return string.lower(s)
  end
  local asciiLower = string.lower(s)
  local chars = M.splitChars(asciiLower)
  local changed = false
  for idx = 1, #chars do
    local mapped = LOWER_MAP[chars[idx]]
    if mapped ~= nil then
      chars[idx] = mapped
      changed = true
    end
  end
  if not changed then
    return asciiLower
  end
  return table.concat(chars)
end

-- Returns true if a UTF-8 codepoint slice should be stripped during folding:
--   - Combining Diacritical Marks (U+0300..U+036F): 0xCC 0x80..0xBF, 0xCD 0x80..0xAF
--   - Arabic tashkeel (U+064B..U+065F, U+0670) and tatweel (U+0640):
--     0xD9 0x80, 0xD9 0x8B..0x9F, 0xD9 0xB0
local function isCombiningMark(ch: string): boolean
  if #ch ~= 2 then
    return false
  end
  local b1, b2 = string.byte(ch, 1, 2)
  if b1 == 0xCC then
    return b2 >= 0x80 and b2 <= 0xBF
  elseif b1 == 0xCD then
    return b2 >= 0x80 and b2 <= 0xAF
  elseif b1 == 0xD9 then
    return b2 == 0x80 or (b2 >= 0x8B and b2 <= 0x9F) or b2 == 0xB0
  end
  return false
end

-- Folds accents/umlauts/diacritics on already-lowercased text.
-- Returns the base folded string (e.g. "ü" -> "u", "ß" -> "ss", "é" -> "e").
-- Also strips NFD combining diacritical marks (U+0300..U+036F).
function M.foldDiacritics(lowerText: string): string
  if lowerText == "" then
    return ""
  end
  if not string.find(lowerText, "[\128-\255]") then
    return lowerText
  end
  local chars = M.splitChars(lowerText)
  local changed = false
  for idx = 1, #chars do
    local ch = chars[idx]
    if isCombiningMark(ch) then
      chars[idx] = ""
      changed = true
    else
      local mapped = DIACRITIC_MAP[ch]
      if mapped ~= nil then
        chars[idx] = mapped
        changed = true
      end
    end
  end
  if not changed then
    return lowerText
  end
  return table.concat(chars)
end

-- Returns an optional alternate folded string expanding German umlauts (ä->ae, ö->oe, ü->ue),
-- or nil if no expandable umlauts are present.
function M.foldDiacriticsAlt(lowerText: string): string?
  if lowerText == "" or not string.find(lowerText, "[\128-\255]") then
    return nil
  end
  local chars = M.splitChars(lowerText)
  local hasUmlaut = false
  for idx = 1, #chars do
    local ch = chars[idx]
    if isCombiningMark(ch) then
      chars[idx] = ""
    else
      local uml = UMLAUT_EXPAND_MAP[ch]
      if uml ~= nil then
        chars[idx] = uml
        hasUmlaut = true
      else
        local mapped = DIACRITIC_MAP[ch]
        if mapped ~= nil then
          chars[idx] = mapped
        end
      end
    end
  end
  if not hasUmlaut then
    return nil
  end
  return table.concat(chars)
end

function M.hasNonAscii(s: string): boolean
  return string.find(s, "[\128-\255]") ~= nil
end

function M.hasCyrillic(s: string): boolean
  -- Cyrillic UTF-8 2-byte sequences start with 0xD0..0xD2 (covers Ґ/ґ at 0xD2 0x90/0x91)
  return string.find(s, "[\208-\210][\128-\191]") ~= nil
end

function M.hasGreek(s: string): boolean
  -- Greek UTF-8 2-byte sequences start with 0xCE or 0xCF
  return string.find(s, "[\206\207][\128-\191]") ~= nil
end

function M.hasHebrew(s: string): boolean
  -- Hebrew letters (U+05D0..U+05EA) in UTF-8: 0xD7 0x90..0xAA
  return string.find(s, "\215[\144-\170]") ~= nil
end

function M.hasArabic(s: string): boolean
  -- Arabic block (U+0600..U+06FF) in UTF-8: 0xD8..0xDB 0x80..0xBF
  return string.find(s, "[\216-\219][\128-\191]") ~= nil
end

function M.hasUkrainianSpecific(s: string): boolean
  return string.find(s, "ї", 1, true) ~= nil
    or string.find(s, "є", 1, true) ~= nil
    or string.find(s, "і", 1, true) ~= nil
    or string.find(s, "ґ", 1, true) ~= nil
end

function M.hasBelarusianSpecific(s: string): boolean
  return string.find(s, "ў", 1, true) ~= nil
end

function M.hasLatin(s: string): boolean
  return string.find(s, "[A-Za-z]") ~= nil
end

-- O(n) tokenizer splitting on ASCII and common Unicode whitespace/punctuation while keeping letters intact.
function M.tokenize(lowerText: string): { string }
  local tokens = {}
  local len = #lowerText
  local i = 1
  local tokStart = 0
  while i <= len do
    local b = string.byte(lowerText, i)
    local step = 1
    local isWord = false
    if b < 128 then
      isWord = (b >= 97 and b <= 122) -- a-z
        or (b >= 65 and b <= 90) -- A-Z
        or (b >= 48 and b <= 57) -- 0-9
    elseif b >= 0xF0 then
      step = 4
      isWord = true
    elseif b >= 0xE0 then
      step = 3
      isWord = true
      if b == 0xE2 and i + 2 <= len then
        local b2, b3 = string.byte(lowerText, i + 1, i + 2)
        if
          (b2 == 0x80 and b3 >= 0x80 and b3 <= 0xBF) -- U+2000..U+203F (– — ‘ ’ “ ” • … ‹ ›)
          or (b2 == 0x81 and b3 >= 0x80 and b3 <= 0xAF) -- U+2040..U+206F
          or (b2 == 0x84 and b3 == 0xA2) -- ™
        then
          isWord = false
        end
      end
    elseif b >= 0xC0 then
      step = 2
      isWord = true
      if b == 0xC2 and i + 1 <= len then
        local b2 = string.byte(lowerText, i + 1)
        if b2 >= 0xA0 and b2 <= 0xBF then -- U+00A0..U+00BF (NBSP, «, », ®, ·, °)
          isWord = false
        end
      end
    else
      isWord = false
    end

    if isWord then
      if tokStart == 0 then
        tokStart = i
      end
    elseif tokStart > 0 then
      table.insert(tokens, string.sub(lowerText, tokStart, i - 1))
      tokStart = 0
    end
    i += step
  end
  if tokStart > 0 then
    table.insert(tokens, string.sub(lowerText, tokStart, len))
  end
  return tokens
end

return M
