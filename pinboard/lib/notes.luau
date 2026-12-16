--!nonstrict
-- Pure NoteCard model: caps, presets, file names, strict codecs, summaries,
-- the save decision and the full-order operations. No host access and no
-- requires: everything arrives as arguments.
local M = {}

M.VERSION = 1
M.NOTES_DIR = "notes"
M.ORDER_FILE = "notes-order.json"
-- The host's multiline input asks Pango for the caret position of every
-- character on each change (noctalia-v5 v5.7.0, lib/ui/controls/input.cpp:995-1000,
-- lib/render/text/cairo_text_renderer.cpp:724-766), which is quadratic and runs
-- on the shell's main thread: about 65 ms at 4 KiB, 270 ms at 8 KiB and 17 s at
-- 64 KiB. Raise this only with a host that no longer does it.
M.MAX_BODY_BYTES = 4096
M.MAX_TITLE_BYTES = 256
-- The panel builds the whole grid in one callback, and the host stops a callback
-- at 25 ms of CPU. Grid build plus the host's read of it, measured: 6 ms at 300
-- cards on an optimised host, but 28 ms on a debug build, where the tab did not
-- open. 150 cards take 3 ms and 13 ms.
M.MAX_CARDS = 150
M.PREVIEW_BYTES = 300

-- Preset keys are what a card stores; the hex values live here only. Fills use
-- alpha FILL_ALPHA over the surface, swatches SWATCH_ALPHA.
M.COLOR_KEYS = { "yellow", "green", "teal", "blue", "purple", "pink" }
M.DEFAULT_COLOR = "yellow"
M.FILL_ALPHA = "38"
M.SWATCH_ALPHA = "B3"
local HEX = {
  yellow = "#F2C94C",
  green = "#6FCF97",
  teal = "#56CCF2",
  blue = "#7B9CFF",
  purple = "#C7A6FF",
  pink = "#F28DB2",
}

-- An unknown key (a renamed preset, a hand-edited file) is the default.
function M.colorKey(key)
  if type(key) == "string" and HEX[key] ~= nil then
    return key
  end
  return M.DEFAULT_COLOR
end

function M.colorHex(key)
  return HEX[M.colorKey(key)]
end

-- Both texts as strings within their byte caps (bytes, not characters).
function M.fitsCaps(title, body)
  return type(title) == "string"
    and type(body) == "string"
    and #title <= M.MAX_TITLE_BYTES
    and #body <= M.MAX_BODY_BYTES
end

-- True while one more card may be created with `count` cards held.
function M.canCreate(count)
  return count < M.MAX_CARDS
end

-- Ids look like <hex ms>-<8 lowercase hex>; nothing else may reach a path.
-- Same rule as pins.isValidId, repeated so this module needs no require.
local function validId(id)
  if type(id) ~= "string" or #id > 40 or id:find("%u") then
    return false
  end
  return id:find("^%x+%-%x%x%x%x%x%x%x%x$") ~= nil
end
M.isValidId = validId

-- The id of a card file name "<id>.json", else nil.
function M.isCardName(name)
  if type(name) ~= "string" then
    return nil
  end
  local id = name:match("^(.+)%.json$")
  if id ~= nil and validId(id) then
    return id
  end
  return nil
end

-- The only tmp names the store removes at load: notes/<id>.json.tmp and the
-- order file's tmp. Anything else in the directory is left alone.
function M.isStaleTmp(name)
  if type(name) ~= "string" then
    return false
  end
  if name == M.ORDER_FILE .. ".tmp" then
    return true
  end
  local id = name:match("^(.+)%.json%.tmp$")
  return id ~= nil and validId(id)
end

-- `s` cut to at most maxBytes bytes, backed up to a UTF-8 boundary so a
-- character is never split.
function M.cutUtf8(s, maxBytes)
  if #s <= maxBytes then
    return s
  end
  local cut = maxBytes
  -- the byte after the cut is a continuation byte: the character began earlier
  while cut > 0 do
    local byte = s:byte(cut + 1)
    if byte < 0x80 or byte >= 0xC0 then
      break
    end
    cut -= 1
  end
  return s:sub(1, cut)
end

-- The first PREVIEW_BYTES bytes of a body, never splitting a character. A full
-- body never travels on pinboard.notes.
function M.summaryPreview(body)
  return M.cutUtf8(body, M.PREVIEW_BYTES)
end

-- A title for text that has none: its first line only. Each run of whitespace
-- or control bytes becomes one space, so a CRLF, a tab or a stray control byte
-- never reaches a title field. A blank first line gives "" (shown as
-- "Untitled"): the line after it is body, not title. No ellipsis, since the
-- body keeps the whole line.
function M.titleFrom(text)
  local line = text:match("^[^\n\r]*")
  local clean = line:gsub("[%s%c]+", " ")
  clean = clean:gsub("^ ", "")
  clean = M.cutUtf8(clean, M.MAX_TITLE_BYTES)
  return (clean:gsub(" $", ""))
