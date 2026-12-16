--!nonstrict
-- The load of the pinned item store (lib/storage.luau, which injects this module):
-- from what is on disk to a list in memory and a pins.json that agree.
-- The stages run in this order, each in a callback of its own, and each can be
-- repeated after a crash at any point:
--   openIndex     read and decode pins.json; a version 1 store is migrated
--   listFolders   list the folders
--   undoStaged    undo the deletes that never committed
--   checkLegacy   compare the listed texts with pins.json.v1, once it exists
--   adoptOrphans  take in the texts the index does not list
--   keepUnlisted  after a damage: move the other files without a record away
--   settle        drop the pins whose file is nowhere, clean up, save
-- `s` is the state of one load: ctx, cb, purge, list (the pins so far), names
-- (folder -> set of file names, nil when it could not be listed), changed (the
-- index must be saved), keepIndex (leave pins.json as it is), holdTexts (no
-- text may be dropped), corrupt (pins.json was damaged) and held (file name ->
-- true: a listed pin whose file is not in its place now but is safe in trash/ or
-- in pins.json.v1).
-- st is the store. Reading, writing and the list in memory are its own.
local M = {}

-- Only a version 1 store holds texts, and the only one there is has 2 KB. A
-- larger file is decoded only when its end says version 2 (the host writes the
-- keys sorted, so the version is last): one JSON decode of a large text would
-- use up the CPU budget.
local MAX_LEGACY_BYTES = 65536
local INDEX_TAIL = '"version":2}'
-- Texts written per callback by the migration.
local MIGRATE_SLICE = 50

function M.begin(st, s)
  st.loaded, st.blocked, st.skipOrphans, st.unlisted = false, false, false, false
  st.pendingBackups, st.refused = {}, nil
  st.recovered, st.wantsRecovery = false, false
  s.list, s.held, s.changed = {}, {}, false
  if not M.ensureDirs(st) then
    return M.unreadable(st, s, "data dir")
  end
  if st:isMissing(st.INDEX) then
    st.skipOrphans = true
    st:expectUnlisted()
    return M.next(st, s, M.listFolders)
  end
  st:read(s.ctx, st.INDEX, function(contents, err)
    if contents == nil then
      return M.unreadable(st, s, err)
    end
    M.openIndex(st, s, contents)
  end)
end

-- Runs one stage in a fresh callback of the load job.
function M.next(st, s, stage)
  st.deps.later(s.ctx.guard(function()
    stage(st, s)
  end))
end

function M.ensureDirs(st)
  local nc, pins = st.deps.nc, st.deps.pins
  for _, rel in ipairs({ "", pins.IMAGES_DIR, pins.TEXTS_DIR, pins.TRASH_DIR }) do
    local ok, err = nc.mkdirAll(rel == "" and st.dir or st:path(rel))
    if not ok then
      st.deps.log("mkdir failed: " .. tostring(err))
      return false
    end
  end
  return true
end

function M.unreadable(st, s, why)
  st.deps.log("pins.json unreadable: " .. tostring(why))
  st:block()
  st:fail("notify.store_unreadable")
  s.cb()
end

function M.openIndex(st, s, contents)
  if #contents > MAX_LEGACY_BYTES and contents:sub(-#INDEX_TAIL) ~= INDEX_TAIL then
    return M.unreadable(st, s, "too large and not version 2")
  end
  local pins = st.deps.pins
  -- the error of a decode can quote a text, so it is dropped, not logged
  local data = st.deps.nc.json.decode(contents)
  local legacy = type(data) == "table" and data.version == pins.LEGACY_VERSION
  local list, invalid
  if legacy then
    list, invalid = pins.decodeLegacy(data)
  else
    list, invalid = pins.decode(data)
  end
  if list == nil or invalid > 0 then
    M.quarantine(st, s, contents)
    s.changed, s.keepIndex = list ~= nil, list == nil
  end
  if legacy and list ~= nil then
    s.legacy, s.original = list, contents
    M.checkReplaced(st, contents)
    return M.next(st, s, M.migrateSlice)
  end
  s.list = list or {}
  M.next(st, s, M.listFolders)
