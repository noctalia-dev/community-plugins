--!nonstrict
-- Durable store of the NoteCards under the plugin data dir:
--   notes/<id>.json     one card per file
--   notes-order.json    the order, top first
--   trash/note-<id>.json  a deleted card, staged for Undo
-- Every write is tmp + rename. Memory (cards, order) is replaced only after
-- the write succeeded, so memory and disk agree, with one exception: an order
-- rebuilt at load that could not be written (see load).
-- deps: nc (host fs + json), notes (pure model), dir, nowMs(), log(msg),
--       notify(key, subst, isError).
local M = {}
M.__index = M

function M.new(deps)
  return setmetatable({
    deps = deps,
    dir = deps.dir,
    cards = {}, -- id -> card, for every published card (a stranded one included)
    full = {}, -- the full order: entries { id, kind } (see notes.luau)
    seqs = {}, -- id -> seq of the last save applied (memory only)
    reserved = {}, -- id -> true: handed out by note-new, not written yet
    trashed = {}, -- id -> card of a delete that can still be undone
    stranded = {}, -- id -> true: its file is only in trash/, its id still in the order
    blocked = false, -- read-only: something could not be read at load
    loaded = false, -- the load job completed: until then writes are refused
    orderStale = false, -- the rebuilt order is only in memory
  }, M)
end

function M:path(rel)
  return self.dir .. "/" .. rel
end

function M:fail(key)
  self.deps.notify(key, nil, true)
end

function M:count()
  return self.deps.notes.count(self.full)
end

function M:body(id)
  local card = self.cards[id]
  return card ~= nil and card.body or nil
end

-- The published list: summaries only, in order.
function M:summaries()
  local notes = self.deps.notes
  local out = {}
  for _, id in ipairs(notes.cardIds(self.full)) do
    table.insert(out, notes.summary(self.cards[id], self.seqs[id]))
  end
  return out
end

-- tmp + rename; the tmp file never survives a failure.
function M:writeAtomic(rel, bytes)
  local nc = self.deps.nc
  local tmp = self:path(rel .. ".tmp")
  local ok, err = nc.writeFile(tmp, bytes)
  if not ok then
    self.deps.log("write failed: " .. tostring(err))
    nc.removeFile(tmp)
    return false
  end
  ok, err = nc.renameFile(tmp, self:path(rel))
  if not ok then
    self.deps.log("rename failed: " .. tostring(err))
    nc.removeFile(tmp)
    return false
  end
  return true
end

function M:ensureDirs()
  local nc = self.deps.nc
  for _, rel in ipairs({ "", "notes", "trash" }) do
    local ok, err = nc.mkdirAll(rel == "" and self.dir or self:path(rel))
    if not ok then
      self.deps.log("mkdir failed: " .. tostring(err))
      return false
    end
  end
  return true
end

-- Read-only from now on: nothing is written, renamed or removed. The panel
-- shows its error state when nothing could be published.
function M:block(why)
  self.deps.log("notes unreadable: " .. tostring(why))
  self.blocked = true
  self.loaded = true
  self:fail("notify.notes_unreadable")
end

-- Reads `ids` one at a time (the host allows 4 pending reads; a chain stays far
-- below that). onEach(id, contents, err) runs per id, done() after the last.
-- A read that completes inside readFileAsync is looped, not nested, so a long
-- list does not deepen the stack.
function M:readEach(ctx, ids, onEach, done)
  local nc = self.deps.nc
  local at, waiting, pumping = 1, false, false
  local function pump()
    if pumping then
      return
    end
    pumping = true
    while at <= #ids do
      local id = ids[at]
      at += 1
      waiting = true
      local function onRead(contents, err)
        onEach(id, contents, err)
        waiting = false
        pump()
      end
      if not nc.readFileAsync(self:path("notes/" .. id .. ".json"), ctx.guard(onRead)) then
        waiting = false
        onEach(id, nil, "readFileAsync refused")
      end
      if waiting then
        pumping = false
        return
      end
    end
    pumping = false
    done()
  end
  pump()
end

