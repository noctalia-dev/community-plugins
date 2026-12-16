--!nonstrict
-- Pure helpers of the history column: which entries are drawn, when the column
-- must be redrawn, and the model of one row. No host access and no requires:
-- the clock and the time formatter are passed in, and a row model carries no
-- user-facing copy (the view adds it).
--
-- An entry is what noctalia.clipboardHistory() returns: { id, mimeType,
-- preview, byteSize, capturedAtMs, isImage, pinned }. `pinned` is Noctalia's
-- own lock, not Pinboard's pin. The preview is metadata of at most 200
-- bytes with line breaks already turned into spaces (clipboard_service.cpp
-- buildTextPreview), so no pattern work is done per row: pattern functions are
-- what costs CPU inside the host's 25 ms callback budget.
local M = {}

-- At most this many rows are drawn: a row is a few nodes, and the callback
-- that renders them also renders the tabs.
M.MAX_ROWS = 50

-- The date of a row from another day (strftime, as noctalia.formatTime reads it).
M.DATE_PATTERN = "%-d %b"
local DAY_PATTERN = "%Y-%m-%d"
local ELLIPSIS = "…"
-- The line breaks the host leaves in a preview (it folds only \n, \r, \t): VT,
-- FF, NEL (U+0085), U+2028 and U+2029, the ones view.flatPreview folds too.
local LINE_BREAKS = { "\v", "\f", "\u{85}", "\u{2028}", "\u{2029}" }

-- The first MAX_ROWS entries exactly as the API gave them (locked entries
-- stay on top because the API puts them there, never by a sort here).
-- recentHidden: every shown row is locked and unlocked entries are among the
-- hidden ones, so the user would not see their recent copies at all.
function M.select(list)
  local rows, hidden = {}, 0
  local recentHidden = false
  if list == nil then
    return { rows = rows, hidden = hidden, recentHidden = recentHidden }
  end
  local allLocked = true
  for i, entry in ipairs(list) do
    if i <= M.MAX_ROWS then
      rows[i] = entry
      allLocked = allLocked and entry.pinned == true
    else
      hidden += 1
      if allLocked and entry.pinned ~= true then
        recentHidden = true
      end
    end
  end
  return { rows = rows, hidden = hidden, recentHidden = recentHidden }
end

-- Equal keys mean the same column is drawn. nil (unavailable) and an empty
-- list differ. Only what is drawn counts: the id and locked flag of each shown
-- row, the hidden count and recentHidden. A change below the cap that keeps
-- the count does not change the key, by design.
function M.changeKey(list)
  if list == nil then
    return "unavailable"
  end
  local sel = M.select(list)
  local parts = { "list", tostring(sel.hidden), sel.recentHidden and "r" or "-" }
  for i, entry in ipairs(sel.rows) do
    -- the id length keeps ids that read alike when joined apart
    parts[i + 3] = string.format("%d:%s%s", #entry.id, entry.id, entry.pinned and "*" or "")
  end
  return table.concat(parts, "|")
end

local UNITS = { "B", "KB", "MB", "GB" }

-- Noctalia's own clipboard panel format (clipboard_panel.cpp:125-141): base
-- 1024, whole bytes, otherwise one decimal.
function M.formatSize(bytes)
  local value = bytes
  local unit = 1
  while value >= 1024 and unit < #UNITS do
    value /= 1024
    unit += 1
  end
  if unit == 1 then
    return string.format("%d B", bytes)
  end
  return string.format("%.1f %s", value, UNITS[unit])
end

-- The shell's time format for an entry copied today, the date otherwise.
-- fmt: { now() -> ms, formatTime(pattern, seconds), timePattern }. timePattern
-- is a string: the caller passes noctalia.timeFormat() (the call, not the
-- function). "Today" is
-- decided by formatting both instants as a calendar day, so it follows the
-- formatter's own zone and midnight.
function M.formatTime(ms, fmt)
  local seconds = math.floor(ms / 1000)
  local nowSeconds = math.floor(fmt.now() / 1000)
  if fmt.formatTime(DAY_PATTERN, seconds) == fmt.formatTime(DAY_PATTERN, nowSeconds) then
    return fmt.formatTime(fmt.timePattern, seconds)
  end
  return fmt.formatTime(M.DATE_PATTERN, seconds)
end

-- Blank bytes at both ends of a preview, found by byte so no pattern runs.
local function isBlank(byte)
  return byte == 32 or (byte >= 9 and byte <= 13)
end

local function trimBlanks(text)
  local first, last = 1, #text
  while first <= last and isBlank(text:byte(first)) do
    first += 1
  end
  while last >= first and isBlank(text:byte(last)) do
    last -= 1
  end
  return text:sub(first, last)
end

-- Every `from` of `s` replaced by a space with plain finds only (no pattern
-- runs per row; gsub would, even when nothing matches).
local function spaceOut(s, from)
  local at = s:find(from, 1, true)
  if at == nil then
    return s
  end
  local pieces, n, pos = {}, 0, 1
  while at ~= nil do
    n += 1
    pieces[n] = s:sub(pos, at - 1)
    pos = at + #from
    at = s:find(from, pos, true)
  end
  pieces[n + 1] = s:sub(pos)
  return table.concat(pieces, " ")
end

local function previewText(entry)
  local preview = entry.preview
  for _, mark in ipairs(LINE_BREAKS) do
    preview = spaceOut(preview, mark)
  end
  local text = trimBlanks(preview)
  if entry.byteSize > #entry.preview then
    text ..= ELLIPSIS
  end
  return text
end

-- { id, isImage, locked, text, size, time }. text is empty for an image.
function M.rowModel(entry, fmt)
  return {
    id = entry.id,
    isImage = entry.isImage == true,
    locked = entry.pinned == true,
    text = entry.isImage == true and "" or previewText(entry),
    size = M.formatSize(entry.byteSize),
    time = M.formatTime(entry.capturedAtMs, fmt),
  }
end

return M
