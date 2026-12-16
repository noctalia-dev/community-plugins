--!nonstrict
-- Durable store of the pinned items under the plugin data dir:
--   pins.json         the index, version 2: one record per pin, top first
--   texts/<id>.txt    the exact bytes of a text, never changed once written
--   images/<id>.<ext> an image
--   trash/<name>      the file of a deleted pin, kept for the Undo
--   recovered/<name>  files that had no record after pins.json was damaged or
--                     gone, and then also a copy of pins.json.v1 (see
--                     keepUnlisted): never shown, never deleted
--   pins.json.v1      the version 1 store as it was, until a later start has
--                     compared the texts taken from it (see lib/storage_load.luau)
-- The atomic replace of pins.json is the commit point of every change: a create
-- writes its file before it, a delete moves its file to trash/ before it. So a
-- file in texts/ that the index does not list is always a text the user asked
-- to save: it is adopted, never deleted.
--
-- Memory (`list`) is replaced only after a successful save, so memory and
-- pins.json agree. A text is never held in memory: readText, findText and
-- restorePin answer in a callback. `order` is the list plus the pins deleted in
-- this session, each in the slot it had, so an Undo puts a pin back between the
-- pins it sat between; only `list` is ever saved, published or counted.
-- deps: nc (host fs + json), pins (pure model), loader (lib/storage_load.luau, the
--       stages of a load), clip (acceptText), summary(text)
--       (view.summaryPreview), dir, nowMs(), log(msg), notify(key, subst,
--       isError), later(fn) (fn in a fresh host callback).
local M = {}
M.__index = M

M.INDEX = "pins.json"
M.LEGACY_COPY = "pins.json.v1"
local RECOVERED_DIR = "recovered"
-- Files moved to recovered/ per callback, and how many of them the log names.
local RECOVER_SLICE = 50
local LOGGED_IDS = 3
local MAX_COPIES = 100

function M.new(deps)
  return setmetatable({
    deps = deps,
    dir = deps.dir,
    list = {},
    order = {}, -- list plus the deleted pins of `trashed`, in their slots
    trashIds = {}, -- ids staged in trash/ (live in memory only)
    trashed = {}, -- id -> { pin } of deletes that can still be restored
    skipOrphans = false, -- the index was damaged or missing: nothing is purged
    pendingBackups = {}, -- { name, bytes, replace } of the backup copies that failed to write
    recovered = false, -- something went to recovered/ and the user was not told yet
    unlisted = false, -- or the state of keepUnlisted: files may have lost their record
    wantsRecovery = false, -- a save was refused because of `unlisted`
    blocked = false, -- pins.json could not be read: never overwrite it
    loaded = false, -- a load completed: until then saves are refused
  }, M)
end

function M:path(rel)
  return self.dir .. "/" .. rel
end

function M:fail(key, subst)
  self.deps.notify(key, subst, true)
end

-- Writing ------------------------------------------------------------------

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

-- A backup copy that failed at load is retried before every save.
function M:flushBackups()
  local left = {}
  for _, backup in ipairs(self.pendingBackups) do
    local write = backup.replace and self.writeAtomic or self.writeCopy
    if not write(self, backup.name, backup.bytes) then
      table.insert(left, backup)
    end
  end
  self.pendingBackups = left
  return #left == 0
end

-- replace: the copy may take the place of a file with that name.
function M:queueBackup(name, bytes, replace)
  local all = table.clone(self.pendingBackups)
  table.insert(all, { name = name, bytes = bytes, replace = replace == true })
  self.pendingBackups = all
end

-- Saves are refused until a load has completed: an unfinished load leaves the
-- list empty, and writing it would replace the real pins.json.
function M:canSave()
  return self.loaded and not self.blocked
end

function M:save(list)
  return self:canSave() and self:write(list)
end

-- The save without the loaded gate, for the load itself.
function M:write(list)
  -- before the backups: one may replace a pins.json.v1 that is not copied yet
  if self.unlisted then
    self.wantsRecovery = true
    return false
  elseif self.blocked or not self:flushBackups() then
    return false
  end
  local bytes = self.deps.nc.json.encode(self.deps.pins.encode(list))
  return bytes ~= nil and self:writeAtomic(M.INDEX, bytes)
