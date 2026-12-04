--!nonstrict
local M = {}

local TWO32 = 4294967296

function M.shellQuote(value)
  local s = tostring(value)
  return "'" .. string.gsub(s, "'", "'\\''") .. "'"
end

function M.isValidId(id)
  return type(id) == "string" and #id > 0 and #id <= 64 and string.match(id, "^[%w_-]+$") ~= nil
end

function M.isValidConnector(name)
  return type(name) == "string" and #name > 0 and #name <= 64 and string.match(name, "^[%w_.:-]+$") ~= nil
end

-- Two djb2-style passes with different multipliers give 64 bits; every product stays
-- below 2^53 so the result is exact in both Luau doubles and Lua integers.
function M.hash(str)
  local a, b = 5381, 52711
  for i = 1, #str do
    local c = string.byte(str, i)
    a = (a * 33 + c) % TWO32
    b = (b * 31 + c) % TWO32
  end
  return string.format("%08x%08x", math.floor(a), math.floor(b))
end

function M.trim(s)
  return (string.gsub(s or "", "^%s*(.-)%s*$", "%1"))
end

function M.split(s, sep)
  local out = {}
  if s == nil or s == "" then
    return out
  end
  local start = 1
  while true do
    local i, j = string.find(s, sep, start, true)
    if i == nil then
      table.insert(out, string.sub(s, start))
      break
    end
    table.insert(out, string.sub(s, start, i - 1))
    start = j + 1
  end
  return out
end

