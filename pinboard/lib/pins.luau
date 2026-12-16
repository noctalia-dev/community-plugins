--!nonstrict
-- Pure pins model: ordering, dedup, strict codec, payload files, ids, commands.
-- No host access and no requires: everything arrives as arguments.
--
-- A pin is its record in the index (pins.json, version 2), the same table in
-- memory and in the snapshot:
--   text   { id, kind = "text", created, size, preview }, the exact bytes are in
--          texts/<id>.txt and never change after its creation
--   image  { id, kind = "image", created, size, file, mime, sha256 }
-- Version 1 had the whole text in the record and no text files.
local M = {}

M.VERSION = 2
M.LEGACY_VERSION = 1
-- A new pin is refused at this count: the index, the snapshot and the panel's
-- rows grow with it, and one callback has 25 ms of CPU (150 pins take up to 16
-- ms to open the panel on a debug host). A duplicate, an Undo and a text adopted
-- at a load are never refused, so the list can pass it by a few.
M.MAX_PINS = 150
M.IMAGES_DIR = "images"
M.TEXTS_DIR = "texts"
M.TRASH_DIR = "trash"
-- Allow-list of image extensions and the mime each one stands for.
M.EXT_MIME = { png = "image/png", jpg = "image/jpeg", webp = "image/webp", gif = "image/gif" }

local MAX_ID_LEN = 40

function M.trim(s)
  local r = s:gsub("^%s+", "")
  r = r:gsub("%s+$", "")
  return r
end

-- Ids look like <hex ms>-<8 lowercase hex>; nothing else may reach a path.
function M.isValidId(id)
  if type(id) ~= "string" or #id > MAX_ID_LEN or id:find("%u") then
    return false
  end
  return id:find("^%x+%-%x%x%x%x%x%x%x%x$") ~= nil
end

local MAX_ENTRY_ID_LEN = 128