end

-- After pins.json was damaged or gone, an image without a record is maybe a
-- pinned item, and so is a file in trash/ that no delete of this process put
-- there. A new pins.json would look healthy, and the next start would delete them, so
-- they move to recovered/ before it is written. Until that save pins.json still
-- is as it was, so a crash repeats this. (An orphan in texts/ is adopted or left
-- alone, never deleted.)
-- onlyLegacy: the index is fine and only pins.json.v1 is about to be replaced.
function M:expectUnlisted(onlyLegacy)
  local pins = self.deps.pins
  self.unlisted = {
    dirs = onlyLegacy and {} or { pins.IMAGES_DIR, pins.TRASH_DIR }, -- still to list
    files = {}, -- still to move, as { id, name, rel }
    prepared = false,
    onlyLegacy = onlyLegacy,
    count = 0,
    ids = {}, -- the first few moved, for the log
  }
end

-- One step of those moves, small enough for a callback: "listed" or "moved" when
-- there is more to do, "done", or "failed". The load runs them to the end. After a
-- failure nothing is saved, and the first refused save asks for a job that starts
-- again from the listing (recover).
function M:keepUnlisted(list)
  local work = self.unlisted
  if not work then
    return "done"
  end
  local outcome
  if #work.dirs > 0 then
    outcome = self:listUnlisted(work, list) and "listed"
  elseif not work.prepared then
    outcome = self:prepareRecovery(work) and "listed"
  else
    outcome = self:moveUnlisted(work)
  end
  if not outcome then
    self:expectUnlisted(work.onlyLegacy)
    self.unlisted.count, self.unlisted.ids = work.count, work.ids
    return "failed"
  end
  return outcome
end

-- True once after a save was refused because of those moves: update() then runs
-- recover as a job. Not while the store is blocked or loading: the list is empty
-- then, and every file would look like one without a record.
function M:takeRecoveryWish()
  local wish = self.wantsRecovery and self:canSave()
  self.wantsRecovery = false
  return wish
end

-- The job that tries again what failed at the load, one step per callback.
function M:recover(ctx, cb)
  local outcome = self:canSave() and self:keepUnlisted(self.list) or "failed"
  if outcome == "listed" or outcome == "moved" then
    return self.deps.later(ctx.guard(function()
      self:recover(ctx, cb)
    end))
  end
  if outcome == "done" and self.recovered then
    self:tellRecovered("notify.files_recovered")
  end
  cb()
end

function M:tellRecovered(key)
  self.recovered = false
  self:fail(key, { dir = self:path(RECOVERED_DIR) })
end

-- The files of one folder with no pin in `list` and no Undo in memory.
function M:listUnlisted(work, list)
  local pins = self.deps.pins
  local dir = table.remove(work.dirs, 1)
  local names = self:listSet(dir)
  if names == nil then
    return false
  end
  local listed = {}
  for _, pin in ipairs(list) do
    listed[pins.payload(pin).name] = true
  end
  for _, name in ipairs(self:sorted(names)) do
    local id = name:match("^[^.]+") -- none: a .incoming-* file of a pin
    local undoable = id ~= nil and dir == pins.TRASH_DIR and self.trashIds[id]
    if id ~= nil and not listed[name] and not undoable and name:sub(1, 5) ~= "note-" then
      table.insert(work.files, { id = id, name = name, rel = dir .. "/" .. name })
    end
  end
  return true
end

-- What comes before the first move: the folder and the copy of pins.json.v1.
function M:prepareRecovery(work)
  local hasLegacy = not self:isMissing(M.LEGACY_COPY)
  if hasLegacy or #work.files > 0 then
    local ok, err = self.deps.nc.mkdirAll(self:path(RECOVERED_DIR))
    if not ok then
      self.deps.log("mkdir failed: " .. tostring(err))
      return false
    end
  end
  work.prepared = not hasLegacy or self:keepLegacyCopy()
  return work.prepared
end