end

-- The migration writes pins.json.v1. One that is there already is of a migration
-- that was stopped; with other bytes it is kept in recovered/ first.
function M.checkReplaced(st, contents)
  if st.unlisted or st:isMissing(st.LEGACY_COPY) then
    return
  end
  if st.deps.nc.readFile(st:path(st.LEGACY_COPY)) ~= contents then
    st:expectUnlisted(true)
  end
end

-- Moves the files without a record to recovered/, a slice per callback, then runs
-- `stage`. After a failure the load goes on, and st:write refuses every save.
function M.keepUnlisted(st, s, stage)
  M.next(st, s, function()
    local outcome = st:keepUnlisted(s.list)
    if outcome == "listed" or outcome == "moved" then
      return M.keepUnlisted(st, s, stage)
    end
    M.next(st, s, stage)
  end)
end

-- A damaged pins.json is never renamed away: its bytes are copied to
-- pins.json.corrupt-<ms> and pins.json stays until a save replaces it. While
-- the copy cannot be written, saves are held back (pendingBackups).
function M.quarantine(st, s, contents)
  st.skipOrphans = true
  s.corrupt = true
  st:expectUnlisted()
  st:queueBackup(st.INDEX .. ".corrupt-" .. string.format("%d", st.deps.nowMs()), contents)
  st:flushBackups()
end

-- Version 1 to 2: write every text, keep the original bytes as pins.json.v1,
-- then replace pins.json. Until that last rename pins.json is the version 1
-- store, and the next start does all of it again over the same files.
function M.migrateSlice(st, s)
  for i = #s.list + 1, math.min(#s.list + MIGRATE_SLICE, #s.legacy) do
    local old = s.legacy[i]
    s.list[i] = old.kind == "text" and M.migrateText(st, s, old) or old
  end
  if #s.list < #s.legacy then
    return M.next(st, s, M.migrateSlice)
  end
  M.keepUnlisted(st, s, M.commitMigration)
end

function M.migrateText(st, s, old)
  local pins = st.deps.pins
  local pin = pins.textRecord(old.id, old.created, old.text, st.deps.summary(old.text))
  if not st:writeAtomic(pins.payload(pin).rel, old.text) then
    s.holdTexts = true
  end
  return pin
end

-- After a failed write pins.json stays at version 1. The list in memory can be
-- saved by a later change, but only behind a pins.json.v1, which holds the
-- texts that have no file.
function M.commitMigration(st, s)
  st:queueBackup(st.LEGACY_COPY, s.original, true)
  if st.unlisted or not st:flushBackups() or s.holdTexts or not st:write(s.list) then
    s.keepIndex, s.holdTexts = true, true
    st:fail("notify.save_failed")
  end
  s.changed = false
  M.next(st, s, M.listFolders)
end

-- One folder per callback.
function M.listFolders(st, s)
  local pins = st.deps.pins
  local dirs = { pins.TEXTS_DIR, pins.IMAGES_DIR, pins.TRASH_DIR }
  s.names = {}
  local function list(at)
    s.names[dirs[at]] = st:listSet(dirs[at])
    M.next(st, s, at == #dirs and M.undoStaged or function()
      list(at + 1)
    end)
  end
  list(1)
end

-- A listed pin whose file is in trash/ is a delete that never reached its
-- commit point: the file goes back.
function M.undoStaged(st, s)
  local nc, pins, names = st.deps.nc, st.deps.pins, s.names
  for _, pin in ipairs(s.list) do
    local file = pins.payload(pin)
    if names.trash ~= nil and names.trash[file.name] then
      if nc.fileExists(st:path(file.rel)) then
        if st:removeLogged(file.staged) then
          names.trash[file.name] = nil
        end
      elseif st:move(file.staged, file.rel, "restore") then
        names.trash[file.name] = nil
        if names[file.dir] ~= nil then
          names[file.dir][file.name] = true
        end
      else
        s.held[file.name] = true
      end
    end
  end
  M.next(st, s, M.checkLegacy)
