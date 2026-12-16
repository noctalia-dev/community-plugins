--!nonstrict
-- The NoteCard jobs of the service: each function returns a job for the queue
-- (lib/queue.luau) that runs one note verb on the NoteCard store, answers or
-- publishes, and tells the user what failed. No requires: everything arrives in
-- deps:
--   nc, notes, pins, export, selection (the libs), rand(), later(fn),
--   store() -> the NoteCard store, publish() (the pinboard.notes key),
--   notify(key, subst, isError), notifyDeleted(id) (the Undo notification),
--   bodyKey (the state key that answers note-new and note-open).
local M = {}
M.__index = M

-- The manifest default; used when the setting reads as empty.
local DEFAULT_EXPORT_DIR = "~/Documents/Pinboard"

-- An export writes EXPORT_SLICE_CARDS cards per callback: 300 files cost 12 to
-- 14 ms in native file calls alone. A command queued meanwhile waits in `queue`
-- until the job is done.
local EXPORT_SLICE_CARDS = 50
-- The outcomes of a save that only go to the log.
local SAVE_REJECTED = { deleted = true, unknown = true, exists = true }

function M.new(deps)
  return setmetatable({ deps = deps }, M)
end

-- The answer to note-new / note-open: src and req echo the request's writer and seq.
function M:answer(req, id, fields)
  local answer = { id = id, src = req.src, req = req.seq }
  for key, value in pairs(fields) do
    answer[key] = value
  end
  self.deps.nc.state.set(self.deps.bodyKey, answer)
end

function M:reserveJob(id, req)
  return function(ctx)
    local ok, why = self.deps.store():reserve(id)
    self:answer(req, id, ok and { body = "", seq = 0 } or { refused = why })
    ctx.done()
  end
end

function M:openJob(id, req)
  return function(ctx)
    local card = self.deps.store():get(id)
    if card == nil then
      self:answer(req, id, { missing = true })
    else
      self:answer(req, id, { body = card.body, seq = self.deps.store().seqs[id] or 0 })
    end
    ctx.done()
  end
end

-- One save of the autosave. A failed write was already notified by the store.
function M:saveJob(save, seq)
  return function(ctx)
    local outcome = self.deps.store():applySave(save, seq)
    if outcome == "created" or outcome == "updated" then
      if ctx.alive() then
        self.deps.publish()
      end
    elseif outcome == "limit" then
      self.deps.notify("notify.notes_limit", { limit = self.deps.notes.MAX_CARDS }, true)
    elseif outcome == "blocked" then
      self.deps.notify("notify.notes_unreadable", nil, true)
    elseif SAVE_REJECTED[outcome] then
      self.deps.nc.log("note save for " .. save.id .. " rejected: " .. outcome)
    end
    ctx.done()
  end
end

function M:deleteJob(id)
  return function(ctx)
    local outcome = self.deps.store():delete(id)
    if outcome == "deleted" and ctx.alive() then
      self.deps.publish()
      self.deps.notifyDeleted(id)
    elseif outcome == "missing" then
      self.deps.nc.log("note-delete: unknown id " .. id)
    elseif outcome == "blocked" then
      self.deps.notify("notify.notes_unreadable", nil, true)
    end
    ctx.done()
  end
end

function M:restoreJob(id)
  return function(ctx)
    local outcome = self.deps.store():restore(id)
    if outcome == "restored" and ctx.alive() then
      self.deps.publish()
    elseif outcome == "missing" then
      self.deps.notify("notify.note_restore_failed", nil, true)
    elseif outcome == "blocked" then
      self.deps.notify("notify.notes_unreadable", nil, true)
    end
    ctx.done()
  end
end

function M:moveJob(cmd)
  return function(ctx)
    local outcome = self.deps.store():move(cmd.id, cmd.anchor, cmd.place)
    if outcome == "moved" and ctx.alive() then
      self.deps.publish()
    elseif outcome == "blocked" then
      self.deps.notify("notify.notes_unreadable", nil, true)
    end
    ctx.done()
  end
end

function M:fromSelectionJob()
  return function(ctx)
    self.deps.selection.run(ctx, {
      nc = self.deps.nc,
      notesStore = self.deps.store(),
      notes = self.deps.notes,
      pins = self.deps.pins,
      rand = self.deps.rand,
      notify = self.deps.notify,
      publishNotes = self.deps.publish,
    })
  end
end

-- Ends the export of `batch`: one notification with the total, and the failure.
function M:reportExport(batch, configured)
  if #batch.names > 0 then
    self.deps.nc.notify(self.deps.nc.tr("notify.title"), self.deps.nc.trp("notify.notes_exported", #batch.names, { dir = configured }))
  end
  if batch.failed > 0 then
    self.deps.notify("notify.notes_export_failed", { dir = configured }, true)
  end
end

-- Writes `cards` to the export folder and reports it, EXPORT_SLICE_CARDS per
-- callback, then ends the job. The cards are copied now: the ones exported are
-- those present at the start. A relative folder is refused: the host's working
-- directory is not the user's.
function M:exportCards(ctx, cards)
  local configured = self.deps.nc.getConfig("export_dir")
  if type(configured) ~= "string" or configured == "" then
    configured = DEFAULT_EXPORT_DIR
  end
  local dir = self.deps.nc.expandPath(configured)
  local items = {}
  for i, card in ipairs(cards) do
    items[i] = { title = card.title, body = card.body, fallback = "Untitled" }
  end
  local batch, err = nil, "the export folder is not an absolute path"
  if dir:sub(1, 1) == "/" then
    batch, err = self.deps.export.begin(self.deps.nc, dir, items)
  end
  if batch == nil then
    self.deps.nc.log("export failed: " .. tostring(err))
    self.deps.notify("notify.notes_export_failed", { dir = configured }, true)
    return ctx.done()
  end
  local slice
  slice = ctx.guard(function()
    if batch:step(EXPORT_SLICE_CARDS) then
      self:reportExport(batch, configured)
      return ctx.done()
    end
    self.deps.later(slice)
  end)
  slice()
end

function M:exportJob(id)
  return function(ctx)
    local card = self.deps.store():get(id)
    if card == nil then
      self.deps.nc.log("note-export: unknown id " .. id)
      return ctx.done()
    end
    self:exportCards(ctx, { card })
  end
end

function M:exportAllJob()
  return function(ctx)
    local cards = self.deps.store():ordered()
    if #cards == 0 then
      self.deps.nc.log("note-export-all: no NoteCards")
      return ctx.done()
    end
    self:exportCards(ctx, cards)
  end
end

-- The job of a parsed note command, or nil when it has none. note-new and
-- note-open are answered to a writer: they need its src and seq,
-- which IPC does not carry.
function M:job(cmd, src, seq)
  local action = cmd.action
  local req = { src = src or "", seq = seq }
  if (action == "note-new" or action == "note-open") and seq == nil then
    self.deps.nc.log("rejected command " .. action .. ": it needs the writer's seq")
    return nil
  elseif action == "note-new" then
    return self:reserveJob(cmd.id, req)
  elseif action == "note-open" then
    return self:openJob(cmd.id, req)
  elseif action == "note-delete" then
    return self:deleteJob(cmd.id)
  elseif action == "note-restore" then
    return self:restoreJob(cmd.id)
  elseif action == "note-move" then
    return self:moveJob(cmd)
  elseif action == "note-export" then
    return self:exportJob(cmd.id)
  elseif action == "note-from-selection" then
    return self:fromSelectionJob()
  end
  return self:exportAllJob()
end

return M