-- The order file: ids, status. status is "clean", "missing", "damaged" (raw
-- bytes follow) or "unreadable".
function M:readOrder(ctx, cb)
  local nc, notes = self.deps.nc, self.deps.notes
  local file = self:path(notes.ORDER_FILE)
  if not nc.fileExists(file) then
    return cb({}, "missing")
  end
  local function onRead(contents, err)
    if contents == nil then
      self.deps.log("order unreadable: " .. tostring(err))
      return cb(nil, "unreadable")
    end
    local ids = notes.decodeOrder(nc.json.decode(contents))
    if ids == nil then
      return cb(nil, "damaged", contents)
    end
    cb(ids, "clean")
  end
  if not nc.readFileAsync(file, ctx.guard(onRead)) then
    cb(nil, "unreadable")
  end
end

local function set(list)
  local out = {}
  for _, id in ipairs(list) do
    out[id] = true
  end
  return out
end

-- Removes stale tmp files after notes/ was listed. A failed removal is logged.
function M:removeStaleTmp(names)
  local nc, notes = self.deps.nc, self.deps.notes
  for _, name in ipairs(names) do
    if notes.isStaleTmp(name) then
      local ok, err = nc.removeFile(self:path(notes.NOTES_DIR .. "/" .. name))
      if not ok then
        self.deps.log("stale tmp not removed: " .. tostring(err))
      end
    end
  end
  local orderTmp = self:path(notes.ORDER_FILE .. ".tmp")
  if nc.fileExists(orderTmp) then
    local ok, err = nc.removeFile(orderTmp)
    if not ok then
      self.deps.log("stale tmp not removed: " .. tostring(err))
    end
  end
end

-- An id in the order whose file is not in notes/: a delete whose rollback
-- failed leaves it in trash/. Returns true when it is back in notes/.
function M:retrieve(id)
  local nc = self.deps.nc
  local staged = self:path("trash/note-" .. id .. ".json")
  if not nc.fileExists(staged) then
    return false
  end
  local ok, err = nc.renameFile(staged, self:path("notes/" .. id .. ".json"))
  if not ok then
    self.deps.log("restore at load failed for " .. id .. ": " .. tostring(err))
    self:fail("notify.note_restore_failed")
  end
  return ok, true
end

-- Ids to read: the notes/ listing and the order, minus order ids that are in
-- neither notes/ nor (after a rename back) trash/. Returns (ids, keep, dropped).
function M:candidates(order, names)
  local notes = self.deps.notes
  local listed, ids, keep = {}, {}, {}
  for _, name in ipairs(names) do
    local id = notes.isCardName(name)
    if id ~= nil then
      listed[id] = true
      table.insert(ids, id)
    end
  end
  for _, id in ipairs(order) do
    if not listed[id] then
      local back, found = self:retrieve(id)
      if back then
        table.insert(ids, id)
      elseif found then
        keep[id] = true
      end
    end
  end
  return ids, keep
end

-- A file that does not decode is renamed aside, never deleted. Returns true
-- when it was moved; a failed rename leaves it, and its id, as a placeholder.
function M:quarantine(id)
  local nc = self.deps.nc
  local name = string.format("notes/%s.json.corrupt-%d", id, self.deps.nowMs())
  local ok, err = nc.renameFile(self:path("notes/" .. id .. ".json"), self:path(name))
  if not ok then
    self.deps.log("quarantine failed for " .. id .. ": " .. tostring(err))
  end
  return ok
end

-- What one read became, decoded right where it arrived so that a load never
-- decodes every card inside one host call: { id, card } for a valid card,
-- { id, corrupt = true } for a file that does not decode, { id, err } for a read
-- that failed.
function M:outcome(id, contents, err)
  if contents == nil then
    return { id = id, err = err }
  end
  local card = self.deps.notes.decodeCard(self.deps.nc.json.decode(contents), id)
  if card == nil then
    return { id = id, corrupt = true }
  end
  return { id = id, card = card }
end