end

local function validText(s)
  return type(s) == "string" and utf8.len(s) ~= nil
end

local function validTime(n)
  return type(n) == "number" and n == n and n > -math.huge and n < math.huge
end

local CARD_TEXT_FIELDS = { "title", "body", "color" }

-- Strict card decode. `expectedId` is the id the file was found under; a
-- record that names another id is refused. Returns (card) or (nil, reason).
-- Both caps apply: a hand-made file over them is quarantined by the store,
-- never loaded (the host's call budget is sized for the caps).
function M.decodeCard(rec, expectedId)
  if type(rec) ~= "table" or rec.version ~= M.VERSION then
    return nil, "version"
  end
  if not validId(rec.id) or rec.id ~= expectedId then
    return nil, "id"
  end
  for _, field in ipairs(CARD_TEXT_FIELDS) do
    if not validText(rec[field]) then
      return nil, field
    end
  end
  if not M.fitsCaps(rec.title, rec.body) then
    return nil, "caps"
  end
  if not validTime(rec.created) or not validTime(rec.updated) then
    return nil, "time"
  end
  return {
    id = rec.id,
    title = rec.title,
    body = rec.body,
    color = M.colorKey(rec.color),
    created = rec.created,
    updated = rec.updated,
  }
end

function M.encodeCard(card)
  return {
    version = M.VERSION,
    id = card.id,
    title = card.title,
    body = card.body,
    color = card.color,
    created = card.created,
    updated = card.updated,
  }
end

-- What pinboard.notes carries per card: never the body. seq is the last save
-- applied for the id in this session (0 when none).
function M.summary(card, seq)
  return {
    id = card.id,
    title = card.title,
    preview = M.summaryPreview(card.body),
    color = card.color,
    created = card.created,
    updated = card.updated,
    seq = seq or 0,
  }
end

local function isList(t)
  local n = 0
  for _ in pairs(t) do
    n += 1
  end
  return n == #t
end

-- notes-order.json: { version, order = [id, ...] }, top first. Returns the id
-- list or (nil, reason); a repeated or invalid id makes the whole file unusable.
function M.decodeOrder(data)
  if type(data) ~= "table" or data.version ~= M.VERSION then
    return nil, "version"
  end
  if type(data.order) ~= "table" or not isList(data.order) then
    return nil, "order"
  end
  local out, seen = {}, {}
  for _, id in ipairs(data.order) do
    if not validId(id) or seen[id] then
      return nil, "id"
    end
    seen[id] = true
    table.insert(out, id)
  end
  return out
end

function M.encodeOrder(ids)
  local copy = {}
  for i, id in ipairs(ids) do
    copy[i] = id
  end
  return { version = M.VERSION, order = copy }
end

-- The order of a damaged or missing order file: newest `updated` first, ties
-- by id, so the same cards always give the same list.
function M.rebuildOrder(cards)
  local sorted = {}
  for i, card in ipairs(cards) do
    sorted[i] = card
  end
  table.sort(sorted, function(a, b)
    if a.updated ~= b.updated then
      return a.updated > b.updated
    end
    return a.id < b.id
  end)
  local ids = {}
  for i, card in ipairs(sorted) do
    ids[i] = card.id
  end
  return ids
end

-- What a save does. s = { held, deleted, reserved, create, count }:
--   held      the id is a card in memory (a stranded one included)
--   deleted   the id was deleted in this session (a tombstone)
--   reserved  the id was handed out by note-new
--   create    the save asks to create
--   count     cards held
-- Returns "update", "create", "limit", "deleted" or "unknown".
function M.saveAction(s)
  if s.held then
    return "update"
  elseif s.deleted then
    return "deleted"
  elseif not s.create then
    return "unknown"
  elseif s.reserved or M.canCreate(s.count) then
    return "create"
  end
  return "limit"
end

-- The payload of pinboard.note_save, validated at the service boundary.
-- Returns { id, title, body, color, create } or (nil, "invalid" | "caps").
-- The seq and src are the writer's, not the card's: the service passes the seq on.
function M.parseSave(p)
  if type(p) ~= "table" or not validId(p.id) or type(p.create) ~= "boolean" then
    return nil, "invalid"
  end
  if not validText(p.title) or not validText(p.body) or type(p.color) ~= "string" then
    return nil, "invalid"
  end
  if not M.fitsCaps(p.title, p.body) then
    return nil, "caps"
  end
  return { id = p.id, title = p.title, body = p.body, color = M.colorKey(p.color), create = p.create }
end

-- The full order is a list of entries { id, kind } with kind
--   "card"        a loaded card; published and counted
--   "placeholder" an id whose card could not be read or put back: kept in the
--                 file and in place, never published, never counted
--   "tombstone"   a card deleted in this session: kept in place in memory so
--                 an Undo returns it to the right spot; never written to the
--                 file, never published, never counted
-- Every operation returns a new list and leaves its input alone.

-- order: ids from a clean order file ({} when missing or rebuilt); cards: the
-- valid cards on disk; keep: set of ids kept as placeholders without a card.
-- Order ids without a card and not kept are dropped; cards the order does not
-- list are adopted after it, by rebuildOrder. Returns (full, adopted, dropped).
function M.reconcile(order, cards, keep)
  local byId = {}
  for _, card in ipairs(cards) do
    byId[card.id] = card
  end
  local full, seen, dropped = {}, {}, {}
  for _, id in ipairs(order) do
    if not seen[id] then
      seen[id] = true
      if byId[id] ~= nil then
        table.insert(full, { id = id, kind = "card" })
      elseif keep[id] then
        table.insert(full, { id = id, kind = "placeholder" })
      else
        table.insert(dropped, id)
      end
    end
  end
  local rest = {}
  for _, card in ipairs(cards) do
    if not seen[card.id] then
      table.insert(rest, card)
    end
  end
  local adopted = M.rebuildOrder(rest)
  for _, id in ipairs(adopted) do
    table.insert(full, { id = id, kind = "card" })
  end
  return full, adopted, dropped
end

local function idsOf(full, wanted)
  local out = {}
  for _, entry in ipairs(full) do
    if wanted[entry.kind] then
      table.insert(out, entry.id)
    end
  end
  return out
end

local FILE_KINDS = { card = true, placeholder = true }
local CARD_KINDS = { card = true }

-- The ids written to notes-order.json.
function M.fileIds(full)
  return idsOf(full, FILE_KINDS)
end

-- The ids published on pinboard.notes, in order.
function M.cardIds(full)
  return idsOf(full, CARD_KINDS)
end

-- Cards held: what the limit counts.
function M.count(full)
  return #idsOf(full, CARD_KINDS)
end

function M.kindOf(full, id)
  for _, entry in ipairs(full) do
    if entry.id == id then
      return entry.kind
    end
  end
  return nil
end

function M.isDeleted(full, id)
  return M.kindOf(full, id) == "tombstone"
end

local function copyFull(full)
  local out = {}
  for i, entry in ipairs(full) do
    out[i] = entry
  end
  return out
end

local function indexOfEntry(full, id)
  for i, entry in ipairs(full) do
    if entry.id == id then
      return i
    end
  end
  return nil
end

-- Returns (full, ok). A new card goes to `index` (default 1, the top): its
-- place among the published cards, clamped; it lands directly before the card
-- now at that place, or at the end when there is none. An id already listed is
-- refused (ok false), whatever its kind.
function M.create(full, id, index)
  if indexOfEntry(full, id) ~= nil then
    return copyFull(full), false
  end
  local at = math.max(1, index or 1)
  local out, seen, placed = {}, 0, false
  for _, entry in ipairs(full) do
    if entry.kind == "card" then
      seen += 1
      if seen == at and not placed then
        table.insert(out, { id = id, kind = "card" })
        placed = true
      end
    end
    table.insert(out, entry)
  end
  if not placed then
    table.insert(out, { id = id, kind = "card" })
  end
  return out, true
end

local function retag(full, id, from, to)
  local at = indexOfEntry(full, id)
  local out = copyFull(full)
  if at == nil or out[at].kind ~= from then
    return out, false
  end
  out[at] = { id = id, kind = to }
  return out, true
end

-- A card becomes a tombstone where it stands. Returns (full, ok).
function M.remove(full, id)
  return retag(full, id, "card", "tombstone")
end

-- A tombstone becomes a card again, at the same place. Returns (full, ok).
function M.restore(full, id)
  return retag(full, id, "tombstone", "card")
end

local function sameIds(a, b)
  if #a ~= #b then
    return false
  end
  for i, id in ipairs(a) do
    if b[i] ~= id then
      return false
    end
  end
  return true
end

-- Moves card `id` directly before or after card `anchor` ("before" | "after").
-- Placeholders and tombstones stay where they are. Returns (full, changed):
-- an unknown or non-card id or anchor, or a drop that leaves the published
-- order as it was, is an unchanged copy and false.
function M.move(full, id, anchor, place)
  if id == anchor or M.kindOf(full, id) ~= "card" or M.kindOf(full, anchor) ~= "card" then
    return copyFull(full), false
  end
  local out = copyFull(full)
  local entry = table.remove(out, indexOfEntry(out, id))
  local at = indexOfEntry(out, anchor)
  table.insert(out, place == "after" and at + 1 or at, entry)
  if sameIds(M.cardIds(full), M.cardIds(out)) then
    return copyFull(full), false
  end
  return out, true
end

return M
