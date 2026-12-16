--!nonstrict
-- Pure view helpers for the panel: previews, drag slots, the command
-- seq and the pane layout. No host access and no requires: the host's `ui`
-- table is passed in where a tree is built.
local M = {}

-- A safety bound only: the label's maxLines = 2 makes the visible cut.
M.PREVIEW_MAX_CHARS = 500
local ELLIPSIS = "…"

-- The previews run no Lua pattern over the shown text (only the anchored `^%s*`
-- that finds where it starts), and every other search is a plain find
-- (`string.find(s, x, 1, true)`): on the host each pattern step calls the
-- interrupt hook that enforces the 25 ms callback budget, so a gsub over 100
-- rows costs milliseconds even when nothing matches, while a plain find is one
-- native call per match. Do not "simplify" this to gsub, and do not use a
-- pattern such as `%s*[\r\n]%s*`, which is also quadratic on a whitespace run.
local function replaceAll(s, from, to)
  local at = s:find(from, 1, true)
  if at == nil then
    return s
  end
  local pieces, n, pos, step = {}, 0, 1, #from
  while at ~= nil do
    n += 1
    pieces[n] = s:sub(pos, at - 1)
    pos = at + step
    at = s:find(from, pos, true)
  end
  pieces[n + 1] = s:sub(pos)
  return table.concat(pieces, to)
end

-- What a row label shows for a text pin. Leading whitespace is skipped first,
-- then the text is cut at PREVIEW_MAX_CHARS code points (only that much is
-- copied, so a 1 MiB text never reaches a label), CRLF becomes LF and tabs
-- become spaces.
function M.preview(text)
  local _, blank = text:find("^%s*")
  local first = blank + 1
  if first > #text then
    return ""
  end
  -- utf8.offset raises when `first` is a continuation byte; stored pins are
  -- valid UTF-8, so this only guards against a bad text reaching the panel:
  -- fall back to a cut by bytes.
  local ok, cutAt = pcall(utf8.offset, text, M.PREVIEW_MAX_CHARS + 1, first)
  if not ok then
    cutAt = first + M.PREVIEW_MAX_CHARS < #text + 1 and first + M.PREVIEW_MAX_CHARS or nil
  end
  local shown = cutAt ~= nil and text:sub(first, cutAt - 1) or text:sub(first)
  shown = replaceAll(replaceAll(shown, "\r\n", "\n"), "\t", " ")
  if cutAt ~= nil and cutAt <= #text then
    shown ..= ELLIPSIS
  end
  return shown
end

-- Whitespace next to a line break, as it stands after preview (tabs are
-- already spaces): when none of these is in the text, every break is just
-- replaced and foldBreaks has nothing to trim.
local PADDED_BREAKS = { "\n\n", " \n", "\n ", "\v\n", "\n\v", "\f\n", "\n\f" }

-- `s` has only "\n" as a line break. Every run of whitespace that holds a
-- break becomes one space; whitespace away from a break is kept. A plain find
-- walks the breaks and only the edges of each piece are looked at (whitespace
-- as %s reads it: space, \t \n \v \f \r), so the cost is linear whatever the
-- whitespace.
local function foldBreaks(s)
  local pieces, n, pos, len = {}, 0, 1, #s
  while true do
    local nl = s:find("\n", pos, true)
    local from, to = pos, (nl or len + 1) - 1
    local first, last = pos == 1, nl == nil
    if not first then
      local c = s:byte(from)
      while c ~= nil and from <= to and (c == 32 or (c >= 9 and c <= 13)) do
        from += 1
        c = s:byte(from)
      end
    end
    if not last then
      local c = s:byte(to)
      while c ~= nil and to >= from and (c == 32 or (c >= 9 and c <= 13)) do
        to -= 1
        c = s:byte(to)
      end
    end
    -- a blank piece between two breaks adds nothing; the first and the last
    -- one stay, they carry the space of a break at either end
    if from <= to or first or last then
      n += 1
      pieces[n] = s:sub(from, to)
    end
    if nl == nil then
      break
    end
    pos = nl + 1
  end
  return table.concat(pieces, " ")
end

-- The breaks other than LF (CRLF is already LF after preview).
local OTHER_BREAKS = { "\r", "\v", "\f", "\u{85}", "\u{2028}", "\u{2029}" }

-- The preview as one paragraph, for a box of a fixed height: the host's maxLines
-- counts the lines of each paragraph (pango_layout_set_height), so a text with
-- line breaks would draw more lines than that and leave the box. LF, CRLF, a
-- lone CR, VT, FF, NEL (U+0085), U+2028 and U+2029 are all line breaks here.
function M.flatPreview(text)
  local flat = M.preview(text)
  for _, separator in ipairs(OTHER_BREAKS) do
    flat = replaceAll(flat, separator, "\n")
  end
  if flat:find("\n", 1, true) == nil then
    return flat
  end
  for _, padded in ipairs(PADDED_BREAKS) do
    if flat:find(padded, 1, true) ~= nil then
      return foldBreaks(flat)
    end
  end
  return replaceAll(flat, "\n", " ")
end

-- The summary of a text in the index and in the snapshot: its flat preview in
-- at most SUMMARY_BYTES bytes, the ellipsis included, cut between characters.
-- A control byte becomes a space (in JSON it would take six bytes). The text
-- must be valid UTF-8, and then the summary is too: state.set raises on a
-- string that is not.
M.SUMMARY_BYTES = 300