-- Sorts the outcomes of the reads. Returns (cards list, corrupt count); ids
-- that must stay in the order without a card are added to `keep`.
function M:classify(outcomes, keep, canRename)
  local cards, corrupt = {}, 0
  for _, r in ipairs(outcomes) do
    if r.card ~= nil then
      table.insert(cards, r.card)
    elseif r.corrupt then
      corrupt += 1
      if not canRename or not self:quarantine(r.id) then
        keep[r.id] = true
      end
    else
      self.deps.log("card unreadable: " .. r.id .. ": " .. tostring(r.err))
      keep[r.id] = true
    end
  end
  return cards, corrupt
end

-- The full order of a load. A placeholder the order does not list yet (a
-- corrupt file that could not be moved aside) is added at the end.
function M:adopt(order, cards, keep)
  local listed = set(order)
  local extended = {}
  for i, id in ipairs(order) do
    extended[i] = id
  end
  local extra = {}
  for id in pairs(keep) do
    if not listed[id] then
      table.insert(extra, id)
    end
  end
  table.sort(extra)
  for _, id in ipairs(extra) do
    table.insert(extended, id)
  end
  return (self.deps.notes.reconcile(extended, cards, keep))
end

function M:install(cards, full)
  local byId = {}
  for _, card in ipairs(cards) do
    byId[card.id] = card
  end
  self.cards = byId
  self.full = full
  self.seqs = {}
  self.loaded = true
end

local function sameList(a, b)
  if #a ~= #b then
    return false
  end
  for i, v in ipairs(a) do
    if b[i] ~= v then
      return false
    end
  end
  return true
end

-- Writes the order file when it differs from what was read. A failure is not
-- fatal: the store stays writable, the order in memory is used, and the next
-- order write replaces the file.
function M:settleOrder(full, order, status)
  local notes = self.deps.notes
  local ids = notes.fileIds(full)
  if status == "clean" and sameList(ids, order) then
    return
  end
  if status == "missing" and #ids == 0 then
    return
  end
  if not self:writeOrder(ids) then
    self.orderStale = true
    self:fail("notify.save_failed")
  end
end

function M:writeOrder(ids)
  local bytes = self.deps.nc.json.encode(self.deps.notes.encodeOrder(ids))
  if bytes == nil or not self:writeAtomic(self.deps.notes.ORDER_FILE, bytes) then
    return false
  end
  self.orderStale = false
  return true
end

-- Staged files of earlier sessions. Only against a cleanly decoded order: an
-- id it lists is a card whose delete did not commit.
function M:purgeTrash(order)
  local nc = self.deps.nc
  local names = nc.listDir(self:path("trash"))
  if names == nil then
    self.deps.log("trash listing failed: purge skipped")
    return
  end
  local listed = set(order)
  for _, name in ipairs(names) do
    local id = name:match("^note%-(.+)%.json$")
    if id ~= nil and self.deps.notes.isValidId(id) and not listed[id] then
      local ok, err = nc.removeFile(self:path("trash/" .. name))
      if not ok then
        self.deps.log("purge failed: " .. tostring(err))
      end
    end
  end
end

-- notes/ could not be listed: read-only. With a readable order its cards are
-- read by id and published; there is no adoption, quarantine, purge or write.
function M:loadBlocked(ctx, cb, order, status)
  self:block("notes/ listing failed")
  local ids = status == "clean" and order or {}
  local results = {}
  self:readEach(ctx, ids, function(id, contents, err)
    table.insert(results, self:outcome(id, contents, err))
  end, function()
    local keep = {}
    local cards = self:classify(results, keep, false)
    self:install(cards, self:adopt(order or {}, cards, keep))
    cb()
  end)
end

function M:loadNormal(ctx, cb, names, order, status)
  self:removeStaleTmp(names)
  local ids, keep = self:candidates(order, names)
  local results = {}
  self:readEach(ctx, ids, function(id, contents, err)
    table.insert(results, self:outcome(id, contents, err))
  end, function()
    local cards, corrupt = self:classify(results, keep, true)
    if corrupt > 0 then
      self:fail("notify.note_corrupt")
    end
    local full = self:adopt(order, cards, keep)
    self:install(cards, full)
    self:settleOrder(full, order, status)
    if status == "clean" then
      self:purgeTrash(order)
    end
    cb()
  end)
end

function M:writable()
  return self.loaded and not self.blocked
end

