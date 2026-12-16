--!nonstrict
-- Pinboard service: owns the store of pinned clipboard items and publishes one
-- state snapshot for the panel and widget (other tickets).
--
-- Published state (noctalia.state):
--   pinboard.snapshot  { rev, ready, blocked, imagesSupported, count, pins }
--     pins are the records of the index (lib/pins.luau): a text has its size and
--     its summary here, never the whole text.
--     rev continues from the previous snapshot in this Noctalia session (the
--     state store outlives a plugin reload) and restarts at 1 after a restart.
--     ready is false until the startup job (load, reconcile, cleanup) is done.
--     blocked: the pinned items could not be read, so none is listed or saved.
--   pinboard.count  a plain number, the widget's counter: the pin count, set
--     only once ready. The host has no partial read of a state value, so the
--     widget watches this key and never decodes the whole snapshot. A reload
--     leaves the previous value in place until the new service is ready.
--
--   pinboard.search = { query, seq, src }  the panel's search over the full
--     texts; a newer request replaces the one before, an empty query stops it.
--   pinboard.search_result = { src, req, rev, ids, partial }  its answer: src and req echo
--     the request, rev is the snapshot the ids belong to (lib/search.luau).
--
-- Commands (all serialised through one FIFO queue):
--   noctalia msg plugin torvaldz/pinboard:service all pin
--   noctalia msg plugin torvaldz/pinboard:service all delete <id>
--   noctalia msg plugin torvaldz/pinboard:service all copy <id>
--   noctalia msg plugin torvaldz/pinboard:service all restore <id>
--   noctalia msg plugin torvaldz/pinboard:service all move <id> before:<anchor-id>
--   noctalia msg plugin torvaldz/pinboard:service all move <id> after:<anchor-id>
--   noctalia msg plugin torvaldz/pinboard:service all pin-history <entry-id>
--   noctalia msg plugin torvaldz/pinboard:service all dump
--   pinboard.cmd = { action = "pin" | "pin-history" | "delete" | "copy" | "restore" | "move"
--                              | "dump",
--                    id = "<id>" (for pin-history: the native history entry id), arg = "before:<id>" | "after:<id>" (move only),
--                    seq = n, src = "panel" | "widget" }
--     (from the UI entries). The channel is best effort, at most once per set:
--     the host delivers one set to each watcher once, so every command runs
--     and none is deduplicated. A command already in the store when the
--     service starts is not replayed. seq only matches the answer of a verb
--     that expects one (note-new, note-open); src names the writer.
--   A delete raises a notification with an Undo button that sends restore.
--   pin-history <entry-id> pins the text of one entry of Noctalia's clipboard
--     history (ids: noctalia msg clipboard-list). It needs a Noctalia that has
--     noctalia.clipboardEntryText; without it the answer is one notification.
--     It starts no process and writes only the store. The native id is used
--     for the read only, the pinned item gets its own id.
--
-- NoteCards (the same queue, one more store):
--   pinboard.notes  { rev, ready, blocked, count, notes = [{ id, title, preview,
--     color, created, updated, seq }] }  summaries only: a full body never
--     travels on this key. blocked means read-only (something could not be read).
--   pinboard.cmd note verbs (from the panel; only note-new and note-open need the writer's seq):
--     note-new <id>     reserve an id for a card that is not written yet
--     note-open <id>    answer with the card's body
--     note-delete <id>, note-restore <id>, note-export <id>,
--     note-move <id> (before|after):<id>, note-export-all
--     note-new and note-open are answered on pinboard.note_body
--     { id, src, req, body, seq } | { id, src, req, refused = "limit" | "blocked" }
--     | { id, src, req, missing = true }, where src and req echo the request.
--     Over IPC only the verbs without an answer work (IPC carries no seq).
--   pinboard.note_save { id, title, body, color, create, seq, src } the panel's
--     autosave, best effort like the command key: every save runs, and a save
--     that repeats the stored card writes nothing. A save set before a command
--     is handled before it: state.set notifies synchronously into the service's
--     one mailbox, and every event pushes onto the FIFO queue in that order
--     (noctalia-v5 v5.7.0, luau_host.cpp:3260-3262, plugin_state_store.cpp:12-30,
--     script_runtime.cpp:639-646, 717-760).
--   noctalia msg plugin torvaldz/pinboard:service all note-export-all
--   noctalia msg plugin torvaldz/pinboard:service all note-from-selection
--     a new NoteCard from the primary selection, at the top of the notes board
--
-- Logic lives in lib/*.luau as injected leaves so it can be tested under the
-- luau CLI; this file only wires them to the host.

local pins = require("./lib/pins.luau")
local clip = require("./lib/clipboard.luau")
local view = require("./lib/view.luau")
local Queue = require("./lib/queue.luau")
local Storage = require("./lib/storage.luau")
local storageLoad = require("./lib/storage_load.luau")
local capture = require("./lib/capture.luau")
local Search = require("./lib/search.luau")
local notes = require("./lib/notes.luau")
local NotesStore = require("./lib/notes_store.luau")
local export = require("./lib/export.luau")
local selection = require("./lib/selection.luau")
local NoteJobs = require("./lib/note_jobs.luau")

local SNAPSHOT_KEY = "pinboard.snapshot"
local CMD_KEY = "pinboard.cmd"
local NOTES_KEY = "pinboard.notes"
local NOTE_BODY_KEY = "pinboard.note_body"
local NOTE_SAVE_KEY = "pinboard.note_save"
local COUNT_KEY = "pinboard.count"
local SEARCH_KEY = "pinboard.search"
local SEARCH_RESULT_KEY = "pinboard.search_result"
-- The src of the bar widget's pin command; only its pins get a success notification.
local WIDGET_SRC = "widget"
local MAX_JOB_MS = 60000
local WATCHDOG_TICK_MS = 1000

local previous = noctalia.state.get(SNAPSHOT_KEY)
local rev = type(previous) == "table" and tonumber(previous.rev) or 0
local ready = false
-- Capturing an image needs wl-paste, copying one back needs wl-copy.
local imagesSupported = noctalia.commandExists("wl-paste") and noctalia.commandExists("wl-copy")
local store = nil
local notesStore = nil
local previousNotes = noctalia.state.get(NOTES_KEY)
local notesRev = type(previousNotes) == "table" and tonumber(previousNotes.rev) or 0
local notesReady = false

-- options (optional): the host's notification options, e.g. action buttons.
local function notify(key, subst, isError, options)
  local send = isError and noctalia.notifyError or noctalia.notify
  send(noctalia.tr("notify.title"), noctalia.tr(key, subst), options)
end

-- Runs outside the job queue: it only reads, and a change of the list starts it
-- over (publish).
local search = Search.new({
  list = function()
    return store ~= nil and store.list or {}
  end,
  rev = function()
    return rev
  end,
  read = function(pin, cb)
    return store:readText(pin, cb)
  end,
  answer = function(result)
    noctalia.state.set(SEARCH_RESULT_KEY, result)
  end,
  now = noctalia.nowMs,
  log = noctalia.log,
})

-- One publish per completed operation; every publish writes one log line.
local function publish()
  rev += 1
  local list = store ~= nil and store.list or {}
  local blocked = ready and (store == nil or store.blocked)
  noctalia.state.set(SNAPSHOT_KEY, {
    rev = rev,
    ready = ready,
    blocked = blocked,
    imagesSupported = imagesSupported,
    count = #list,
    pins = list,
  })
  if ready then
    noctalia.state.set(COUNT_KEY, #list)
  end
  noctalia.log(
    string.format(
      "publish rev=%d ready=%s blocked=%s imagesSupported=%s count=%d",
      rev,
      tostring(ready),
      tostring(blocked),
      tostring(imagesSupported),
      #list
    )
  )
  search:listChanged()
end

-- Summaries of the held cards. No store (no data dir) is the error state.
local function publishNotes()
  notesRev += 1
  local list = notesStore ~= nil and notesStore:summaries() or {}
  local blocked = notesStore == nil or notesStore.blocked
  noctalia.state.set(NOTES_KEY, { rev = notesRev, ready = notesReady, blocked = blocked, count = #list, notes = list })
  noctalia.log(
    string.format("publish notes rev=%d ready=%s blocked=%s count=%d", notesRev, tostring(notesReady), tostring(blocked), #list)
  )
end

-- Ids also carry the clock, and newId skips taken ids, so a weak seed is harmless.
math.randomseed(math.floor(noctalia.nowMs()) % 2147483647)

local function random32()
  return math.random(0, 0xFFFF) * 65536 + math.random(0, 0xFFFF)
end

-- later(fn) runs fn in a host callback of its own. The host gives one callback
-- 25 ms of thread CPU (luau_host.cpp:4009-4015, script_runtime.cpp:54), so work
-- that does not fit continues in a fresh one. The service sets a private state
-- key and watches it itself: state.set notifies every watcher of the plugin,
-- the setter's own runtime included, and never skips an equal value
-- (plugin_state_store.cpp:12-30; luau_host.cpp:3260-3262 stateSet), each
-- notification is one event in the runtime's FIFO mailbox
-- (script_runtime.cpp:639-646, 717-760), and each event runs under its own
-- kCallBudget (script_runtime.cpp:843-850; luau_host.cpp:3500-3520, 4045-4048).
-- One event runs one function, the oldest; update() runs one too, for an event
-- the mailbox dropped (script_runtime.cpp:509-528), and an event that finds
-- none left does nothing.
local LATER_KEY = "pinboard.later"
local waiting = {}
local kicks = 0

local function later(fn)
  table.insert(waiting, fn)
  kicks += 1
  noctalia.state.set(LATER_KEY, { n = kicks })
end

local function runLater()
  local fn = table.remove(waiting, 1)
  if fn ~= nil then
    fn()
  end
end

noctalia.state.watch(LATER_KEY, runLater)

local deps = nil

local function startStore()
  local dir, err = noctalia.pluginDataDir()
  if dir == nil then
    noctalia.log("no data dir: " .. tostring(err))
    notify("notify.save_failed", nil, true)
    return false
  end
  store = Storage.new({
    nc = noctalia,
    pins = pins,
    loader = storageLoad,
    clip = clip,
    summary = view.summaryPreview,
    dir = dir,
    nowMs = noctalia.nowMs,
    log = noctalia.log,
    notify = notify,
    later = later,
  })
  notesStore = NotesStore.new({ nc = noctalia, notes = notes, dir = dir, nowMs = noctalia.nowMs, log = noctalia.log, notify = notify })
  deps = {
    nc = noctalia,
    st = store,
    pins = pins,
    clip = clip,
    rand = random32,
    notify = notify,
    publish = publish,
    later = later,
    flags = {},
  }
  return true
end

-- The job that loads the store: method is "load" at start, "reload" later.
local LOAD_JOB = "load"

local function loadJob(method)
  return function(ctx)
    store[method](store, ctx, function()
      ready = true
      publish()
      ctx.done()
    end)
  end
end

local queue

-- A job that threw, was stopped by the host's CPU budget or expired may have
-- changed the disk and not the list in memory: the user is told, and the store
-- is read again before any other job. A load that fails is not tried again, the
-- same file would stop it again: the store is blocked.
local function onJobFailed(name)
  if name == LOAD_JOB then
    store:block()
    ready = true
    publish()
    notify("notify.store_unreadable", nil, true)
    return
  end
  notify("notify.operation_failed", nil, true)
  if not store.blocked then
    queue:pushFront(loadJob("reload"), LOAD_JOB)
  end
end

queue = Queue.new({
  now = noctalia.nowMs,
  log = noctalia.log,
  later = later,
  onFail = onJobFailed,
  maxJobMs = MAX_JOB_MS,
})

local UNDO_ACTION = "undo"
local COPY_TIMEOUT_MS = 5000

-- Every delete (panel, IPC, widget) raises the same Undo notification.
local function notifyDeleted(id)
  notify("notify.deleted", nil, false, {
    actions = { { id = UNDO_ACTION, label = noctalia.tr("notify.undo") } },
    onAction = "onPinboardNotifyAction",
    context = id,
  })
end

local function deleteJob(id)
  return function(ctx)
    local outcome = store:deletePin(id)
    if outcome == "deleted" and ctx.alive() then
      publish()
      notifyDeleted(id)
    elseif outcome == "removed" and ctx.alive() then
      publish()
    elseif outcome == "missing" then
      noctalia.log("delete: unknown id " .. id)
    end
    ctx.done()
  end
end

local function moveJob(cmd)
  return function(ctx)
    local list, changed = pins.move(store.list, cmd.id, cmd.anchor, cmd.place)
    if changed and store:commit(list) and ctx.alive() then
      publish()
    end
    ctx.done()
  end
end

local function restoreJob(id)
  return function(ctx)
    store:restorePin(ctx, id, function(outcome)
      if outcome == "restored" then
        publish()
      elseif outcome == "missing" then
        notify("notify.restore_failed", nil, true)
      elseif outcome == "duplicate" then
        noctalia.log("restore: " .. id .. " was pinned again, nothing to restore")
      end
      ctx.done()
    end)
  end
end

local function copyFailed(ctx)
  notify("notify.copy_failed", nil, true)
  ctx.done()
end

-- A timeout is a failure: the host kills the whole process group on timeout,
-- so wl-copy is no longer serving the selection.
local function onImageCopied(ctx, res)
  if res.timedOut then
    noctalia.log("copy: wl-copy timed out and was killed, the clipboard is not set")
    return copyFailed(ctx)
  end
  if res.exitCode ~= 0 then
    return copyFailed(ctx)
  end
  ctx.done()
end

local function copyImage(ctx, pin)
  if not noctalia.commandExists("wl-copy") then
    return copyFailed(ctx)
  end
  local cmd = clip.copyFromFileCmd(pin.mime, store:path(pin.file))
  local started = noctalia.runAsync(cmd, ctx.guard(function(res)
    onImageCopied(ctx, res)
  end), COPY_TIMEOUT_MS)
  if not started then
    copyFailed(ctx)
  end
end

local function copyText(ctx, pin)
  local started = store:readText(pin, ctx.guard(function(text)
    if text == nil or #text ~= pin.size then -- gone, or changed by hand
      return copyFailed(ctx)
    end
    if not noctalia.copyToClipboard(text, "text/plain") then
      return copyFailed(ctx)
    end
    ctx.done()
  end))
  if not started then
    copyFailed(ctx)
  end
end

local function copyJob(id)
  return function(ctx)
    local index = pins.indexOf(store.list, id)
    if index == nil then
      noctalia.log("copy: unknown id " .. id)
      return ctx.done()
    end
    local pin = store.list[index]
    if pin.kind == "text" then
      return copyText(ctx, pin)
    end
    copyImage(ctx, pin)
  end
end

-- A pin from the bar widget confirms itself: the widget shows no list. Panel
-- and IPC pins stay silent. capture.run publishes exactly once on success, a
-- new pin or a duplicate moved to the top, so the notification rides on that
-- publish and a failure gives only its own error.
local function pinJob(src)
  return function(ctx)
    local d = deps
    if src == WIDGET_SRC then
      d = {}
      for key, value in pairs(deps) do
        d[key] = value
      end
      d.publish = function()
        publish()
        notify("notify.pinned")
      end
    end
    capture.run(ctx, d)
  end
end

-- Pins the text of one entry of Noctalia's native clipboard history. Like a
-- panel or IPC pin it raises no success notification: only the widget's pin
-- confirms itself (#8).
local function historyPinJob(entryId)
  return function(ctx)
    capture.runEntry(ctx, deps, entryId)
  end
end

-- The published notes, read back like the snapshot.
local function dumpNotes()
  local published = noctalia.state.get(NOTES_KEY)
  if type(published) ~= "table" then
    noctalia.log("dump notes: nothing published")
    return
  end
  local ids = {}
  for i, summary in ipairs(published.notes or {}) do
    ids[i] = summary.id
  end
  noctalia.log(
    string.format(
      "dump notes rev=%d ready=%s blocked=%s count=%d ids=%s",
      published.rev,
      tostring(published.ready),
      tostring(published.blocked),
      published.count,
      table.concat(ids, ",")
    )
  )
end

-- Reads the published snapshot back, so what a client would see is what is logged.
local function dump()
  local snap = noctalia.state.get(SNAPSHOT_KEY)
  if type(snap) ~= "table" then
    noctalia.log("dump: no snapshot")
    return
  end
  local ids = {}
  for i, pin in ipairs(snap.pins or {}) do
    ids[i] = pin.id
  end
  local limit = clip.formatMb(clip.imageLimitBytes(noctalia.getConfig("max_image_mb")))
  noctalia.log(
    string.format(
      "dump rev=%d ready=%s imagesSupported=%s count=%d ids=%s limit=%sMB",
      snap.rev,
      tostring(snap.ready),
      tostring(snap.imagesSupported),
      snap.count,
      table.concat(ids, ","),
      limit
    )
  )
  dumpNotes()
end

-- NoteCards ---------------------------------------------------------------

local UNDO_NOTE_ACTION = "undo_note"

local function notifyNoteDeleted(id)
  notify("notify.note_deleted", nil, false, {
    actions = { { id = UNDO_NOTE_ACTION, label = noctalia.tr("notify.undo") } },
    onAction = "onPinboardNotifyAction",
    context = id,
  })
end

-- The note verbs of the queue (lib/note_jobs.luau).
local noteJobs = NoteJobs.new({
  nc = noctalia,
  store = function()
    return notesStore
  end,
  notes = notes,
  pins = pins,
  export = export,
  selection = selection,
  rand = random32,
  notify = notify,
  notifyDeleted = notifyNoteDeleted,
  publish = publishNotes,
  later = later,
  bodyKey = NOTE_BODY_KEY,
})

-- Shared by onIpc and the pinboard.cmd watcher: one strict parser. src and seq
-- are the writer's (nil from IPC and from a notification action).
local function dispatch(action, id, arg, src, seq)
  local cmd, reason = pins.parseCommand(action, id, arg)
  if cmd == nil then
    noctalia.log("rejected command " .. tostring(action) .. ": " .. tostring(reason))
  elseif cmd.action == "dump" then
    dump()
  elseif store == nil or notesStore == nil then
    noctalia.log("command ignored: no store")
    if cmd.action == "pin" or cmd.action == "pin-history" then
      notify("notify.save_failed", nil, true)
    end
  elseif cmd.action:sub(1, 5) == "note-" then
    local job = noteJobs:job(cmd, src, seq)
    if job ~= nil then
      queue:push(job)
    end
  elseif cmd.action == "pin" then
    queue:push(pinJob(src))
  elseif cmd.action == "pin-history" then
    queue:push(historyPinJob(cmd.entryId))
  elseif cmd.action == "delete" then
    queue:push(deleteJob(cmd.id))
  elseif cmd.action == "move" then
    queue:push(moveJob(cmd))
  elseif cmd.action == "restore" then
    queue:push(restoreJob(cmd.id))
  elseif cmd.action == "copy" then
    queue:push(copyJob(cmd.id))
  end
end

-- Every command the watcher receives runs, whatever its seq: the host delivers
-- one set once, and watch sends no initial event, so a command already stored
-- when the service starts is not replayed.
noctalia.state.watch(CMD_KEY, function(cmd)
  if type(cmd) == "table" then
    dispatch(cmd.action, cmd.id, cmd.arg, cmd.src, cmd.seq)
  end
end)

local function onNoteSave(payload)
  local save, reason = notes.parseSave(payload)
  if notesStore == nil then
    noctalia.log("note save ignored: no store")
  elseif save == nil then
    noctalia.log("rejected note save: " .. tostring(reason))
    if reason == "caps" then
      notify("notify.note_too_large", nil, true)
    end
  else
    queue:push(noteJobs:saveJob(save, payload.seq))
  end
end

-- Every save runs too: the panel never resends a seq, and a repeat of the same
-- content writes nothing (notes_store applySave).
noctalia.state.watch(NOTE_SAVE_KEY, onNoteSave)

noctalia.state.watch(SEARCH_KEY, function(payload)
  search:request(payload)
end)

noctalia.setUpdateInterval(WATCHDOG_TICK_MS)
publish()
local started = startStore()
publishNotes()
if started then
  queue:push(loadJob("load"), LOAD_JOB)
  queue:push(function(ctx)
    notesStore:load(ctx, function()
      notesReady = true
      publishNotes()
      ctx.done()
    end)
  end)
else
  ready = true
  publish()
  notesReady = true
  publishNotes()
end

function update()
  queue:expire()
  if store ~= nil then
    store:tick()
    if store:takeRecoveryWish() then
      queue:push(function(ctx)
        store:recover(ctx, ctx.done)
      end, "recovery")
    end
  end
  runLater()
  search:tick()
end

function onIpc(event, payload)
  dispatch(event, pins.splitPayload(payload))
end

-- The Undo button of the delete notification.
function onPinboardNotifyAction(actionId, context)
  if actionId == UNDO_ACTION then
    dispatch("restore", context)
  elseif actionId == UNDO_NOTE_ACTION then
    dispatch("note-restore", context)
  end
end