end

-- pins.json.v1 goes away at the first load that finds every listed text equal
-- to the one it holds. A text file never changes, so a difference is damage and
-- the original is written again. Only pins of the index are looked at: the text
-- of a pinned item deleted since the migration does not come back.
function M.checkLegacy(st, s)
  if s.original ~= nil or st:isMissing(st.LEGACY_COPY) then
    return M.adoptOrphans(st, s)
  end
  st:read(s.ctx, st.LEGACY_COPY, function(contents)
    local list = nil
    if contents ~= nil and #contents <= MAX_LEGACY_BYTES then
      list = st.deps.pins.decodeLegacy((st.deps.nc.json.decode(contents)))
    end
    if list == nil then
      st.deps.log("pins.json.v1 cannot be read: it is kept, and no text is dropped")
      s.holdTexts = true
      return M.next(st, s, M.adoptOrphans)
    end
    s.originals = {}
    for _, old in ipairs(list) do
      s.originals[old.id] = old.text
    end
    M.checkText(st, s, 1, true)
  end)
end

-- same: every text so far was equal.
function M.checkText(st, s, at, same)
  local pin = s.list[at]
  if pin == nil then
    if same and not st.skipOrphans then
      st:removeLogged(st.LEGACY_COPY)
    end
    s.originals = nil
    return M.next(st, s, M.adoptOrphans)
  end
  local original = s.originals[pin.id]
  local file = st.deps.pins.payload(pin)
  if pin.kind ~= "text" or original == nil then
    return M.checkText(st, s, at + 1, same)
  elseif s.held[file.name] then
    return M.checkText(st, s, at + 1, false)
  end
  st:read(s.ctx, file.rel, function(contents)
    if contents ~= original then
      M.repairText(st, s, file, original)
    end
    M.checkText(st, s, at + 1, same and contents == original)
  end)
end

function M.repairText(st, s, file, original)
  if not st:writeAtomic(file.rel, original) then
    s.held[file.name] = true
    return
  end
  st.deps.log("text " .. file.name .. " was damaged or missing: written again from pins.json.v1")
  if s.names.texts ~= nil then
    s.names.texts[file.name] = true
  end
end

-- The texts no index lists go on top, newest first, one read per callback.
function M.adoptOrphans(st, s)
  local names = s.names.texts
  M.putBackRemembered(st, s)
  if names == nil then
    return M.keepUnlisted(st, s, M.settle)
  end
  s.orphans = st.deps.pins.orphanTexts(s.list, st:sorted(names))
  s.adopted = {}
  M.adoptNext(st, s, 1)
end

-- A file back in its place whose pin is still remembered as deleted is an Undo
-- that was interrupted before the index: the pin returns to its old slot.
function M.putBackRemembered(st, s)
  local pins = st.deps.pins
  local hidden = table.clone(st.trashed)
  for id, entry in pairs(st.trashed) do
    local file = pins.payload(entry.pin)
    local there = s.names[file.dir]
    if there ~= nil and there[file.name] and pins.indexOf(s.list, id) == nil then
      local order = pins.mergeOrder(st.order, s.list, hidden)
      s.list = pins.insertAt(s.list, entry.pin, pins.slotOf(order, hidden, id) or 1)
      s.changed = true
      hidden[id] = nil
    end
  end
end

