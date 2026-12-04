--!nonstrict
local util = require("./util.luau")
local wallhaven = require("./wallhaven.luau")
local cacheLib = require("./cache.luau")

local M = {}

-- Noctalia allows a plugin 8 HTTP requests and downloads at once (kMaxAsyncHttpPerHost);
-- these pools plus the API client stay under that, and a refused download is retried.
M.THUMB_SLOTS = 4
M.FULL_SLOTS = 2
M.RETRY_MS = 400
M.POOL_LOW_WATER = 8
M.POOL_MAX = 96

-- Downloads with noctalia.http, which does not follow redirects (noctalia.download does,
-- without checking the new host). allowed(url) is the source's own host check, made before
-- each request; a redirect or any answer other than 200 with a body counts as a failure, so
-- an image only ever comes from an allowed host. A source whose images need a redirect would
-- need a host-checked follow here (the plugin API does not return the redirect target).
-- The body is written to `<dest>.part` and renamed on success.
local function fetchFile(url, tmp, allowed, cb)
  if not allowed(url) then
    return "refused"
  end
  local accepted = noctalia.http({ url = url, follow_redirects = false }, function(res)
    local ok = res ~= nil and res.ok == true and res.status == 200 and type(res.body) == "string" and res.body ~= ""
    cb(ok and noctalia.writeFile(tmp, res.body) == true)
  end)
  return accepted and "started" or "busy"
end
M.fetchFile = fetchFile

-- A tiny download pool into `<dest>.part`, renamed on success.
local function newPool(slots, timers, allowed)
  local pool = { slots = slots, running = 0, queue = {}, waiters = {}, retrying = false }
  local pump
  pump = function()
    while pool.running < pool.slots and #pool.queue > 0 do
      local job = table.remove(pool.queue, 1)
      pool.running = pool.running + 1
      local tmp = job.dest .. ".part"
      local started = fetchFile(job.url, tmp, allowed, function(ok)
        pool.running = pool.running - 1
        local final = nil
        -- An empty body is not a thumbnail; showing it would be remembered as a failure.
        if ok and util.fileReady(tmp) and noctalia.renameFile(tmp, job.dest) then
          final = job.dest
        elseif noctalia.fileExists(tmp) then
          noctalia.removeFile(tmp)
        end
        local waiters = pool.waiters[job.dest] or {}
        pool.waiters[job.dest] = nil
        for _, w in ipairs(waiters) do
          w(final, final == nil and "download_failed" or nil)
        end
        pump()
      end)
      if started == "refused" then
        pool.running = pool.running - 1
        local waiters = pool.waiters[job.dest] or {}
        pool.waiters[job.dest] = nil
        for _, w in ipairs(waiters) do
          w(nil, "untrusted_url")
        end
      elseif started == "busy" then
        pool.running = pool.running - 1
        -- The host is at its limit of concurrent requests: try again shortly instead of
        -- failing (a failed thumbnail stayed blank until something else rebuilt the card).
        job.refusals = (job.refusals or 0) + 1
        if timers ~= nil and job.refusals <= 50 then
          table.insert(pool.queue, 1, job)
          if not pool.retrying then
            pool.retrying = true
            timers.after(M.RETRY_MS, function()
              pool.retrying = false
              pump()
            end, "download-retry")
          end
          return
        end
        local waiters = pool.waiters[job.dest] or {}
        pool.waiters[job.dest] = nil
        for _, w in ipairs(waiters) do
          w(nil, "busy")
        end
      end
    end
  end
  function pool.fetch(url, dest, cb, urgent)
    if pool.waiters[dest] then
      table.insert(pool.waiters[dest], cb)
      return
    end
    pool.waiters[dest] = { cb }
    if urgent then
      table.insert(pool.queue, 1, { url = url, dest = dest })
    else
      table.insert(pool.queue, { url = url, dest = dest })
    end
    pump()
  end
  function pool.cancelQueued()
    for _, job in ipairs(pool.queue) do
      local waiters = pool.waiters[job.dest] or {}
      pool.waiters[job.dest] = nil
      for _, w in ipairs(waiters) do
        w(nil, "cancelled")
      end
    end
    pool.queue = {}
  end
  return pool
end