-- A card, as held in memory (never mutate it), or nil.
function M:get(id)
  return self.cards[id]
end

-- Every published card, in order.
function M:ordered()
  local out = {}
  for _, id in ipairs(self.deps.notes.cardIds(self.full)) do
    table.insert(out, self.cards[id])
  end
  return out
end

-- note-new: hands out an id for a card that is not written yet. The create
-- save of a reserved id is accepted even when the limit was reached meanwhile.
-- Returns true, or (false, "blocked" | "exists" | "limit").
function M:reserve(id)
  local notes = self.deps.notes
  if not self:writable() then
    return false, "blocked"
  elseif notes.kindOf(self.full, id) ~= nil then
    return false, "exists"
  elseif not notes.canCreate(self:count()) then
    return false, "limit"
  end
  self.reserved[id] = true
  return true
end

local function cardPath(id)
  return "notes/" .. id .. ".json"
end

function M:writeCard(card)
  local bytes = self.deps.nc.json.encode(self.deps.notes.encodeCard(card))
  return bytes ~= nil and self:writeAtomic(cardPath(card.id), bytes)
end

-- Creates a new card at `index` (default: the top): the card file first, then
-- the order, with the file removed again if the order cannot be written.
-- Returns "created", "blocked", "exists", "limit" or "failed".
function M:create(card, index, seq)
  local notes = self.deps.notes
  if not self:writable() then
    return "blocked"
  elseif notes.kindOf(self.full, card.id) ~= nil then
    return "exists"
  elseif not self.reserved[card.id] and not notes.canCreate(self:count()) then
    return "limit"
  end
  local full = notes.create(self.full, card.id, index)
  if not self:writeCard(card) then
    self:fail("notify.save_failed")
    return "failed"
  end
  if not self:writeOrder(notes.fileIds(full)) then
    self.deps.nc.removeFile(self:path(cardPath(card.id)))
    self:fail("notify.save_failed")
    return "failed"
  end
  self.cards[card.id] = card
  self.full = full
  self.seqs[card.id] = seq
  self.reserved[card.id] = nil
  return "created"
end

-- A stranded card's file is only in trash/: it must be back before a save.
function M:unstrand(id)
  local ok, err = self.deps.nc.renameFile(self:path("trash/note-" .. id .. ".json"), self:path(cardPath(id)))
  if not ok then
    self.deps.log("unstrand failed for " .. id .. ": " .. tostring(err))
    return false
  end
  self.stranded[id] = nil
  return true
end

-- Applies title, body and colour to a held card. Returns "saved", "blocked",
-- "missing" or "failed"; a failed save leaves the stored card as it was.
function M:save(id, f, seq)
  if not self:writable() then
    return "blocked"
  end
  local card = self.cards[id]
  if card == nil then
    return "missing"
  end
  if self.stranded[id] and not self:unstrand(id) then
    self:fail("notify.save_failed")
    return "failed"
  end
  if card.title == f.title and card.body == f.body and card.color == f.color then
    self.seqs[id] = seq
    return "saved"
  end
  local fresh = {
    id = id,
    title = f.title,
    body = f.body,
    color = f.color,
    created = card.created,
    updated = self.deps.nowMs(),
  }
  if not self:writeCard(fresh) then
    self:fail("notify.save_failed")
    return "failed"
  end
  self.cards[id] = fresh
  self.seqs[id] = seq
  return "saved"
end

-- One save from pinboard.note_save, p already through notes.parseSave.
-- Returns "created", "updated", "limit", "deleted", "unknown", "failed",
-- "blocked" or "exists".
function M:applySave(p, seq)
  local notes = self.deps.notes
  if not self:writable() then
    return "blocked"
  end
  local action = notes.saveAction({
    held = notes.kindOf(self.full, p.id) == "card",
    deleted = notes.isDeleted(self.full, p.id),
    reserved = self.reserved[p.id] == true,
    create = p.create,
    count = self:count(),
  })
  if action == "update" then
    return self:save(p.id, p, seq) == "saved" and "updated" or "failed"
  elseif action == "create" then
    local now = self.deps.nowMs()
    local card = { id = p.id, title = p.title, body = p.body, color = p.color, created = now, updated = now }
    return self:create(card, 1, seq)
  end
  return action