function M.summaryPreview(text)
  local flat = M.flatPreview(text)
  if #flat > M.SUMMARY_BYTES then
    local cut = M.SUMMARY_BYTES - #ELLIPSIS
    -- the byte after the cut continues a character: that one began earlier
    while cut > 0 and bit32.band(flat:byte(cut + 1), 0xC0) == 0x80 do
      cut -= 1
    end
    flat = flat:sub(1, cut) .. ELLIPSIS
  end
  if flat:find("%c") ~= nil then
    flat = flat:gsub("%c", " ")
  end
  return flat
end

-- Drop zone values around the rows: one gap before each row and one after the
-- last, in the form pins.parseCommand reads as the move argument.
function M.dropSlots(ids)
  local slots = {}
  for _, id in ipairs(ids) do
    table.insert(slots, "before:" .. id)
  end
  if #ids > 0 then
    table.insert(slots, "after:" .. ids[#ids])
  end
  return slots
end

-- The host reads at most 256 children per node and drops the rest
-- (kUiTreeMaxChildren), so a longer list is grouped into nested columns of at
-- most CHILD_LIMIT children, recursively until the top level fits. The groups
-- are plain columns (default gap 0, stretch), so the layout is the same as
-- one flat list. Group keys are "<prefix>:<n>" at their level.
M.CHILD_LIMIT = 256

function M.capChildren(ui, children, prefix)
  if #children <= M.CHILD_LIMIT then
    return children
  end
  local groups = {}
  for start = 1, #children, M.CHILD_LIMIT do
    local slice = table.move(children, start, math.min(start + M.CHILD_LIMIT - 1, #children), 1, {})
    table.insert(groups, ui.column({ key = prefix .. ":" .. (#groups + 1) }, slice))
  end
  return M.capChildren(ui, groups, prefix .. "+")
end

-- The seq for this writer's next command. The stored command outlives a
-- plugin reload, so continuing from it keeps a new seq above the ones already
-- sent, which matters to the answer of note-new and note-open (the service
-- runs every command, so a repeated seq never drops one); another writer's
-- seq says nothing.
function M.nextSeq(stored, src, localSeq)
  local last = localSeq
  if type(stored) == "table" and (stored.src or "") == src then
    local seq = stored.seq
    if type(seq) == "number" and seq >= 1 and seq < math.huge and seq == math.floor(seq) then
      last = math.max(localSeq, seq)
    end
  end
  return last + 1
end

-- The single presence rule of the history column hook: nil and false mean
-- "no column". paneRoot and the panel's render both ask this, and nothing else
-- compares the hook's value.
function M.hasHistory(history)
  return history ~= nil and history ~= false
end

-- Pane arithmetic, host-verified (panel_manager.cpp: the host insets every
-- decorated panel's content by Style::panelPadding on each side):
--   760 (PANEL_WIDTH, plugin.toml) - 2 x 14 (HOST_PANEL_PADDING) = 732 content
--   with the history column: 300 + 12 + 420 = 732
--   without it: the row has one child, no gap applies, the tabs pane is 732
-- The documentation constants are checked against plugin.toml in Verify; the
-- root adds no padding of its own.
M.PANEL_WIDTH = 760
M.HOST_PANEL_PADDING = 14
M.HISTORY_WIDTH = 300
M.PANE_GAP = 12

-- The panel's root tree. historyNode is whatever the history hook returned
-- (nil or false: no column); tabsNode is the tabs pane content. `ui` is the
-- host's constructor table, injected so this stays pure. Both panes have a key:
-- without one the host would rebuild the tabs, and the input being edited, when
-- the history column appears or goes away while the panel is open.
function M.paneRoot(ui, historyNode, tabsNode)
  local children = {}
  if M.hasHistory(historyNode) then
    table.insert(children, ui.column({ key = "pane-history", width = M.HISTORY_WIDTH }, { historyNode }))
  end
  table.insert(children, ui.column({ key = "pane-tabs", flexGrow = 1 }, { tabsNode }))
  return ui.row({ flexGrow = 1, gap = M.PANE_GAP }, children)
end

-- Columns of the NoteCard grid: the history column takes space, so there are 2
-- with it and 3 without (the same presence rule as paneRoot).
function M.bachecaColumns(historyNode)
  return M.hasHistory(historyNode) and 2 or 3
end

-- Cuts `items` into rows of `columns` (at least 1); the last row may be short.
function M.gridRows(items, columns)
  local size = math.max(1, math.floor(columns))
  local rows = {}
  for start = 1, #items, size do
    table.insert(rows, table.move(items, start, math.min(start + size - 1, #items), 1, {}))
  end
  return rows
end

-- The move argument for dropping card `fromId` on card `toId`, in the order
-- `ids` as shown: "before:<to>" when moving backward, "after:<to>" when moving
-- forward. Nil on itself or for an id that is not listed.
function M.gridDropArg(ids, fromId, toId)
  local from, to = nil, nil
  for i, id in ipairs(ids) do
    if id == fromId then
      from = i
    end
    if id == toId then
      to = i
    end
  end
  if from == nil or to == nil or from == to then
    return nil
  end
  return (from > to and "before:" or "after:") .. toId
end

return M