-- opts: client, cache, store, cfg(key), outputsList(), onChange()
function M.new(opts)
  local self = {
    pools = {},
    poolPages = {},
    fetching = {},
    poolErrors = {},
    thumbs = newPool(M.THUMB_SLOTS, opts.timers, wallhaven.isAllowedUrl),
    full = newPool(M.FULL_SLOTS, opts.timers, wallhaven.isAllowedUrl),
  }
  local client = opts.client
  local cache = opts.cache
  local data = opts.store.data

  local function cfg(k)
    return opts.cfg(k)
  end

  local function changed()
    if opts.onChange then
      opts.onChange()
    end
  end

  -- Both nil when there is no cache folder: nothing is downloaded then.
  function self.fullPath(ref)
    if not cache.available() then
      return nil
    end
    return util.joinPath(cache.dir("wallhaven"), "full/" .. ref.whId .. "-" .. cache.epoch() .. "." .. (ref.ext or "jpg"))
  end

  function self.thumbPath(ref)
    if not cache.available() then
      return nil
    end
    local ext = ref.thumbUrl and string.match(ref.thumbUrl, "%.(%w+)$") or "jpg"
    return util.joinPath(cache.dir("wallhaven"), "thumbs/" .. ref.whId .. "-" .. cache.epoch() .. "." .. ext)
  end

  function self.keptPath(ref)
    local folder = util.expand(cfg("save_folder") or "")
    if folder == "" then
      return nil
    end
    return util.joinPath(folder, cacheLib.keptName(ref))
  end

  -- Resolves a Wallhaven ref to a local file: kept copy, cached copy, or a fresh download.
  function self.fetchItem(ref, cb, urgent)
    if ref.kind ~= "wallhaven" or not util.isValidId(ref.whId) then
      cb(nil, "invalid_id")
      return
    end
    local kept = self.keptPath(ref)
    if kept and noctalia.fileExists(kept) then
      cb(kept)
      return
    end
    local dest = self.fullPath(ref)
    if dest == nil then
      cb(nil, "no_cache")
      return
    end
    if noctalia.fileExists(dest) then
      cache.touch(dest)
      cb(dest)
      return
    end
    if not wallhaven.isAllowedUrl(ref.url) then
      cb(nil, "untrusted_url")
      return
    end
    if noctalia.getSetting("shell.offline_mode") == true then
      cb(nil, "offline")
      return
    end
    noctalia.mkdirAll(util.dirname(dest))
    self.full.fetch(ref.url, dest, function(path, err)
      if path then
        cache.touch(path)
      end
      cb(path, err)
    end, urgent)
  end

  function self.fetchThumb(ref, cb)
    if ref.kind ~= "wallhaven" or not util.isValidId(ref.whId) or not wallhaven.isAllowedUrl(ref.thumbUrl) then
      cb(nil)
      return
    end
    local dest = self.thumbPath(ref)
    if dest == nil then
      cb(nil)
      return
    end
    if util.fileReady(dest) then
      cache.touch(dest)
      cb(dest)
      return
    end
    if noctalia.getSetting("shell.offline_mode") == true then
      cb(nil)
      return
    end
    noctalia.mkdirAll(util.dirname(dest))
    self.thumbs.fetch(ref.thumbUrl, dest, function(path)
      cb(path)
    end, true)
  end

  function self.rotationPurityBits()
    local chips = wallhaven.chipsFromSetting(cfg("rotation_purity"))
    return wallhaven.purityBits(chips, client.key() ~= "")
  end

  function self.clientFilter(purityBits)
    local min = cfg("min_resolution")
    local minW, minH = nil, nil
    if min == "auto" then
      local big = nil
      for _, o in ipairs(opts.outputsList()) do
        if big == nil or o.width * o.height > big.width * big.height then
          big = o
        end
      end
      if big then
        minW, minH = big.width, big.height
      end
    else
      minW, minH = util.parseResolution(min)
    end
    return {
      purities = wallhaven.allowedPurities(purityBits),
      includeGifs = cfg("include_gifs"),
      minWidth = minW,
      minHeight = minH,
    }
  end

  local function addToPool(src, items)
    local pool = self.pools[src.id] or {}
    local seen = {}
    for _, it in ipairs(pool) do
      seen[it.id] = true
    end
    for _, it in ipairs(items) do
      if not seen[it.id] then
        it.source = src.id
        table.insert(pool, it)
        seen[it.id] = true
      end
    end
    while #pool > M.POOL_MAX do
      table.remove(pool, 1)
    end
    self.pools[src.id] = pool
  end

  -- Fetches the next page for a rotation source. Random searches carry their seed across
  -- pages and get a fresh one once the last page is used up.
  function self.fillSource(src, done)
    done = done or function() end
    if self.fetching[src.id] or not client.available() then
      done(false)
      return
    end
    self.fetching[src.id] = true
    local purity = self.rotationPurityBits()
    local filter = self.clientFilter(purity)
    data.seeds[src.id] = data.seeds[src.id] or { page = 0 }
    local st = data.seeds[src.id]
    local function finish(parsed, err)
      self.fetching[src.id] = nil
      if parsed == nil then
        self.poolErrors[src.id] = err
        changed()
        done(false)
        return
      end
      self.poolErrors[src.id] = nil
      st.page = parsed.page
      st.lastPage = parsed.lastPage
      if parsed.seed then
        st.seed = parsed.seed
      end
      if parsed.page >= parsed.lastPage then
        st.page = 0
        st.seed = nil
      end
      opts.store.markDirty()
      addToPool(src, wallhaven.filterItems(parsed.items, filter))
      changed()
      done(true)
    end
    if src.kind == "wallhaven_search" then
      local s = src.search or {}
      local sorting = s.sorting or "date_added"
      if sorting == "random" and st.seed == nil then
        st.seed = wallhaven.newSeed()
      end
      client.search({
        q = s.query, categories = s.categories, purity = purity, sorting = sorting, topRange = s.topRange,
        atleast = s.atleast, ratios = s.ratios, colors = s.colors, page = (st.page or 0) + 1, seed = st.seed,
      }, finish)
    elseif src.kind == "wallhaven_collection" then
      client.collection(src.user, src.collectionId, (st.page or 0) + 1, purity, finish)
    else
      self.fetching[src.id] = nil
      done(false)
    end
  end

  -- Keeps every enabled remote source stocked above the low-water mark, one request at a time.
  function self.maintain(sources, used)
    for _, src in ipairs(sources) do
      if src.enabled and (src.kind == "wallhaven_search" or src.kind == "wallhaven_collection") then
        local pool = self.pools[src.id] or {}
        local fresh = 0
        for _, it in ipairs(pool) do
          if not (used and used(it.id)) then
            fresh = fresh + 1
          end
        end
        if fresh < M.POOL_LOW_WATER and not self.fetching[src.id] then
          self.fillSource(src)
          return
        end
      end
    end
  end

  function self.dropPool(id)
    self.pools[id] = nil
    data.seeds[id] = nil
  end

  function self.resetPools()
    self.pools = {}
  end

  return self
end

return M
