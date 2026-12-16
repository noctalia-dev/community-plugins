--!nonstrict
-- Pin job: reads the clipboard through wl-paste into a temp file, applies the
-- size and text rules, dedups, then commits and publishes exactly once. Runs
-- inside a queue job (ctx); every async callback goes through ctx.guard and
-- every exit path removes its .incoming-* files.
-- d: nc, st (storage), pins, clip, rand, notify(key, subst, isError),
--    publish(), flags (service-lifetime notices), later(fn) (fn in a fresh
--    host callback).
local M = {}

local TIMEOUT = { list = 2000, text = 5000, image = 30000, sha = 10000 }

local TEXT_VERDICT = {
  empty = { "notify.empty", false },
  too_large = { "notify.text_too_large", true },
  not_utf8 = { "notify.text_not_utf8", true },
}

local function incomingFiles(job)
  local id = job.id
  if id == nil then
    return {}
  end
  local base = job.d.st:path("images/.incoming-" .. id)
  return { base, base .. ".txt" }
end

local function cleanup(job)
  local nc = job.d.nc
  for _, path in ipairs(incomingFiles(job)) do
    if nc.fileExists(path) then
      nc.removeFile(path)
    end
  end
end

-- Ends the job: optional notification, temp files removed, ctx.done().
local function finish(job, key, subst, isError)
  if key ~= nil then
    job.d.notify(key, subst, isError == true)
  end
  cleanup(job)
  job.ctx.done()
end

local function failed(job)
  finish(job, "notify.capture_failed", nil, true)
end

local function commandFailed(res)
  return res.exitCode ~= 0 or res.timedOut == true
end

-- saved: the store has the change (a refused one was notified by the store).
-- One publish per change.
local function endSaved(job, saved)
  if not saved then
    return finish(job)
  end
  cleanup(job)
  job.d.publish()
  job.ctx.done()
end

-- renamed: an image file to remove again when the commit fails.
local function commitAndPublish(job, newList, renamed)
  local d = job.d
  if not job.ctx.alive() then
    return
  end
  local saved = d.st:commit(newList)
  if not saved and renamed ~= nil then
    d.nc.removeFile(d.st:path(renamed))
  end
  endSaved(job, saved)
end

-- True, with the job ended, when a new pin would pass the limit. Asked after the
-- dedup: a duplicate only moves.
local function overLimit(job)
  local limit = job.d.pins.MAX_PINS
  if #job.d.st.list < limit then
    return false
  end
  finish(job, "notify.pins_limit", { limit = limit }, true)
  return true
end

local function newId(job)
  local d = job.d
  job.id = d.pins.newId(d.nc.nowMs(), d.rand, d.pins.takenSet(d.st.list, d.st.trashIds))
  return job.id
end

-- The last step of a text pin. index: where the same text already is, or nil;
-- preview: the summary of the text.
local function storeText(job, text, index, preview)
  local d = job.d
  if index ~= nil then
    return commitAndPublish(job, d.pins.moveToTop(d.st.list, index))
  end
  if overLimit(job) then
    return
  end
  local id = job.id or newId(job)
  if id == nil then
    return failed(job)
  end
  endSaved(job, d.st:addText(id, text, preview))
end

-- The check, the search for the same text and the commit each run in a callback
-- of their own: together they would not fit one CPU budget for a 1 MiB text.
local function ingestText(job, text)
  local d, ctx = job.d, job.ctx
  local verdict = d.clip.acceptText(text)
  if verdict ~= "ok" then
    local rule = TEXT_VERDICT[verdict]
    return finish(job, rule[1], nil, rule[2])
  end
  d.later(ctx.guard(function()
    d.st:findText(ctx, text, function(index, preview)
      d.later(ctx.guard(function()
        storeText(job, text, index, preview)
      end))
    end)
  end))
end

local function readText(job, path)
  local nc, ctx = job.d.nc, job.ctx
  local info = nc.fileInfo(path)
  if info == nil then
    return failed(job)
  end
  if info.size > job.d.clip.MAX_TEXT_BYTES then
    return finish(job, "notify.text_too_large", nil, true)
  end
  local started = nc.readFileAsync(path, ctx.guard(function(contents)
    if contents == nil then
      return failed(job)
    end
    ingestText(job, contents)
  end))
  if not started then
    failed(job)
  end
end

local function captureText(job, mime)
  local d = job.d
  if newId(job) == nil then
    return failed(job)
  end
  local path = d.st:path("images/.incoming-" .. job.id .. ".txt")
  local started = d.nc.runAsync(d.clip.pasteToFileCmd("text", mime, path), job.ctx.guard(function(res)
    if commandFailed(res) then
      return failed(job)
    end
    readText(job, path)
  end), TIMEOUT.text)
  if not started then
    failed(job)
  end