function M:moveUnlisted(work)
  for i = 1, math.min(#work.files, RECOVER_SLICE) do
    local file = work.files[i]
    if not self:move(file.rel, RECOVERED_DIR .. "/" .. file.name, "recovery") then
      return nil
    end
    work.count += 1
    if #work.ids < LOGGED_IDS then
      table.insert(work.ids, self.deps.pins.isValidId(file.id) and file.id or "not an id")
    end
  end
  work.files = table.move(work.files, RECOVER_SLICE + 1, #work.files, 1, {})
  if #work.files > 0 then
    return "moved"
  end
  if work.count > 0 then
    self.recovered = true
    local ids = table.concat(work.ids, ", ") .. (work.count > #work.ids and ", ..." or "")
    self.deps.log(work.count .. " files without a record kept in " .. RECOVERED_DIR .. "/: " .. ids)
  end
  self.unlisted = false
  return "done"
end

-- pins.json.v1 goes away at the first clean start that finds the listed texts
-- equal, and after a damage the list may miss a text that only pins.json.v1 has
-- (the migration could not write its file). So its bytes are copied too, beside
-- an earlier copy with other bytes.
function M:keepLegacyCopy()
  local bytes, err = self.deps.nc.readFile(self:path(M.LEGACY_COPY))
  if bytes == nil then
    self.deps.log("pins.json.v1 cannot be copied: " .. tostring(err))
    return false
  end
  local ok, new = self:writeCopy(RECOVERED_DIR .. "/" .. M.LEGACY_COPY, bytes)
  self.recovered = self.recovered or (ok and new)
  return ok
end

-- Writes a copy that never replaces another one: <rel>, or <rel>-2 and so on when
-- that name is taken. Returns ok, and whether it is new: the same bytes are kept
-- once.
function M:writeCopy(rel, bytes)
  for n = 1, MAX_COPIES do
    local name = n == 1 and rel or rel .. "-" .. n
    if self:isMissing(name) then
      return self:writeAtomic(name, bytes), true
    elseif self.deps.nc.readFile(self:path(name)) == bytes then
      return true, false
    end
  end
  self.deps.log("no free name for a copy: " .. rel)
  return false, false
end

function M:commit(list)
  if not self:save(list) then
    self:fail("notify.save_failed")
    return false
  end
  self.list = list
  self.order = self.deps.pins.mergeOrder(self.order, list, self.trashed)
  return true
end

-- A new text on top: its file, then the index. preview is its summary, as
-- findText gave it. When the index cannot be saved the file goes away again; if
-- that fails too the next load adopts the text.
function M:addText(id, text, preview)
  self.wantsRecovery = self.wantsRecovery or self.unlisted ~= false
  if self.unlisted or not self:canSave() then
    self:fail("notify.save_failed")
    return false
  end
  local pins = self.deps.pins
  local pin = pins.textRecord(id, math.floor(self.deps.nowMs()), text, preview)
  local file = pins.payload(pin)
  if not self:writeAtomic(file.rel, text) then
    self:fail("notify.save_failed")
    return false
  end
  if self:commit(pins.prepend(self.list, pin)) then
    return true
  end
  self:removeLogged(file.rel)
  return false
end

function M:removeLogged(rel)
  local ok, err = self.deps.nc.removeFile(self:path(rel))
  if not ok then
    self.deps.log("cleanup failed for " .. rel .. ": " .. tostring(err))
  end
  return ok
end

function M:move(from, to, what)
  local ok, err = self.deps.nc.renameFile(self:path(from), self:path(to))
  if not ok then
    self.deps.log(what .. " failed for " .. from .. ": " .. tostring(err))
  end
  return ok
end

-- True only when the host says that there is no such file. fileExists cannot
-- tell: it answers false on any error (luau_host.cpp:1551). A file renamed onto
-- itself stays as it is, and otherwise the error has the reason, without a
-- doubt about the target folder. Its text is in the user's language (main.cpp:273
-- calls setlocale), so it is compared with the one of an empty path, which POSIX
-- defines as no such file.
function M:isMissing(rel)
  local nc, file = self.deps.nc, self:path(rel)
  local there, why = nc.renameFile(file, file)
  if there then
    return false
  end
  local _, noSuchFile = nc.renameFile("", "")
  return why ~= nil and why == noSuchFile
end

-- Reading a text -------------------------------------------------------------

-- cb(bytes) or cb(nil) when the file cannot be read. Returns false, and never
-- calls cb, when the host refused the read (4 are pending already).
function M:readText(pin, cb)
  local file = self.deps.pins.payload(pin)
  return self.deps.nc.readFileAsync(self:path(file.rel), function(contents)
    cb(contents)
  end)
end

-- cb(contents) or cb(nil, why), for a job. A read the host refuses (4 are
-- pending already) is asked again at every tick, until the job expires: to take
-- it for a missing file would store a duplicate, or block the store at a load.
function M:read(ctx, rel, cb)
  if not self.deps.nc.readFileAsync(self:path(rel), ctx.guard(cb)) then
    self.refused = ctx.guard(function()
      self:read(ctx, rel, cb)
    end)
  end
end

-- Called from update().
function M:tick()
  local again = self.refused
  self.refused = nil
  if again ~= nil then
    again()
  end
end

-- cb(index, preview): where the list holds exactly `text` (nil when it does
-- not), and the summary of `text`.
function M:findText(ctx, text, cb)
  local preview = self.deps.summary(text)
  self:matchText(ctx, text, preview, function(index)
    cb(index, preview)
  end)
end

-- Compares `text` with the file of every pin of its size and summary, one per
-- callback. A file that cannot be read is not the same text.
function M:matchText(ctx, text, preview, cb)
  local pins = self.deps.pins
  local candidates = pins.candidates(self.list, #text, preview)
  local function try(at)
    local pin = candidates[at]
    if pin == nil then
      return cb(nil)
    end
    self:read(ctx, pins.payload(pin).rel, function(contents)
      if contents == text then
        return cb(pins.indexOf(self.list, pin.id))
      end
      try(at + 1)
    end)
  end
  try(1)
end

-- Delete and Undo ------------------------------------------------------------

-- Delete with pins.json as the commit point: move the file to trash/, save the
-- list without the pin, then swap memory. Returns "deleted", "removed" (the file
-- was gone, so there is nothing to undo), "missing" or "failed"; a failed attempt
-- rolls back.
function M:deletePin(id)
  local pins = self.deps.pins
  local index = pins.indexOf(self.list, id)
  if index == nil then
    return "missing"
  end
  local pin = self.list[index]
  local file = pins.payload(pin)
  local wasReserved = self.trashIds[id] == true
  self.trashIds[id] = true
  local staged = self:move(file.rel, file.staged, "delete")
  if not staged and self:isGone(file) then
    self.trashIds[id] = nil
    return self:removeRecord(id)
  end
  local rest = pins.remove(self.list, id)
  if staged and self:save(rest) then
    self.list = rest
    self.trashed[id] = { pin = pin }
    self.order = pins.mergeOrder(self.order, rest, self.trashed)
    return "deleted"
  end
  self:rollback(pin, file, staged, wasReserved)
  return "failed"
end

-- The file is in neither place. While pins.json.v1 is there, or still has to be
-- written, it may hold the text, so the answer is no.
function M:isGone(file)
  for _, rel in ipairs({ file.rel, file.staged, M.LEGACY_COPY }) do
    if not self:isMissing(rel) then
      return false
    end
  end
  return #self.pendingBackups == 0
end

function M:removeRecord(id)
  local pins = self.deps.pins
  local rest = pins.remove(self.list, id)
  if not self:save(rest) then
    self:fail("notify.delete_failed")
    return "failed"
  end
  self.deps.log("pin " .. id .. " deleted: its file was gone already")
  self.list = rest
  self.order = pins.mergeOrder(self.order, rest, self.trashed)
  return "removed"
end

-- wasReserved: the id was already staged by an earlier failed delete, whose
-- file may still sit in trash/; a rollback that moved nothing keeps that. When
-- the file cannot go back the id stays reserved and the next load moves it.
function M:rollback(pin, file, staged, wasReserved)
  self:fail("notify.delete_failed")
  if staged and not self:move(file.staged, file.rel, "delete rollback") then
    return
  end
  if staged or not wasReserved then
    self.trashIds[pin.id] = nil
  end
end

-- Undo of a delete from this session. cb("restored", "duplicate", "missing" or
-- "failed").
function M:restorePin(ctx, id, cb)
  local entry = self.trashed[id]
  if entry == nil then
    return cb("missing")
  end
  self:findCopy(ctx, entry.pin, function(index)
    self.deps.later(ctx.guard(function()
      if index ~= nil then
        self:discard(entry.pin)
        return cb("duplicate")
      end
      cb(self:putBack(entry.pin))
    end))
  end)
end

-- cb(index) of a pin with the same content as the deleted one, pinned again
-- meanwhile. The deleted text is read only when some pin could be equal.
function M:findCopy(ctx, pin, cb)
  local pins = self.deps.pins
  if pin.kind == "image" then
    return cb(pins.findSha(self.list, pin.sha256))
  elseif #pins.candidates(self.list, pin.size, pin.preview) == 0 then
    return cb(nil)
  end
  local file = pins.payload(pin)
  local staged = self.deps.nc.fileExists(self:path(file.staged))
  self:read(ctx, staged and file.staged or file.rel, function(text)
    if text == nil then
      return cb(nil)
    end
    self:matchText(ctx, text, pin.preview, cb)
  end)
end

-- The file goes back before the save, so the index never lists a pin whose file
-- is absent.
function M:putBack(pin)
  local pins, id = self.deps.pins, pin.id
  local file = pins.payload(pin)
  -- a retry after a failed rollback finds the file in its place already
  local inPlace = self.deps.nc.fileExists(self:path(file.rel)) or self:move(file.staged, file.rel, "restore")
  if not inPlace then
    self:fail("notify.restore_failed")
    return "failed"
  end
  local list = pins.insertAt(self.list, pin, pins.slotOf(self.order, self.trashed, id) or 1)
  if not self:save(list) then
    self:move(file.rel, file.staged, "restore rollback")
    self:fail("notify.restore_failed")
    return "failed"
  end
  self.list = list
  self.trashed[id] = nil
  self.trashIds[id] = nil
  return "restored"
end

-- Forgets a deleted pin whose content is pinned again; removal is best effort.
-- Its file is in trash/, or in its folder when an Undo and its rollback failed:
-- left there, a later start would adopt the text a second time. The file has the
-- id in its name, so it is never the one of a pin with another id.
function M:discard(pin)
  local pins = self.deps.pins
  local file = pins.payload(pin)
  self.order = (pins.remove(self.order, pin.id))
  if self.deps.nc.fileExists(self:path(file.staged)) then
    self:removeLogged(file.staged)
  end
  if pins.indexOf(self.list, pin.id) == nil and self.deps.nc.fileExists(self:path(file.rel)) then
    self:removeLogged(file.rel)
  end
  self.trashed[pin.id] = nil
  self.trashIds[pin.id] = nil
end

-- Load -------------------------------------------------------------------------
-- The load at start. cb() when done, also when the store ends up blocked.
function M:load(ctx, cb)
  self.trashed, self.order = {}, {}
  self.deps.loader.begin(self, { ctx = ctx, cb = cb, purge = true })
end

-- The load after an interrupted job: the disk is the truth, what memory says is
-- not. The deletes that can still be undone are kept, so trash/ is not purged.
function M:reload(ctx, cb)
  self.deps.loader.begin(self, { ctx = ctx, cb = cb, purge = false })
end

-- Nothing is read, written or shown any more until the next start.
function M:block()
  self.blocked, self.loaded = true, false
  self.list, self.order, self.trashed = {}, {}, {}
end

-- The names in a folder as a set, or nil when it cannot be listed.
function M:listSet(rel)
  local names, err = self.deps.nc.listDir(self:path(rel))
  if names == nil then
    self.deps.log("listing of " .. rel .. "/ failed: " .. tostring(err))
    return nil
  end
  local set = {}
  for _, name in ipairs(names) do
    set[name] = true
  end
  return set
end

function M:sorted(set)
  local names = {}
  for name in pairs(set) do
    table.insert(names, name)
  end
  table.sort(names)
  return names
end

return M
