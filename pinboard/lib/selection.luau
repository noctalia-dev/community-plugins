--!nonstrict
-- Primary selection job: reads the primary selection through wl-paste and
-- creates one NoteCard from it, at the top of the notes board. Runs inside a
-- queue job (ctx); the async callback goes through ctx.guard and every exit path ends in
-- ctx.done().
-- d: nc, notesStore, notes, pins, rand, notify(key, subst, isError),
--    publishNotes().
local M = {}

-- The selection is stored byte for byte, but the host trims trailing \n and \r
-- from a command's stdout (noctalia-v5 v5.7.0, system/process.cpp:84-88, :588).
-- printf adds a last byte that is never a line ending, so nothing is trimmed;
-- read() removes it again. wl-paste copies through a child it waits for before
-- it exits, so printf always writes last, and && skips it when wl-paste fails.
-- The string is a constant run by /bin/sh -c (luau_host.cpp:302-307): no
-- selection text ever reaches a shell.
M.SENTINEL = "."
M.COMMAND = "wl-paste --primary --no-newline && printf " .. M.SENTINEL
M.TIMEOUT_MS = 5000

-- What wl-paste prints on stderr for an empty selection (the rule clip.decide uses).
local NOTHING_COPIED = "Nothing is copied"

local function hasNul(s)
  return s:find("\0", 1, true) ~= nil
end

-- Classifies a command result. Returns "ok", text, or one of "empty",
-- "too_large", "not_text", "failed". Order: timeout, exit code, truncated,
-- sentinel, size, empty, text. A truncated stdout lost its tail, sentinel
-- included, and means the selection was over the host's capture limit.
function M.read(result, maxBytes)
  if result == nil or result.ok == false or result.timedOut then
    return "failed"
  end
  if result.exitCode ~= 0 then
    if (result.stderr or ""):find(NOTHING_COPIED, 1, true) then
      return "empty"
    end
    return "failed"
  end
  if result.stdoutTruncated then
    return "too_large"
  end
  local stdout = result.stdout
  if type(stdout) ~= "string" or stdout:sub(-#M.SENTINEL) ~= M.SENTINEL then
    return "failed"
  end
  local text = stdout:sub(1, #stdout - #M.SENTINEL)
  if #text > maxBytes then
    return "too_large"
  elseif not text:find("%S") then
    return "empty"
  elseif hasNul(text) or utf8.len(text) == nil then
    return "not_text"
  end
  return "ok", text
end

local VERDICTS = {
  empty = { "notify.selection_empty", false },
  too_large = { "notify.selection_too_large", true },
  not_text = { "notify.selection_not_text", true },
  failed = { "notify.selection_failed", true },
}

-- Every id a new card must avoid: tombstones and placeholders included, and
-- the ones note-new handed out.
local function takenIds(store)
  local taken = {}
  for _, entry in ipairs(store.full) do
    taken[entry.id] = true
  end
  for id in pairs(store.reserved) do
    taken[id] = true
  end
  return taken
end

local function create(ctx, d, text)
  local nc = d.nc
  local id = d.pins.newId(nc.nowMs(), d.rand, takenIds(d.notesStore))
  if id == nil then
    nc.log("note-from-selection: no free id")
    return d.notify("notify.save_failed", nil, true)
  end
  local now = math.floor(nc.nowMs())
  local card = {
    id = id,
    title = d.notes.titleFrom(text),
    body = text,
    color = d.notes.DEFAULT_COLOR,
    created = now,
    updated = now,
  }
  local outcome = d.notesStore:create(card, 1)
  if outcome == "created" then
    if ctx.alive() then
      d.publishNotes()
      d.notify("notify.note_from_selection", nil, false)
    end
  elseif outcome == "limit" then
    d.notify("notify.notes_limit", { limit = d.notes.MAX_CARDS }, true)
  elseif outcome == "blocked" then
    d.notify("notify.notes_unreadable", nil, true)
  elseif outcome == "exists" then
    nc.log("note-from-selection: id " .. id .. " is taken")
    d.notify("notify.save_failed", nil, true)
  end
  -- "failed": the store already notified it
end

local function onResult(ctx, d, result)
  local verdict, text = M.read(result, d.notes.MAX_BODY_BYTES)
  if verdict == "ok" then
    create(ctx, d, text)
  else
    local rule = VERDICTS[verdict]
    local subst = verdict == "too_large" and { limit = d.notes.MAX_BODY_BYTES // 1024 } or nil
    d.notify(rule[1], subst, rule[2])
  end
  ctx.done()
end

function M.run(ctx, d)
  -- No clipboardText() fallback: that is the clipboard, not the primary selection.
  if not d.nc.commandExists("wl-paste") then
    d.notify("notify.selection_no_wl_paste", nil, false)
    return ctx.done()
  end
  local started = d.nc.runAsync(M.COMMAND, ctx.guard(function(result)
    onResult(ctx, d, result)
  end), M.TIMEOUT_MS)
  if not started then
    onResult(ctx, d, nil)
  end
end

return M