end

-- Dedup by sha256, else move the temp file to images/<id>.<ext> and add it.
local function storeImage(job, path, ext, size, sha)
  local d = job.d
  local index = d.pins.findSha(d.st.list, sha)
  if index ~= nil then
    return commitAndPublish(job, d.pins.moveToTop(d.st.list, index))
  end
  if overLimit(job) then
    return
  end
  local rel = d.pins.imageFile(job.id, ext)
  if not d.nc.renameFile(path, d.st:path(rel)) then
    return failed(job)
  end
  local pin = {
    id = job.id,
    kind = "image",
    file = rel,
    mime = d.pins.EXT_MIME[ext],
    size = size,
    sha256 = sha,
    created = math.floor(d.nc.nowMs()),
  }
  commitAndPublish(job, d.pins.prepend(d.st.list, pin), rel)
end

local function hashImage(job, path, ext, size)
  local d = job.d
  local started = d.nc.runAsync({ "sha256sum", path }, job.ctx.guard(function(res)
    local sha = not commandFailed(res) and d.clip.parseSha256(res.stdout) or nil
    if sha == nil then
      return failed(job)
    end
    storeImage(job, path, ext, size, sha)
  end), TIMEOUT.sha)
  if not started then
    failed(job)
  end
end

local function checkImage(job, path, ext, limit)
  local d = job.d
  local info = d.nc.fileInfo(path)
  if info == nil then
    return failed(job)
  elseif info.size == 0 then
    return finish(job, "notify.empty")
  elseif d.clip.exceedsLimit(info.size, limit) then
    local subst = { size = d.clip.formatMb(info.size), limit = d.clip.formatMb(limit) }
    return finish(job, "notify.too_large", subst, true)
  end
  hashImage(job, path, ext, info.size)
end

local function captureImage(job, mime, ext)
  local d = job.d
  if newId(job) == nil then
    return failed(job)
  end
  local path = d.st:path("images/.incoming-" .. job.id)
  local limit = d.clip.imageLimitBytes(d.nc.getConfig("max_image_mb"))
  local started = d.nc.runAsync(d.clip.pasteToFileCmd("image", mime, path), job.ctx.guard(function(res)
    if commandFailed(res) then
      return failed(job)
    end
    checkImage(job, path, ext, limit)
  end), TIMEOUT.image)
  if not started then
    failed(job)
  end
end

local function fallback(job)
  local d = job.d
  if not d.flags.noWlNoticed then
    d.flags.noWlNoticed = true
    d.notify("notify.no_wl_clipboard", nil, false)
  end
  ingestText(job, d.nc.clipboardText())
end

local function handle(job, decision)
  local outcome = decision.outcome
  if outcome == "text" then
    captureText(job, decision.mime)
  elseif outcome == "image" then
    captureImage(job, decision.mime, decision.ext)
  elseif outcome == "empty" then
    finish(job, "notify.empty")
  elseif outcome == "nothing" then
    finish(job, "notify.nothing_pinnable")
  elseif outcome == "fallback" then
    fallback(job)
  else
    failed(job)
  end
end

function M.run(ctx, d)
  local job = { ctx = ctx, d = d }
  local hasWlPaste = d.nc.commandExists("wl-paste")
  if not hasWlPaste then
    return handle(job, d.clip.decide(false, nil))
  end
  local started = d.nc.runAsync({ "wl-paste", "--list-types" }, ctx.guard(function(res)
    handle(job, d.clip.decide(true, res))
  end), TIMEOUT.list)
  if not started then
    handle(job, d.clip.decide(true, { ok = false }))
  end
end

-- Pins the text of one entry of Noctalia's clipboard history. entryId is the
-- native storage id: it is used for the read and the log line only. The pinned
-- item gets its own id from newId, and job.id (which names the .incoming-*
-- paths) is never set from it. The API is optional (the panel detects it too): a host
-- without it answers with one notification, never with a silent failure.
function M.runEntry(ctx, d, entryId)
  local job = { ctx = ctx, d = d }
  local read = d.nc.clipboardEntryText
  if read == nil then
    return finish(job, "notify.history_unavailable", nil, true)
  end
  local started = read(entryId, ctx.guard(function(text, err)
    if text == nil then
      d.nc.log("history entry " .. entryId .. " not read: " .. tostring(err))
      return finish(job, "notify.history_read_failed", nil, true)
    end
    ingestText(job, text)
  end))
  if not started then
    d.nc.log("history entry " .. entryId .. " not read: the read queue is full")
    finish(job, "notify.history_read_failed", nil, true)
  end
end

return M