-- The check and the summary of a 1 MiB text do not share a callback.
function M.adoptNext(st, s, at)
  local id, pins = s.orphans[at], st.deps.pins
  if id == nil then
    s.list = table.move(s.list, 1, #s.list, #s.adopted + 1, s.adopted)
    return M.keepUnlisted(st, s, M.settle)
  end
  st:read(s.ctx, pins.payload({ id = id, kind = "text" }).rel, function(text, err)
    local verdict = text == nil and tostring(err) or st.deps.clip.acceptText(text)
    if verdict ~= "ok" then
      st.deps.log("text " .. id .. " is not in the index and stays on disk: " .. verdict)
      return M.adoptNext(st, s, at + 1)
    end
    M.next(st, s, function()
      table.insert(s.adopted, pins.textRecord(id, pins.createdOf(id), text, st.deps.summary(text)))
      s.changed = true
      st.deps.log("text " .. id .. " was not in the index: adopted")
      M.adoptNext(st, s, at + 1)
    end)
  end)
end

function M.settle(st, s)
  local lost = M.dropLost(st, s)
  M.cleanUp(st, s)
  -- with a backup still to be written the next change saves the list
  local canWrite = not s.keepIndex and #st.pendingBackups == 0
  if s.changed and canWrite and not st:write(s.list) then
    st:fail("notify.save_failed")
  end
  M.swapMemory(st, s)
  M.tellDamage(st, s)
  if lost then
    st:fail("notify.texts_missing")
  end
  M.next(st, s, function()
    s.cb()
  end)
end

-- One notification for the damage and for the files moved to recovered/.
function M.tellDamage(st, s)
  if st.recovered then
    st:tellRecovered(s.corrupt and "notify.store_corrupt_recovered" or "notify.files_recovered")
  elseif s.corrupt then
    st:fail("notify.store_corrupt")
  end
end

-- Drops the pins whose file is neither in its folder nor in trash/. Both
-- listings must say so, and a look at the file itself. Returns true when a text
-- went.
function M.dropLost(st, s)
  local pins = st.deps.pins
  local kept, lost = {}, false
  for _, pin in ipairs(s.list) do
    local file = pins.payload(pin)
    local there = s.names[file.dir]
    local safe = there == nil or there[file.name] or s.held[file.name] or s.names.trash == nil
    safe = safe or (pin.kind == "text" and s.holdTexts)
    if safe or not st:isMissing(file.rel) or not st:isMissing(file.staged) then
      table.insert(kept, pin)
    else
      st.deps.log("pin " .. pin.id .. " dropped: its file is gone")
      s.changed = true
      lost = lost or pin.kind == "text"
    end
  end
  s.list = kept
  return lost
end

-- Images without a pin and trash/ go only at a start that read the index cleanly:
-- a damaged one may have lost their pins. note-<id>.json belongs to the NoteCard
-- store, which purges its own.
function M.cleanUp(st, s)
  local pins, names = st.deps.pins, s.names
  if s.purge and names.images ~= nil and not st.skipOrphans then
    for _, name in ipairs(pins.orphans(s.list, st:sorted(names.images))) do
      st:removeLogged(pins.IMAGES_DIR .. "/" .. name)
    end
  end
  for _, name in ipairs(st:sorted(names.texts or {})) do
    if pins.isStaleTextTmp(name) then
      st:removeLogged(pins.TEXTS_DIR .. "/" .. name)
    end
  end
  for _, rel in ipairs({ st.INDEX .. ".tmp", st.LEGACY_COPY .. ".tmp" }) do
    if st.deps.nc.fileExists(st:path(rel)) then
      st:removeLogged(rel)
    end
  end
  if s.purge and names.trash ~= nil and not st.skipOrphans then
    for _, name in ipairs(st:sorted(names.trash)) do
      if not s.held[name] and name:sub(1, 5) ~= "note-" then
        st:removeLogged(pins.TRASH_DIR .. "/" .. name)
      end
    end
  end
end

-- Replaces memory with what the load found. Of the deletes remembered, the ones
-- whose file is still in trash/ and that no index lists can still be undone.
function M.swapMemory(st, s)
  local pins = st.deps.pins
  local trashed, ids = {}, {}
  for id, entry in pairs(st.trashed) do
    local staged = s.names.trash == nil or s.names.trash[pins.payload(entry.pin).name]
    if staged and pins.indexOf(s.list, id) == nil then
      trashed[id], ids[id] = entry, true
    end
  end
  st.list = s.list
  st.trashed, st.trashIds = trashed, ids
  st.order = pins.mergeOrder(st.order, s.list, trashed)
  st.loaded = true
end

return M