-- A native clipboard history id (Noctalia's storage id): 1 to 128 characters
-- of [A-Za-z0-9_-]. It names an entry in Noctalia's history and is never valid
-- for a path: only isValidId guards those.
function M.isValidEntryId(id)
  if type(id) ~= "string" or #id < 1 or #id > MAX_ENTRY_ID_LEN then
    return false
  end
  return id:find("^[A-Za-z0-9_%-]+$") ~= nil
end

-- taken: set of ids that must not be reused (see takenSet).
function M.newId(nowMs, rand, taken)
  for _ = 1, 64 do
    local id = string.format("%x-%08x", math.floor(nowMs), rand())
    if not taken[id] then
      return id
    end
  end
  return nil
end

function M.takenSet(list, trashIds)
  local set = {}
  for _, pin in ipairs(list) do
    set[pin.id] = true
  end
  for id in pairs(trashIds) do
    set[id] = true
  end
  return set
end

function M.imageFile(id, ext)
  if not M.isValidId(id) or M.EXT_MIME[ext] == nil then
    return nil
  end
  return M.IMAGES_DIR .. "/" .. id .. "." .. ext
end

-- The file of a pin, for both kinds: dir and name, rel under the data dir, and
-- staged, where a delete keeps it for the Undo.
function M.payload(pin)
  local dir, name = M.TEXTS_DIR, pin.id .. ".txt"
  if pin.kind == "image" then
    dir, name = M.IMAGES_DIR, pin.file:match("[^/]+$")
  end
  return { dir = dir, name = name, rel = dir .. "/" .. name, staged = M.TRASH_DIR .. "/" .. name }
end

-- preview: the summary of `text` (view.summaryPreview).
function M.textRecord(id, created, text, preview)
  return { id = id, kind = "text", created = created, size = #text, preview = preview }
end

-- The clock an id was made with, in ms.
function M.createdOf(id)
  return tonumber(id:match("^%x+"), 16)
end

local function copy(list)
  local out = {}
  for i, pin in ipairs(list) do
    out[i] = pin
  end
  return out
end

function M.prepend(list, pin)
  local out = { pin }
  for _, p in ipairs(list) do
    table.insert(out, p)
  end
  return out
end

-- Puts `pin` at `index`, clamped to 1..#list+1. Never mutates the input.
function M.insertAt(list, pin, index)
  local out = copy(list)
  table.insert(out, math.max(1, math.min(index, #out + 1)), pin)
  return out
end

function M.indexOf(list, id)
  for i, pin in ipairs(list) do
    if pin.id == id then
      return i
    end
  end
  return nil
end

-- The text pins that can hold a text of this size and summary. Dedup is exact
-- equality of the bytes, so the caller still compares each one's file.
function M.candidates(list, size, preview)
  local out = {}
  for _, pin in ipairs(list) do
    if pin.kind == "text" and pin.size == size and pin.preview == preview then
      table.insert(out, pin)
    end
  end
  return out
end

function M.findSha(list, sha)
  for i, pin in ipairs(list) do
    if pin.kind == "image" and pin.sha256 == sha then
      return i
    end
  end
  return nil
end

-- Moves `id` next to `anchor` ("before" or "after"). Returns (newList,
-- changed); an unknown id or anchor, or a drop that leaves the order as it
-- was, returns an unchanged copy and false. The input is never mutated.
function M.move(list, id, anchor, place)
  local from, to = M.indexOf(list, id), M.indexOf(list, anchor)
  if from == nil or to == nil or from == to then
    return copy(list), false
  end
  local out = copy(list)
  local pin = table.remove(out, from)
  local at = M.indexOf(out, anchor)
  table.insert(out, place == "after" and at + 1 or at, pin)
  return out, M.indexOf(out, id) ~= from
end

function M.moveToTop(list, index)
  local out = copy(list)
  local pin = table.remove(out, index)
  if pin == nil then
    return copy(list)
  end
  return M.prepend(out, pin)
end

-- Returns (newList, removed).
function M.remove(list, id)
  local out = {}
  local removed = false
  for _, pin in ipairs(list) do
    if pin.id == id then
      removed = true
    else
      table.insert(out, pin)
    end
  end
  return out, removed
end

-- The order that also holds the deleted pins, which keep their slot so an
-- Undo can put them back where they were. `order` is that order before a
-- change, `list` the visible pins after it (new pins, moves, deletes) and
-- `hidden` the set of deleted ids. A live pin keeps the position `list` gives
-- it; a deleted pin stays right behind the live pin it followed, or right in
-- front of the first live pin when none came before it, and moves with that
-- pin. Returns the new order (a new table); the input is never mutated.
function M.mergeOrder(order, list, hidden)
  local alive = {}
  for _, pin in ipairs(list) do
    alive[pin.id] = true
  end
  local before, behind, head, last = {}, {}, {}, nil
  for _, pin in ipairs(order) do
    if hidden[pin.id] then
      if last ~= nil then
        behind[last] = behind[last] or {}
        table.insert(behind[last], pin)
      else
        table.insert(head, pin)
      end
    elseif alive[pin.id] then
      if last == nil then
        before[pin.id] = head
        head = {}
      end
      last = pin.id
    end
  end
  local out = {}
  for _, pin in ipairs(list) do
    for _, gone in ipairs(before[pin.id] or {}) do
      table.insert(out, gone)
    end
    table.insert(out, pin)
    for _, gone in ipairs(behind[pin.id] or {}) do
      table.insert(out, gone)
    end
  end
  -- no live pin at all: the deleted ones stay in their order
  for _, gone in ipairs(head) do
    table.insert(out, gone)
  end
  return out
end

-- Where `id` goes in the visible list: one past the visible pins in front of
-- it in `order`. Nil when `id` is not in `order`.
function M.slotOf(order, hidden, id)
  local shown = 0
  for _, pin in ipairs(order) do
    if pin.id == id then
      return shown + 1
    end
    if not hidden[pin.id] then
      shown += 1
    end
  end
  return nil
end

local function isHex64(s)
  return type(s) == "string" and #s == 64 and s:find("^[0-9a-f]+$") ~= nil
end

local function isSize(n)
  return type(n) == "number" and n >= 0 and n == math.floor(n) and n < math.huge
end

local function decodeText(rec)
  if type(rec.created) ~= "number" or not isSize(rec.size) then
    return nil
  end
  if type(rec.preview) ~= "string" or utf8.len(rec.preview) == nil then
    return nil
  end
  return { id = rec.id, kind = "text", created = rec.created, size = rec.size, preview = rec.preview }
end

-- A version 1 text record keeps its text: the migration writes it to a file.
local function decodeLegacyText(rec)
  if type(rec.text) ~= "string" or type(rec.created) ~= "number" then
    return nil
  end
  if utf8.len(rec.text) == nil then
    return nil
  end
  return { id = rec.id, kind = "text", text = rec.text, created = rec.created }
end

local function decodeImage(rec)
  if type(rec.file) ~= "string" or type(rec.created) ~= "number" then
    return nil
  end
  local ext = rec.file:match("%.(%a+)$")
  if M.imageFile(rec.id, ext) ~= rec.file or rec.mime ~= M.EXT_MIME[ext] then
    return nil
  end
  if not isHex64(rec.sha256) or not isSize(rec.size) then
    return nil
  end
  return {
    id = rec.id,
    kind = "image",
    file = rec.file,
    mime = rec.mime,
    size = rec.size,
    sha256 = rec.sha256,
    created = rec.created,
  }
end

-- Strict single-record decode: nil for anything off-schema. Paths are never
-- trusted: an image file must be exactly the canonical name for its id.
local function decodeRecord(rec, readText)
  if type(rec) ~= "table" or not M.isValidId(rec.id) then
    return nil
  end
  if rec.kind == "text" then
    return readText(rec)
  elseif rec.kind == "image" then
    return decodeImage(rec)
  end
  return nil
end

local function isList(t)
  local n = 0
  for _ in pairs(t) do
    n += 1
  end
  return n == #t
end

-- Returns (validList, invalidCount), or (nil, reason) when the whole document
-- is unusable (wrong version, pins not a list).
local function decodeStore(data, version, readText)
  if type(data) ~= "table" or data.version ~= version then
    return nil, "version"
  end
  if type(data.pins) ~= "table" or not isList(data.pins) then
    return nil, "pins"
  end
  local out, seen, invalid = {}, {}, 0
  for _, rec in ipairs(data.pins) do
    local pin = decodeRecord(rec, readText)
    if pin == nil or seen[pin.id] then
      invalid += 1
    else
      seen[pin.id] = true
      table.insert(out, pin)
    end
  end
  return out, invalid
end

function M.decode(data)
  return decodeStore(data, M.VERSION, decodeText)
end

function M.decodeLegacy(data)
  return decodeStore(data, M.LEGACY_VERSION, decodeLegacyText)
end

function M.encode(list)
  return { version = M.VERSION, pins = copy(list) }
end

-- Names in images/ that no pin references (dotfiles such as .incoming-* too).
-- Only images: an orphan in texts/ is a text to adopt, see orphanTexts.
function M.orphans(list, imageNames)
  local referenced = {}
  for _, pin in ipairs(list) do
    if pin.kind == "image" then
      referenced[M.payload(pin).name] = true
    end
  end
  local out = {}
  for _, n in ipairs(imageNames) do
    if not referenced[n] then
      table.insert(out, n)
    end
  end
  return out
end

-- The ids of the files in texts/ that no pin references, newest first. Any
-- other name is ignored.
function M.orphanTexts(list, textNames)
  local listed = M.takenSet(list, {})
  local out = {}
  for _, name in ipairs(textNames) do
    local id = name:match("^(.+)%.txt$")
    if id ~= nil and M.isValidId(id) and not listed[id] then
      table.insert(out, id)
    end
  end
  table.sort(out, function(a, b)
    local x, y = M.createdOf(a), M.createdOf(b)
    if x ~= y then
      return x > y
    end
    return a > b
  end)
  return out
end

-- A text whose rename never came: "<id>.txt.tmp" in texts/.
function M.isStaleTextTmp(name)
  local id = name:match("^(.+)%.txt%.tmp$")
  return id ~= nil and M.isValidId(id)
end

-- Splits an IPC payload "<id> [arg]" into a trimmed id and arg (nil without one).
function M.splitPayload(payload)
  local text = M.trim(type(payload) == "string" and payload or "")
  local id, rest = text:match("^(%S+)%s+(.+)$")
  if id == nil then
    return text, nil
  end
  return id, rest
end

local ID_ACTIONS = {
  delete = true,
  copy = true,
  restore = true,
  ["note-new"] = true,
  ["note-open"] = true,
  ["note-delete"] = true,
  ["note-restore"] = true,
  ["note-export"] = true,
}

-- "before:<id>" or "after:<id>"; the anchor must be a valid id other than `id`.
local function parseMove(action, id, arg)
  if not M.isValidId(id) then
    return nil, "invalid id"
  end
  local place, anchor = nil, nil
  if type(arg) == "string" then
    place, anchor = arg:match("^(%l+):(.+)$")
  end
  if (place ~= "before" and place ~= "after") or not M.isValidId(anchor) or anchor == id then
    return nil, "invalid move"
  end
  return { action = action, id = id, place = place, anchor = anchor }
end

-- The single strict parser, shared by IPC (after splitPayload) and the
-- pinboard.cmd watcher. Returns {action=...} or (nil, reason).
--
-- pin-history carries a native clipboard history id, not a pinned item id. On the
-- wire it travels in the generic `id` argument (pinboard.cmd.id, or the IPC
-- payload); dispatch hands it to this parser only. Past the parser it exists
-- as cmd.entryId and cmd.id is nil for this verb, because a native id such as
-- 1765700000000-12345678 also passes isValidId, the guard for paths.
function M.parseCommand(action, id, arg)
  if action == "pin" or action == "dump" or action == "note-export-all" or action == "note-from-selection" then
    return { action = action }
  elseif action == "pin-history" then
    if M.isValidEntryId(id) then
      return { action = action, entryId = id }
    end
    return nil, "invalid id"
  elseif action == "move" or action == "note-move" then
    return parseMove(action, id, arg)
  elseif type(action) == "string" and ID_ACTIONS[action] then
    if M.isValidId(id) then
      return { action = action, id = id }
    end
    return nil, "invalid id"
  end
  return nil, "unknown action"
end

return M
