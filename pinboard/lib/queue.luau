--!nonstrict
-- FIFO job queue: one job runs at a time, and each job starts in a host
-- callback of its own, so no two jobs share one CPU budget. A job is a
-- function(ctx) with
--   ctx.done()     end the job (idempotent)
--   ctx.guard(fn)  wrap an async callback: it runs only while the job is
--                  alive, and an error in it is logged and ends the job
--   ctx.alive()    false once the job has ended (done, error or expired)
-- deps: now() -> ms, log(msg), maxJobMs, later(fn) (runs fn in a fresh host
--       callback), onFail(name)? (a job threw, was killed by the host's CPU
--       budget, which raises an error too, or expired; name is the one it was
--       pushed with). onFail runs while the failed job still holds the queue,
--       so a job it puts in front is the next to run.
local M = {}
M.__index = M

function M.new(deps)
  return setmetatable({ deps = deps, items = {}, current = nil, scheduled = false }, M)
end

function M:finish(job)
  if job.alive then
    job.alive = false
    if self.current == job then
      self.current = nil
    end
  end
  self:schedule()
end

-- A job that did not end by itself. It may have called done already: what it
-- did before the error still cannot be trusted, so onFail hears of it too.
function M:fail(job, msg)
  self.deps.log(msg)
  job.alive = false
  local onFail = self.deps.onFail
  if onFail ~= nil then
    local ok, err = pcall(onFail, job.name)
    if not ok then
      self.deps.log("onFail failed: " .. tostring(err))
    end
  end
  if self.current == job then
    self.current = nil
  end
  self:schedule()
end

function M:start(item)
  local job = { alive = true, startedAt = self.deps.now(), name = item.name }
  local ctx = {}
  function ctx.done()
    self:finish(job)
  end
  function ctx.alive()
    return job.alive
  end
  function ctx.guard(cb)
    return function(...)
      if not job.alive then
        return
      end
      local ok, err = pcall(cb, ...)
      if not ok then
        self:fail(job, "job callback failed: " .. tostring(err))
      end
    end
  end
  self.current = job
  local ok, err = pcall(item.fn, ctx)
  if not ok then
    self:fail(job, "job failed to start: " .. tostring(err))
  end
end

-- Asks for a callback that starts the next job, when none is asked for yet.
function M:schedule()
  if self.scheduled or self.current ~= nil or #self.items == 0 then
    return
  end
  self.scheduled = true
  self.deps.later(function()
    self.scheduled = false
    if self.current == nil and #self.items > 0 then
      self:start(table.remove(self.items, 1))
    end
  end)
end

-- name (optional) tells onFail which job failed.
function M:push(fn, name)
  table.insert(self.items, { fn = fn, name = name })
  self:schedule()
end

function M:pushFront(fn, name)
  table.insert(self.items, 1, { fn = fn, name = name })
  self:schedule()
end

-- Watchdog, called from update(): ends a job that has hung past maxJobMs so
-- its late callbacks are ignored and the queue keeps moving, and asks again
-- for a start the host may have dropped (a spare one finds nothing to do).
function M:expire()
  local job = self.current
  if job ~= nil and self.deps.now() - job.startedAt > self.deps.maxJobMs then
    self:fail(job, "job expired after " .. tostring(self.deps.maxJobMs) .. " ms")
  elseif job == nil and #self.items > 0 then
    self.scheduled = false
    self:schedule()
  end
end

return M