function M.startsWith(s, prefix)
  return type(s) == "string" and string.sub(s, 1, #prefix) == prefix
end

function M.endsWith(s, suffix)
  return type(s) == "string" and (suffix == "" or string.sub(s, -#suffix) == suffix)
end

function M.basename(path)
  return string.match(path or "", "([^/]+)/*$") or ""
end

function M.dirname(path)
  local dir = string.match(path or "", "^(.*)/[^/]+/*$")
  if dir == nil then
    return "."
  end
  if dir == "" then
    return "/"
  end
  return dir
end

function M.extension(path)
  local ext = string.match(M.basename(path), "%.([%w]+)$")
  if ext == nil then
    return ""
  end
  return string.lower(ext)
end

-- The cache lives in the plugin's own data folder, which Noctalia creates for this plugin
-- only (0700). It is not a setting, so it never shares a folder with other programs. nil
-- when Noctalia cannot give a data folder: then nothing is cached anywhere.
local cacheRootValue = nil
function M.cacheRoot()
  if cacheRootValue == nil then
    local dir = noctalia.pluginDataDir()
    if type(dir) == "string" and dir ~= "" then
      cacheRootValue = M.joinPath(dir, "cache")
    end
  end
  return cacheRootValue
end

-- Whether path is a file the cache made: inside the cache root (or its subfolder sub).
-- Paths saved by older versions point into the old cache folder and fail this.
function M.inCache(path, sub)
  local root = M.cacheRoot()
  if root == nil or type(path) ~= "string" or string.find(path, "/../", 1, true) then
    return false
  end
  if sub ~= nil then
    root = M.joinPath(root, sub)
  end
  return M.startsWith(path, root .. "/")
end

-- The name a person reads or saves: a Wallhaven download in the cache carries a cache token
-- in its file name ("3qgg83-8eo7hoqw.jpg"), shown as "wallhaven-3qgg83.jpg".
function M.displayName(path)
  local id, ext = string.match(path or "", "/wallhaven/%a+/(%w+)%-%w+%.(%w+)$")
  if id ~= nil and M.inCache(path, "wallhaven") then
    return "wallhaven-" .. id .. "." .. ext
  end
  return M.basename(path)
end

function M.stem(path)
  local base = M.basename(path)
  return string.match(base, "^(.*)%.[%w]+$") or base
end

function M.joinPath(a, b)
  if M.endsWith(a, "/") then
    return a .. b
  end
  return a .. "/" .. b
end

function M.expand(path)
  if type(path) ~= "string" or path == "" then
    return path
  end
  if noctalia ~= nil and noctalia.expandPath ~= nil then
    return noctalia.expandPath(path)
  end
  return path
end

function M.isGif(path)
  return M.extension(path) == "gif"
end

function M.isAbsolute(path)
  return type(path) == "string" and string.sub(path, 1, 1) == "/"
end

-- Keeps an argv value from being read as an option by tools that do not take `--`.
function M.safeArgPath(path)
  if string.sub(path, 1, 1) == "-" then
    return "./" .. path
  end
  return path
end

function M.clamp(v, lo, hi)
  if v < lo then
    return lo
  end
  if v > hi then
    return hi
  end
  return v
end

function M.round(v)
  return math.floor(v + 0.5)
end

function M.copy(t)
  local out = {}
  for k, v in pairs(t or {}) do
    out[k] = v
  end
  return out
end

function M.deepCopy(t)
  if type(t) ~= "table" then
    return t
  end
  local out = {}
  for k, v in pairs(t) do
    out[k] = M.deepCopy(v)
  end
  return out
end

function M.indexOf(list, value)
  for i, v in ipairs(list or {}) do
    if v == value then
      return i
    end
  end
  return nil
end

function M.contains(list, value)
  return M.indexOf(list, value) ~= nil
end

function M.removeValue(list, value)
  local i = M.indexOf(list, value)
  if i ~= nil then
    table.remove(list, i)
    return true
  end
  return false
end

function M.keys(t)
  local out = {}
  for k in pairs(t or {}) do
    table.insert(out, k)
  end
  table.sort(out, function(a, b)
    return tostring(a) < tostring(b)
  end)
  return out
end

function M.count(t)
  local n = 0
  for _ in pairs(t or {}) do
    n = n + 1
  end
  return n
end

function M.shuffle(list, rng)
  rng = rng or math.random
  for i = #list, 2, -1 do
    local j = rng(1, i)
    list[i], list[j] = list[j], list[i]
  end
  return list
end

function M.nowMs()
  if noctalia ~= nil and noctalia.nowMs ~= nil then
    return noctalia.nowMs()
  end
  return os.time() * 1000
end

function M.nowSec()
  return math.floor(M.nowMs() / 1000)
end

function M.humanBytes(bytes)
  bytes = bytes or 0
  if bytes < 1024 then
    return string.format("%d B", math.floor(bytes))
  elseif bytes < 1024 * 1024 then
    return string.format("%.0f KB", bytes / 1024)
  elseif bytes < 1024 * 1024 * 1024 then
    return string.format("%.0f MB", bytes / (1024 * 1024))
  end
  return string.format("%.1f GB", bytes / (1024 * 1024 * 1024))
end

-- 3422 -> "3,422".
function M.formatCount(n)
  local s = tostring(math.floor(tonumber(n) or 0))
  local out = s
  repeat
    local k
    out, k = string.gsub(out, "^(%-?%d+)(%d%d%d)", "%1,%2")
  until k == 0
  return out
end

function M.formatCountdown(seconds)
  seconds = math.max(0, math.floor(seconds or 0))
  local h = math.floor(seconds / 3600)
  local m = math.floor((seconds % 3600) / 60)
  local s = seconds % 60
  if h > 0 then
    return string.format("%d:%02d:%02d", h, m, s)
  end
  return string.format("%d:%02d", m, s)
end

function M.randomToken(len, rng)
  rng = rng or math.random
  local alphabet = "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789"
  local out = {}
  for i = 1, len do
    local k = rng(1, #alphabet)
    out[i] = string.sub(alphabet, k, k)
  end
  return table.concat(out)
end

function M.redact(text, secret)
  if type(text) ~= "string" or type(secret) ~= "string" or #secret < 4 then
    return text
  end
  local escaped = string.gsub(secret, "[%^%$%(%)%%%.%[%]%*%+%-%?]", "%%%0")
  return (string.gsub(text, escaped, "[redacted]"))
end

function M.ratio(w, h)
  if not w or not h or h == 0 then
    return nil
  end
  return w / h
end

function M.ratioMatches(w, h, targetW, targetH, tolerance)
  local r = M.ratio(w, h)
  local t = M.ratio(targetW, targetH)
  if r == nil or t == nil then
    return false
  end
  return math.abs(r - t) / t <= (tolerance or 0.05)
end

function M.parseResolution(text)
  if type(text) ~= "string" then
    return nil
  end
  local w, h = string.match(text, "^%s*(%d+)%s*[xX]%s*(%d+)%s*$")
  if w == nil then
    return nil
  end
  return tonumber(w), tonumber(h)
end

local logState = { debug = false, secret = nil }

function M.configureLog(debug, secret)
  logState.debug = debug == true
  logState.secret = secret
end

function M.log(msg)
  if noctalia ~= nil and noctalia.log ~= nil then
    noctalia.log(M.redact(tostring(msg), logState.secret))
  end
end

function M.debug(msg)
  if logState.debug then
    M.log("[debug] " .. tostring(msg))
  end
end

-- Timers driven by the entry's update() tick; the host has no setTimeout.
-- A file an image node may load: present and not empty. An empty file (a write still in
-- progress, a failed download) would be decoded as a failure that Noctalia then remembers.
function M.fileReady(path)
  if type(path) ~= "string" or path == "" then
    return false
  end
  local info = noctalia.fileInfo(path)
  return info ~= nil and not info.isDir and (tonumber(info.size) or 0) > 0
end

function M.newTimers(clock)
  local timers = { list = {}, nextId = 0, clock = clock or M.nowMs }

  function timers.after(ms, fn, tag)
    timers.nextId = timers.nextId + 1
    table.insert(timers.list, { id = timers.nextId, due = timers.clock() + ms, fn = fn, tag = tag })
    return timers.nextId
  end

  function timers.cancel(id)
    for i, t in ipairs(timers.list) do
      if t.id == id then
        table.remove(timers.list, i)
        return true
      end
    end
    return false
  end

  function timers.cancelTag(tag)
    local kept = {}
    for _, t in ipairs(timers.list) do
      if t.tag ~= tag then
        table.insert(kept, t)
      end
    end
    timers.list = kept
  end

  function timers.hasTag(tag)
    for _, t in ipairs(timers.list) do
      if t.tag == tag then
        return true
      end
    end
    return false
  end

  function timers.pending()
    return #timers.list
  end

  function timers.nextDue()
    local best = nil
    for _, t in ipairs(timers.list) do
      if best == nil or t.due < best then
        best = t.due
      end
    end
    return best
  end

  function timers.tick()
    local now = timers.clock()
    local due, kept = {}, {}
    for _, t in ipairs(timers.list) do
      if t.due <= now then
        table.insert(due, t)
      else
        table.insert(kept, t)
      end
    end
    timers.list = kept
    table.sort(due, function(a, b)
      if a.due == b.due then
        return a.id < b.id
      end
      return a.due < b.due
    end)
    for _, t in ipairs(due) do
      t.fn()
    end
    return #due
  end

  return timers
end

-- Cooperative background jobs. Noctalia gives each plugin callback 25 ms of CPU and checks
-- it at every Luau call and loop back-edge, so a loop over the whole library inside one
-- callback fails at a few hundred items, and a few such failures stop the plugin until it is
-- reloaded. A job runs in a coroutine; its loops call jobs.step(cost), which yields once the
-- slice has used its time or step allowance, and the next update tick resumes it. Only one
-- slice runs per tick. Outside a job (tests, small direct calls) step() never yields.
M.JOB_SLICE_MS = 6
M.JOB_SLICE_STEPS = 2000

function M.newJobs(timers, opts)
  opts = opts or {}
  local self = { list = {}, sliceMs = opts.sliceMs or M.JOB_SLICE_MS, sliceSteps = opts.sliceSteps or M.JOB_SLICE_STEPS }
  -- A start within this many ms of the last slice waits for the next tick.
  self.deferWithinMs = opts.deferWithinMs or self.sliceMs
  local running = nil
  local sliceStart, used = 0, 0
  local scheduled = false
  local lastSliceAt = nil

  -- cost is roughly the Luau calls and loop iterations the caller just did. The clock is
  -- read only every few hundred units: reading it is itself a host call.
  local nextClock = 0
  function self.step(cost)
    if running == nil or not coroutine.isyieldable() then
      return
    end
    used = used + (cost or 1)
    if used >= self.sliceSteps then
      coroutine.yield()
    elseif used >= nextClock then
      nextClock = used + 300
      if M.nowMs() - sliceStart >= self.sliceMs then
        coroutine.yield()
      end
    end
  end

  local function find(key)
    for i, job in ipairs(self.list) do
      if job.key == key then
        return job, i
      end
    end
    return nil
  end

  local pump

  local function schedule()
    if not scheduled and #self.list > 0 then
      scheduled = true
      timers.after(0, pump, "jobs")
      if self.onBusy then
        self.onBusy()
      end
    end
  end

  local function runSlice(job)
    running = job
    sliceStart, used, nextClock = M.nowMs(), 0, 300
    local ok, err = coroutine.resume(job.co)
    running = nil
    lastSliceAt = M.nowMs()
    if not ok or coroutine.status(job.co) == "dead" then
      local _, i = find(job.key)
      if i then
        table.remove(self.list, i)
      end
      if not ok then
        M.log("wallpaper-station: job " .. tostring(job.key) .. " failed: " .. tostring(err))
      end
      if job.done then
        job.done(ok, not ok and err or nil)
      end
    end
  end

  pump = function()
    scheduled = false
    local job = table.remove(self.list, 1)
    if job == nil then
      return
    end
    -- Round robin: the job goes to the back before it runs.
    table.insert(self.list, job)
    runSlice(job)
    schedule()
  end

  -- Starts fn as a job; a running job with the same key is dropped first (its done is not
  -- called). done(ok, err) runs when fn returns or fails. The first slice runs right away
  -- unless a slice already ran in this callback (a job that finishes often starts the next
  -- one from its done); then it waits for the next tick.
  -- startOpts.defer: only queue it; the first slice waits for the next pump (for jobs
  -- started from inside other work in the same callback).
  function self.start(key, fn, done, startOpts)
    self.cancel(key)
    local job = { key = key, co = coroutine.create(fn), done = done }
    table.insert(self.list, job)
    local busy = lastSliceAt ~= nil and M.nowMs() - lastSliceAt < self.deferWithinMs
    if startOpts and startOpts.defer then
      busy = true
    end
    if running == nil and not busy then
      runSlice(job)
    end
    schedule()
    return job
  end

  function self.cancel(key)
    local _, i = find(key)
    if i then
      table.remove(self.list, i)
    end
  end

  -- Without a key: whether any job is queued.
  function self.busy(key)
    if key == nil then
      return #self.list > 0
    end
    return find(key) ~= nil
  end

  -- Runs every pending job to completion (tests).
  function self.drain(limit)
    local n = 0
    while #self.list > 0 and n < (limit or 100000) do
      pump()
      n = n + 1
    end
  end

  return self
end

-- The host refuses callback commands past its per-runtime limit and drops the callback;
-- this reports the refusal as a nil result so callers never wait forever.
function M.run(argv, cb, timeoutMs)
  local accepted = noctalia.runAsync(argv, cb, timeoutMs)
  if not accepted and cb then
    cb(nil)
  end
  return accepted
end

function M.tr(key, subst)
  if noctalia ~= nil and noctalia.tr ~= nil then
    return noctalia.tr(key, subst)
  end
  return key
end

-- A count string: the translation's "one" or "other" form (noctalia.trp).
function M.trn(key, n, subst)
  if noctalia ~= nil and noctalia.trp ~= nil then
    return noctalia.trp(key, n, subst)
  end
  return key
end

return M
