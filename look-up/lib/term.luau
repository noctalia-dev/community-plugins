--!nonstrict
-- Look Up - turns a selection or typed text into the term to look up.
--
-- Collapses whitespace, drops punctuation around the word ("word," -> "word"), and keeps
-- at most MAX_CHARS characters, cut at a word boundary. Returns nil when nothing is left.

local M = {}

local MAX_CHARS = 100
-- Selections can be whole documents; look only at the start of them.
local MAX_SCAN_BYTES = 600

-- Cuts a byte string back to valid UTF-8 (string.sub may split a character).
local function validUtf8(s)
  while #s > 0 and utf8.len(s) == nil do
    s = string.sub(s, 1, -2)
  end
  return s
end

function M.clean(text)
  if type(text) ~= "string" then
    return nil
  end
  local s = validUtf8(string.sub(text, 1, MAX_SCAN_BYTES))
  s = noctalia.string.trim((string.gsub(s, "%s+", " ")))
  s = string.gsub(s, "^[%p%s]+", "")
  s = string.gsub(s, "[%p%s]+$", "")
  local cut = utf8.offset(s, MAX_CHARS + 1)
  if cut ~= nil then
    s = string.sub(s, 1, cut - 1)
    local lastSpace = string.find(s, " [^ ]*$")
    if lastSpace ~= nil and lastSpace > 1 then
      s = string.sub(s, 1, lastSpace - 1)
    end
  end
  if s == "" then
    return nil
  end
  return s
end

-- A short, stable file name part for a term (djb2), for cached audio.
function M.hash(s)
  local h = 5381
  for i = 1, #s do
    h = (h * 33 + string.byte(s, i)) % 4294967296
  end
  return string.format("%08x", h)
end

return M