end

-- Delete with notes-order.json as the commit point: stage the file in trash/,
-- save the order without the id, then swap memory. Returns "deleted",
-- "missing", "blocked" or "failed". A failed order save renames the file
-- back; when that fails too the card is stranded (still held and published,
-- its file only in trash/) and a second delete retries the order save.
function M:delete(id)
  local notes = self.deps.notes
  if not self:writable() then
    return "blocked"
  end
  local card = self.cards[id]
  if card == nil then
    return "missing"
  end
  local nc = self.deps.nc
  local live, staged = self:path(cardPath(id)), self:path("trash/note-" .. id .. ".json")
  if not self.stranded[id] then
    local ok, err = nc.renameFile(live, staged)
    if not ok then
      self.deps.log("delete staging failed: " .. tostring(err))
      self:fail("notify.note_delete_failed")
      return "failed"
    end
  end
  local full = notes.remove(self.full, id)
  if not self:writeOrder(notes.fileIds(full)) then
    if not self.stranded[id] and not nc.renameFile(staged, live) then
      self.stranded[id] = true
      self.deps.log("rollback failed for " .. id .. ": the card is stranded in trash/")
    end
    self:fail("notify.note_delete_failed")
    return "failed"
  end
  self.full = full
  self.cards[id] = nil
  self.trashed[id] = card
  self.stranded[id] = nil
  return "deleted"
end

-- Undo of a delete of this session. Returns "restored", "missing", "blocked"
-- or "failed". Never refused for the limit. A failed order save moves the file
-- back to trash/; if that fails too it stays in notes/ and the next load
-- adopts it. The tombstone stays after a failure, so a retry works.
function M:restore(id)
  local notes = self.deps.notes
  if not self:writable() then
    return "blocked"
  end
  local card = self.trashed[id]
  if card == nil or not notes.isDeleted(self.full, id) then
    return "missing"
  end
  local nc = self.deps.nc
  local live, staged = self:path(cardPath(id)), self:path("trash/note-" .. id .. ".json")
  if not nc.fileExists(live) then
    local ok, err = nc.renameFile(staged, live)
    if not ok then
      self.deps.log("restore rename failed: " .. tostring(err))
      self:fail("notify.note_restore_failed")
      return "failed"
    end
  end
  local full = notes.restore(self.full, id)
  if not self:writeOrder(notes.fileIds(full)) then
    local ok, err = nc.renameFile(live, staged)
    if not ok then
      self.deps.log("restore rollback failed for " .. id .. ": " .. tostring(err))
    end
    self:fail("notify.note_restore_failed")
    return "failed"
  end
  self.full = full
  self.cards[id] = card
  self.trashed[id] = nil
  return "restored"
end

-- Returns "moved", "unchanged", "blocked" or "failed".
function M:move(id, anchor, place)
  local notes = self.deps.notes
  if not self:writable() then
    return "blocked"
  end
  local full, changed = notes.move(self.full, id, anchor, place)
  if not changed then
    return "unchanged"
  end
  if not self:writeOrder(notes.fileIds(full)) then
    self:fail("notify.save_failed")
    return "failed"
  end
  self.full = full
  return "moved"
end

-- Startup job; every async callback goes through ctx.guard. cb() when done.
function M:load(ctx, cb)
  local nc, notes = self.deps.nc, self.deps.notes
  if not self:ensureDirs() then
    self:block("data dir")
    return cb()
  end
  local names = nc.listDir(self:path(notes.NOTES_DIR))
  self:readOrder(ctx, function(order, status, raw)
    if status == "unreadable" then
      self:block("order file")
      return cb()
    elseif names == nil then
      return self:loadBlocked(ctx, cb, order, status)
    elseif status == "damaged" then
      -- the damaged bytes are kept under a fixed name before the order is rebuilt
      if not self:writeAtomic(notes.ORDER_FILE .. ".corrupt", raw) then
        self:block("order backup")
        return cb()
      end
      order = {}
    end
    self:loadNormal(ctx, cb, names, order, status)
  end)
end

return M
