--!nonstrict
local util = require("./util.luau")
local rotation = require("./rotation.luau")
local sources = require("./sources.luau")
local outputs = require("./outputs.luau")
local renderer = require("./renderer.luau")

local M = {}

M.PICKS_PER_CALL = 1
-- How many unmeasured picks one queue entry may try before it takes what it has.
M.MEASURE_ATTEMPTS = 8
M.MEASURE_WAITS = 50
M.MEASURE_WAIT_MS = 100

M.CONFLICT_REPEAT_MS = 24 * 3600 * 1000
-- A change that has to wait (lists, sizes, Wallhaven pools still loading) is tried again
-- this often, and given up after DEFER_MAX_MS (report 12, T1).
M.DEFER_RETRY_MS = 2000
M.DEFER_MAX_MS = 45000
-- Pictures a change may fail to prepare before it gives up.
M.MAX_FAILED_PICKS = 2

-- The stateful rotation/apply controller. ctx supplies: cfg(key), store, library, renderer,
-- compositor, timers, publish(), outputsList(), fetchItem(ref, cb(path, err)) for remote
-- items, prepareGif(path, cb) (optional), pools, afterApply(ref, slot) (optional),
-- rendererMode().
function M.new(ctx)
  local data = ctx.store.data
  local self = {
    queues = {},
    waiting = nil,
    lastError = nil,
    historyCursor = 1,
    suspendedAt = nil,
    networkWaitUntil = nil,
    changing = false,
  }
  local memory = rotation.newMemory(data.noRepeat, ctx.cfg("no_repeat_size"))
  data.noRepeat = memory.list

  local function cfg(k)
    return ctx.cfg(k)
  end

  local function now()
    return util.nowMs()
  end

  local function save()
    ctx.store.markDirty()
  end

  function self.slots()
    if cfg("scope") == "per-monitor" then
      local names = {}
      for _, o in ipairs(ctx.outputsList()) do
        table.insert(names, o.name)
      end
      return names
    end
    return { "*" }
  end

  local function slotOutput(slot)
    local list = ctx.outputsList()
    if slot == "*" then
      return outputs.byName(list, outputs.colorSource(list, cfg("color_source_output")))
    end
    return outputs.byName(list, slot)
  end

  function self.candidateContext()
    return {
      libraryItems = ctx.library.items,
      never = data.never,
      includeGifs = cfg("include_gifs"),
      purity = cfg("rotation_purity"),
      pools = (ctx.getPools and ctx.getPools()) or ctx.pools or {},
      picks = data.picks,
      picksKind = rotation.picksKind(data.rotation.preset),
    }
  end

  function self.syncSources()
    local folders = {}
    for _, f in ipairs(cfg("library_folders") or {}) do
      table.insert(folders, util.expand(f))
    end
    for _, f in ipairs(data.extraFolders or {}) do
      if not util.contains(folders, f) then
        table.insert(folders, f)
      end
    end
    data.rotation.sources = sources.sync(data.rotation.sources, folders, cfg("recursive"))
    if data.rotation.preset ~= "custom" then
      rotation.applyPreset(data.rotation.sources, data.rotation.preset or "local")
    end
    save()
  end

  -- Wallhaven sources are skipped while Wallhaven is paused, offline or rate limited.
  local function sourceUsable(src)
    if sources.needsNetwork(src) and ctx.remoteAvailable and not ctx.remoteAvailable() then
      return false
    end
    return true
  end

  -- Candidate lists are rebuilt only when their inputs change, by a background job: each
  -- rebuild walks the whole library, which does not fit in one callback on a large one.
  local candCache = { key = nil, bySrc = {}, building = nil }
  local function candidateKey()
    local pools = {}
    for id, pool in pairs((ctx.getPools and ctx.getPools()) or ctx.pools or {}) do
      table.insert(pools, id .. "=" .. #pool)
    end
    table.sort(pools)
    for _, src in ipairs(data.rotation.sources) do
      table.insert(pools, src.id .. ":" .. tostring(src.recursive))
    end
    return table.concat({ tostring(ctx.library.listVersion), tostring(util.count(data.never)), tostring(#data.picks),
      table.concat(pools, ","), tostring(cfg("include_gifs")), tostring(cfg("rotation_purity")), tostring(rotation.picksKind(data.rotation.preset)) }, "|")
  end

  -- The candidate lists per source id when they are current; otherwise starts the job that
  -- builds them and returns nil (onCandidatesReady runs when it is done).
  function self.candidates()
    local key = candidateKey()
    if candCache.key == key then
      return candCache.bySrc
    end
    if candCache.building == key then
      return nil
    end
    candCache.building = key
    local cctx = self.candidateContext()
    local list = util.copy(data.rotation.sources)
    local function build()
      local bySrc = {}
      for _, src in ipairs(list) do
        bySrc[src.id] = sources.candidates(src, cctx, ctx.jobs and ctx.jobs.step)
      end
      if candCache.building == key then
        candCache = { key = key, bySrc = bySrc, building = nil }
      end
    end
    if ctx.jobs then
      ctx.jobs.start("candidates", build, function(ok)
        if not ok and candCache.building == key then
          candCache.building = nil
        end
        if ok and self.onCandidatesReady then
          self.onCandidatesReady()
        end
      end)
    else
      build()
    end
    if candCache.key == key then
      return candCache.bySrc
    end
    return nil
  end

  -- Candidates bucketed by shape, so a portrait monitor samples portrait pictures instead of
  -- a random 24 of thousands that rarely contain one. Built by its own job, and only when it
  -- can matter: some monitor is portrait or square, or a pick had to settle for a wrong
  -- shape. Rebuilt with the candidates (sizes measured later arrive through listVersion).
  local shapeCache = { key = nil, bySrc = nil, building = nil, wanted = false }

  local function wantShapes()
    if shapeCache.wanted then
      return true
    end
    for _, o in ipairs(ctx.outputsList()) do
      local s = outputs.shapeOf(o.width, o.height)
      if s ~= nil and s ~= "landscape" then
        return true
      end
    end
    return false
  end

  function self.shapes()
    if candCache.key == nil or candCache.building ~= nil or not wantShapes() then
      return nil
    end
    local key = candCache.key
    if shapeCache.key == key then
      return shapeCache.bySrc
    end
    if shapeCache.building == key or ctx.jobs == nil then
      return nil
    end
    shapeCache.building = key
    local bySrcIn = candCache.bySrc
    local step = ctx.jobs.step
    -- Queued only (defer): asked for inside a pick, its first slice would otherwise share
    -- this callback with the pick and another job's slice.
    ctx.jobs.start("shapes", function()
      local bySrc = {}
      local hi = outputs.SQUARE_RATIO
      local lo = 1 / hi
      for id, cands in pairs(bySrcIn) do
        local portrait, landscape, square, unknown = {}, {}, {}, {}
        for j, it in ipairs(cands) do
          if j % 32 == 0 then
            step(32 * 16)
          end
          -- Same rule as outputs.shapeOf, inlined: this loop runs over the whole library.
          local w, h = it.width, it.height
          if type(w) ~= "number" or type(h) ~= "number" or h <= 0 then
            unknown[#unknown + 1] = it
          else
            local r = w / h
            if r > lo and r < hi then
              square[#square + 1] = it
            elseif r < 1 then
              portrait[#portrait + 1] = it
            else
              landscape[#landscape + 1] = it
            end
          end
        end
        bySrc[id] = { portrait = portrait, landscape = landscape, square = square, unknown = unknown }
      end
      if shapeCache.building == key then
        shapeCache.key, shapeCache.bySrc, shapeCache.building = key, bySrc, nil
      end
    end, function(ok)
      if not ok and shapeCache.building == key then
        shapeCache.building = nil
      end
      if ok and self.onCandidatesReady then
        self.onCandidatesReady()
      end
    end, { defer = true })
    return nil
  end

  -- Item counts per source for the Rotation screen; the last known counts while a rebuild
  -- runs.
  -- Kept apart from candCache, which a finished build replaces: the counts of the last
  -- build stay on screen while the next one runs (report 16, X1: every row went blank).
  local lastCounted, lastCountedVersion = nil, nil
  function self.candidateCounts()
    local current = self.candidates()
    if current ~= nil then
      lastCounted = current
      lastCountedVersion = ctx.library.listVersion
    end
    local bySrc = current or lastCounted or {}
    -- Old counts while the lists are rebuilt after the library changed: a folder that had
    -- none then is not known yet, rather than "0 items" until the rebuild ends (second full
    -- check, H2: Scanning…, 0 items, then 1 item).
    local stale = current == nil and lastCountedVersion ~= ctx.library.listVersion
    local folders = {}
    for _, src in ipairs(data.rotation.sources) do
      folders[src.id] = src.kind == "folder"
    end
    local counts = {}
    for id, list in pairs(bySrc) do
      if not (stale and folders[id] and #list == 0) then
        counts[id] = #list
      end
    end
    -- A source the last build did not know yet (just saved): its pool, once it has one.
    local pools = (ctx.getPools and ctx.getPools()) or ctx.pools or {}
    for _, src in ipairs(data.rotation.sources) do
      if counts[src.id] == nil and pools[src.id] ~= nil and #pools[src.id] > 0 then
        counts[src.id] = #pools[src.id]
      end
    end
    return counts
  end

  -- Returns an item ref, or nil and "pending" while candidate lists are being built.
  function self.pickFor(slot, exclude)
    local bySrc = self.candidates()
    if bySrc == nil then
      return nil, "pending"
    end
    local function cands(src)
      return bySrc[src.id] or {}
    end
    local out = slotOutput(slot)
    local shape = out and outputs.shapeOf(out.width, out.height)
    local byShape = shape and self.shapes()
    -- A portrait or square monitor waits for the buckets like for the candidate lists, so
    -- nothing is queued for it from the unsorted list first.
    if byShape == nil and shape ~= nil and shape ~= "landscape" and ctx.jobs ~= nil then
      return nil, "pending"
    end
    -- With shape buckets, a monitor draws from the sources that have pictures of its shape
    -- (a landscape-only Wallhaven search never lands on a portrait monitor while the library
    -- has portrait pictures); failing that, from sources with unmeasured pictures; then any.
    local function hasShape(s, which)
      local b = byShape and byShape[s.id]
      return b ~= nil and #b[which] > 0
    end
    -- No picture of this shape is known yet, but the library is still reading sizes: wait
    -- for it rather than settle for the wrong shape (the size pass takes seconds).
    if byShape and shape ~= "landscape" and ctx.library and ctx.library.sizing then
      local any = false
      for _, s in ipairs(data.rotation.sources) do
        if sourceUsable(s) and hasShape(s, shape) then
          any = true
          break
        end
      end
      if not any then
        return nil, "pending"
      end
    end
    local src = nil
    if byShape then
      src = rotation.pickSource(data.rotation.sources, function(s)
        return sourceUsable(s) and hasShape(s, shape)
      end, ctx.rng) or rotation.pickSource(data.rotation.sources, function(s)
        return sourceUsable(s) and hasShape(s, "unknown")
      end, ctx.rng)
    end
    src = src or rotation.pickSource(data.rotation.sources, function(s)
      return sourceUsable(s) and #cands(s) > 0
    end, ctx.rng)
    if src == nil then
      -- An enabled Wallhaven source whose results have not arrived yet: wait for them.
      for _, s in ipairs(data.rotation.sources) do
        if s.enabled and sources.needsNetwork(s) and sourceUsable(s) and #cands(s) == 0 then
          if ctx.fetchPools then
            ctx.fetchPools()
          end
          return nil, "pending"
        end
      end
      return nil
    end
    local pickOpts = {
      memory = memory,
      exclude = exclude,
      rng = ctx.rngInt,
      fit = function(it)
        return outputs.orientedFit(it, out)
      end,
    }
    local item = nil
    local b = byShape and byShape[src.id]
    if b then
      pickOpts.quick = true
      -- Buckets are a snapshot: a picture measured since may sit in the wrong one, so its
      -- fit is checked as it is now.
      local function fits(it)
        return it ~= nil and outputs.orientedFit(it, out) > -1
      end
      local function fresh(it)
        return fits(it) and not memory.has(it.id or it.path)
      end
      -- The monitor's own shape not shown lately, then unmeasured pictures not shown lately
      -- (measured before use, see prepare), then its shape even if recent, then anything.
      local matching = rotation.pickItem(b[shape], pickOpts)
      if fresh(matching) then
        item = matching
      else
        local unknown = rotation.pickItem(b.unknown, pickOpts)
        if fresh(unknown) then
          item = unknown
        elseif fits(matching) then
          item = matching
        end
      end
    end
    if item == nil then
      pickOpts.quick = nil
      item = rotation.pickItem(cands(src), pickOpts)
      -- Settled for the wrong shape: bucket the candidates from now on.
      if item ~= nil and out ~= nil and outputs.orientedFit(item, out) < 0 then
        shapeCache.wanted = true
      end
    end
    if item ~= nil then
      util.debug(string.format("station: pick for %s (%s, %s): %s from %s, %sx%s%s", tostring(slot), tostring(shape),
        b and string.format("buckets %d/%d/%d", #b[shape or "landscape"], #b.unknown, #cands(src)) or "not sorted by shape",
        tostring(item.id or item.path), tostring(src.id), tostring(item.width), tostring(item.height),
        ctx.library and ctx.library.sizing and ", sizes still being read" or ""))
      item = util.copy(sources.refFor(item))
      item.source = src.id
    end
    return item
  end

  local function unmeasured(item)
    local lib = ctx.library and ctx.library.get and ctx.library.get(item.path)
    return lib ~= nil and ctx.library.measure ~= nil and (tonumber(lib.width) == nil or tonumber(lib.height) == nil)
  end

  local function needsAwww(path)
    return renderer.needsAwww(ctx.rendererMode(), path)
  end

  -- Downloads remote items and prepares per-output GIF copies, then marks the entry ready.
  function self.prepare(slot, entry)
    entry.state = "preparing"
    local function finish(path, err)
      if path == nil then
        entry.state = "failed"
        entry.error = err
      else
        entry.state = "ready"
        entry.path = path
      end
      local onReady = entry.onReady
      local onFail = entry.onFail
      entry.onReady = nil
      entry.onFail = nil
      if path == nil and self.waiting == "preparing" and not self.stillPreparing() then
        self.waiting = nil
        self.publish()
      end
      self.publishQueue()
      if onReady and path ~= nil then
        onReady()
      elseif onFail and path == nil then
        onFail()
      end
    end
    local function afterLocal(path)
      if util.isGif(path) and needsAwww(path) and ctx.prepareGif then
        -- Scaled GIF copies are large and slow to make: only the entry that is shown next
        -- gets one now; the rest get theirs when they reach the head of the queue.
        local q = self.queues[slot]
        if q ~= nil and q[1] ~= entry then
          entry.gifLater = true
          finish(path)
          return
        end
        ctx.prepareGif(path, function()
          finish(path)
        end, slot ~= "*" and slot or nil)
      else
        finish(path)
      end
    end
    -- A local pick nobody has measured yet (a folder just added) could be either
    -- orientation: measure it first, and pick again when it turns out wrong for the output.
    local attempts = 0
    local function startLocal(it)
      if not noctalia.fileExists(it.path) then
        finish(nil, "missing file")
        return
      end
      local lib = ctx.library and ctx.library.get and ctx.library.get(it.path)
      local out = slotOutput(slot)
      if lib == nil or out == nil or ctx.library.measure == nil or attempts >= M.MEASURE_ATTEMPTS
        or (tonumber(lib.width) ~= nil and tonumber(lib.height) ~= nil) then
        afterLocal(it.path)
        return
      end
      attempts = attempts + 1
      local waits = 0
      local function decide()
        if outputs.orientedFit(lib, out) == -1 then
          local exclude = rotation.queueIds(self.queues[slot] or {})
          exclude[it.id] = true
          for _, ref in pairs(data.current) do
            if type(ref) == "table" and ref.id then
              exclude[ref.id] = true
            end
          end
          local other, why = self.pickFor(slot, exclude)
          if other ~= nil and other.kind == "local" then
            util.debug("station: " .. tostring(it.id) .. " is the wrong orientation for " .. tostring(out.name) .. ", picking again")
            entry.item = other
            startLocal(other)
            return
          end
          -- The candidate lists are being rebuilt (a scan, a new size saved): wait for them
          -- instead of settling for the wrong orientation.
          if why == "pending" and waits < M.MEASURE_WAITS then
            waits = waits + 1
            ctx.timers.after(M.MEASURE_WAIT_MS, decide, "measure-wait")
            return
          end
        end
        afterLocal(it.path)
      end
      ctx.library.measure(lib, decide)
    end
    local item = entry.item
    if item.kind == "local" then
      startLocal(item)
    elseif ctx.fetchItem then
      ctx.fetchItem(item, function(path, err)
        if path then
          item.path = path
          afterLocal(path)
        else
          finish(nil, err)
        end
      end)
    else
      finish(nil, "remote sources unavailable")
    end
  end

  -- Starts the GIF copy for the entry that is now next in a slot's queue.
  function self.prepareHead(slot)
    local head = (self.queues[slot] or {})[1]
    if head ~= nil and head.gifLater and head.path and ctx.prepareGif then
      head.gifLater = nil
      ctx.prepareGif(head.path, function() end, slot ~= "*" and slot or nil)
    end
  end

  -- A pick can finish the candidate job synchronously, whose callback refills again: that
  -- nested refill would work on queues the outer one is still filling. It runs after it.
  local refilling, refillAgain = false, false

  function self.refill()
    if refilling then
      refillAgain = true
      return
    end
    refilling = true
    local ok, err = pcall(self.refillNow)
    refilling = false
    if refillAgain then
      refillAgain = false
      ctx.timers.after(0, self.refill, "refill")
    end
    if not ok then
      error(err, 0)
    end
  end

  function self.refillNow()
    if not cfg("rotation_enabled") then
      return
    end
    local target = math.max(1, cfg("prefetch_count") or 2)
    local picks = 0
    ctx.timers.cancelTag("refill")
    local chosen = {}
    for _, ref in pairs(data.current) do
      if type(ref) == "table" and ref.id then
        chosen[ref.id] = true
      end
    end
    local slots = self.slots()
    for _, slot in ipairs(slots) do
      self.queues[slot] = self.queues[slot] or {}
      local q = self.queues[slot]
      -- Failed picks (a deleted file, a download that failed) do not count toward the target,
      -- so keeping them would grow the queue on every refill.
      for i = #q, 1, -1 do
        if q[i].state == "failed" then
          table.remove(q, i)
        end
      end
      for id in pairs(rotation.queueIds(q)) do
        chosen[id] = true
      end
    end
    -- Breadth first: every output gets its next wallpaper before any gets a second one, so
    -- Up next shows a head per monitor even while the refill is spread over several ticks.
    local exhausted = {}
    for depth = 1, target do
      for _, slot in ipairs(slots) do
        local q = self.queues[slot]
        if not exhausted[slot] and rotation.queueNeeds(q, depth) > 0 then
          -- A pick costs a few thousand Luau steps; the rest of the refill follows next tick.
          picks = picks + 1
          if picks > M.PICKS_PER_CALL then
            ctx.timers.after(0, self.refill, "refill")
            self.publishQueue()
            return
          end
          local item, why = self.pickFor(slot, chosen)
          if item == nil then
            if why == "pending" then
              -- onCandidatesReady refills once the lists exist.
              self.publishQueue()
              return
            end
            exhausted[slot] = true
          else
            chosen[item.id] = true
            self.prepare(slot, rotation.queuePush(q, item))
          end
        end
      end
    end
    self.publishQueue()
  end

  -- Drops queued picks whose source was removed or switched off (a preset change), so Up next
  -- never shows, and rotation never applies, an item from a source that is not in use.
  -- Whether any usable source has a picture of this output's shape (or one not measured
  -- yet). Unknown until the shape buckets exist, which counts as no.
  function self.hasFitting(out)
    local shape = outputs.shapeOf(out.width, out.height)
    local byShape = shape and shapeCache.key ~= nil and shapeCache.key == candCache.key and shapeCache.bySrc or nil
    if byShape == nil then
      return false
    end
    for _, src in ipairs(data.rotation.sources) do
      local b = src.enabled and byShape[src.id]
      if b and (#b[shape] > 0 or #b.unknown > 0) then
        return true
      end
    end
    return false
  end

  function self.pruneQueues()
    local enabled = {}
    for _, src in ipairs(data.rotation.sources) do
      if src.enabled then
        enabled[src.id] = true
      end
    end
    local dropped = false
    -- Queues of monitors that are gone are dropped; they are filled again if it comes back.
    local present = {}
    local list = ctx.outputsList()
    for _, o in ipairs(list) do
      present[o.name] = true
    end
    if #list > 0 then
      for slot in pairs(self.queues) do
        if slot ~= "*" and not present[slot] then
          self.queues[slot] = nil
        end
      end
    end
    for slot, q in pairs(self.queues) do
      -- Queued for a monitor whose shape has changed since (a transform, which Noctalia may
      -- not report as an output change), or picked before the shape buckets existed: a
      -- picture of the wrong shape is dropped and picked again. Sizes are read live, so a
      -- picture measured since counts too; unknown sizes stay (they are measured first).
      local out = slot ~= "*" and slotOutput(slot) or nil
      -- Only when something that fits exists: otherwise the misfit is the best there is,
      -- and dropping it would just pick it (or another misfit) again.
      if out ~= nil and not self.hasFitting(out) then
        out = nil
      end
      for i = #q, 1, -1 do
        local e = q[i]
        local source = e.item and e.item.source
        if source ~= nil and not enabled[source] then
          table.remove(q, i)
        elseif out ~= nil and e.item then
          local live = (e.item.kind == "local" and ctx.library and ctx.library.get and ctx.library.get(e.item.path)) or e.item
          local fit = outputs.orientedFit(live, out)
          if fit == -1 or fit == outputs.SQUARE_FIT then
            util.debug("station: " .. tostring(e.item.id) .. " no longer fits " .. tostring(slot) .. "; dropped from Up next")
            table.remove(q, i)
            dropped = true
          end
        end
      end
    end
    if dropped and not self.refillScheduled then
      self.refillScheduled = true
      ctx.timers.after(0, function()
        self.refillScheduled = false
        self.refill()
      end, "refill")
    end
  end

  function self.publishQueue()
    self.pruneQueues()
    local view = {}
    for slot, q in pairs(self.queues) do
      local list = {}
      for _, e in ipairs(q) do
        table.insert(list, { id = e.item.id, kind = e.item.kind, path = e.path or e.item.path, thumb = e.item.thumb,
          thumbUrl = e.item.thumbUrl, state = e.state, error = e.error, gif = e.item.gif, source = e.item.source })
      end
      view[slot] = list
    end
    ctx.publish("queue", view)
    if ctx.onQueueChanged then
      ctx.onQueueChanged(self.queues)
    end
  end

  -- Records a change: current per output, history, no-repeat memory, last-used times.
  local function record(assignments, manual)
    local entry = { at = now(), items = {}, manual = manual == true }
    for output, ref in pairs(assignments) do
      data.current[output] = ref
      entry.items[output] = ref
      memory.push(ref.id)
      if ref.path then
        data.lastUsed[ref.path] = now()
      end
      if ctx.afterApply then
        ctx.afterApply(ref, output)
      end
    end
    rotation.pushHistory(data.history, entry, cfg("history_size"))
    self.historyCursor = 1
    save()
  end

  local function applyAssignments(assignments, done, opts)
    opts = opts or {}
    local list = ctx.outputsList()
    local order = outputs.applyOrder(outputs.names(list), outputs.colorSource(list, cfg("color_source_output")))
    local items = {}
    for _, name in ipairs(order) do
      local ref = assignments[name]
      if ref and ref.path then
        table.insert(items, { output = name, file = ref.path })
      end
    end
    if #items == 0 then
      done(false)
      return
    end
    -- Current (and history) change once the picture is on screen, not when drawing starts:
    -- `never`, `favorite`, `keep` and `open-source` act on what the person can see, also
    -- while a slow apply is still running (report 10, R2).
    self.applying = (self.applying or 0) + 1
    if opts.manual and self.waiting == nil then
      self.waiting = "preparing"
      self.notePreparing("manual")
      self.publish()
    end
    ctx.renderer.applyMany(items, function(ok, shown)
      self.applying = math.max(0, (self.applying or 1) - 1)
      if self.waiting == "preparing" and not self.stillPreparing() then
        self.waiting = nil
        self.publish()
      end
      if not ok then
        self.lastError = ctx.renderer.lastError or "apply failed"
      else
        self.lastError = nil
      end
      -- Only the monitors that now show their new picture; one that failed keeps its current.
      local landed = {}
      for output, ref in pairs(assignments) do
        if (shown == nil and ok) or (shown ~= nil and shown[output]) then
          landed[output] = ref
        end
      end
      -- Dry run logs the plan in the renderer and leaves current/history untouched.
      if next(landed) ~= nil and not cfg("dry_run") then
        if opts.noRecord then
          for output, ref in pairs(landed) do
            data.current[output] = ref
          end
          save()
        else
          record(landed, opts.manual)
        end
      end
      done(ok)
    end)
  end

  local function recentlyShown(slot, item)
    local id = item and (item.id or item.path)
    if id == nil then
      return false
    end
    local cur = slot ~= "*" and data.current[slot] or nil
    return memory.has(id) or (cur ~= nil and cur.id == id)
  end

  -- Takes ready queue entries (or picks a local item right away) and applies them.
  -- `only` limits the change to one output.
  -- firstAt: when a deferred change was first asked for (see tick).
  -- A change that found nothing to show: say so (for a manual one) and end it.
  local function giveUp(reason, done)
    self.waiting = nil
    self.waitingFor = nil
    self.lastError = util.tr("status.nothing_available")
    if reason == "manual" then
      -- With the panel closed the footer is not seen: say it (report 12, T1).
      noctalia.notify(util.tr("notify.nothing_title"), util.tr("status.nothing_available"))
    end
    self.refill()
    self.publish()
    done(false)
  end

  function self.change(reason, only, done, firstAt, failures)
    -- A retry of a deferred change does not announce Preparing again.
    local announce = firstAt == nil and reason or "retry"
    firstAt = firstAt or now()
    local callback = done or function() end
    local called = false
    done = function(ok)
      if not called then
        called = true
        self.waitingFor = nil
        callback(ok)
      end
    end
    failures = failures or 0
    if now() - firstAt >= M.DEFER_MAX_MS or failures > M.MAX_FAILED_PICKS then
      giveUp(reason, done)
      return
    end
    util.debug(string.format("station: change (%s%s)", tostring(reason), only and (", only " .. only) or ""))
    if self.candidates() == nil then
      -- The candidate job runs a few ticks on a large library; the change follows it.
      self.deferred = { reason = reason, only = only, done = done, at = firstAt, tried = now() }
      self.waiting = "library"
      self.notePreparing(announce)
      self.publish()
      return
    end
    local assignments = {}
    local list = ctx.outputsList()
    local slots = self.slots()
    local waitingRemote = false
    local function assign(slot, ref, into)
      if slot == "*" then
        for _, o in ipairs(list) do
          if only == nil or only == o.name then
            into[o.name] = ref
          end
        end
      elseif only == nil or only == slot then
        into[slot] = ref
      end
    end
    self.pruneQueues()
    local pendingPick = false
    local function changeSlot(slot)
      local q = self.queues[slot] or {}
      self.queues[slot] = q
      -- The next queued picture is the wrong shape and the shape buckets that tell whether
      -- anything fits are still being built (the monitor just turned): wait for them.
      local out = slot ~= "*" and slotOutput(slot) or nil
      local head = nil
      for _, e in ipairs(q) do
        if e.state == "ready" then
          head = e
          break
        end
      end
      if out ~= nil and head ~= nil and head.item then
        local live = (head.item.kind == "local" and ctx.library and ctx.library.get and ctx.library.get(head.item.path)) or head.item
        local fit = outputs.orientedFit(live, out)
        if fit == -1 or fit == outputs.SQUARE_FIT then
          -- Ask for the buckets even where they were not wanted yet (a landscape monitor),
          -- or this change would wait for a build that never starts.
          shapeCache.wanted = true
        end
        if (fit == -1 or fit == outputs.SQUARE_FIT) and self.shapes() == nil and ctx.jobs ~= nil then
          pendingPick = true
          return
        end
      end
      -- A queued picture shown since it was queued (it landed through another path while
      -- this one waited) is dropped, not shown again (report 13, U1).
      local entry = rotation.queueTake(q)
      while entry ~= nil and recentlyShown(slot, entry.item) do
        util.debug("station: dropping " .. tostring(entry.item.id) .. " from the queue, shown recently")
        entry = rotation.queueTake(q)
      end
      self.prepareHead(slot)
      local ref = nil
      -- Nothing ready, but a picture for this monitor is already downloading: show that one
      -- when it lands rather than start another (report 12, T1).
      local inFlight = nil
      if entry == nil then
        for _, e in ipairs(q) do
          if e.state == "preparing" and e.onReady == nil and not recentlyShown(slot, e.item) then
            inFlight = e
            break
          end
        end
      end
      if entry ~= nil then
        ref = entry.item
        ref.path = entry.path or ref.path
      elseif inFlight ~= nil then
        waitingRemote = true
        -- A picture that fails to arrive: try the change again (another pick, or give up).
        inFlight.onFail = function()
          self.change(reason, only, done, firstAt, failures + 1)
        end
        inFlight.onReady = function()
          for i, e in ipairs(q) do
            if e == inFlight then
              table.remove(q, i)
              break
            end
          end
          local later = {}
          inFlight.item.path = inFlight.path or inFlight.item.path
          assign(slot, inFlight.item, later)
          util.debug("station: applying " .. tostring(inFlight.item.id) .. " once downloaded")
          applyAssignments(later, function(ok)
            self.publish()
            done(ok)
          end, { manual = reason == "manual" })
          self.refill()
          self.publish()
        end
      else
        -- Not the picture already on this monitor, unless it is the only one left: a change
        -- that shows the same picture looks like nothing happened.
        local onScreen = {}
        for _, o in ipairs(list) do
          local cur = data.current[o.name]
          if (slot == "*" or slot == o.name) and (only == nil or only == o.name) and type(cur) == "table" and cur.id then
            onScreen[cur.id] = true
          end
        end
        local item, why = self.pickFor(slot, onScreen)
        if item == nil and why ~= "pending" and next(onScreen) ~= nil then
          item, why = self.pickFor(slot, {})
        end
        if item == nil and why == "pending" then
          pendingPick = true
        end
        if item ~= nil and item.kind == "local" and not unmeasured(item) then
          ref = item
        elseif item ~= nil then
          -- Nothing was prepared yet (first change, or the queues were just rebuilt after a
          -- scope change): apply a remote pick once it is downloaded, and an unmeasured
          -- local one once its size is known, instead of leaving this change to the next tick.
          rotation.queuePush(q, item)
          local pending = q[#q]
          waitingRemote = true
          pending.onFail = function()
            for i, e in ipairs(q) do
              if e == pending then
                table.remove(q, i)
                break
              end
            end
            self.change(reason, only, done, firstAt, failures + 1)
          end
          pending.onReady = function()
            for i, e in ipairs(q) do
              if e == pending then
                table.remove(q, i)
                break
              end
            end
            local later = {}
            if self.waiting == "preparing" then
              self.waiting = nil
            end
            pending.item.path = pending.path or pending.item.path
            assign(slot, pending.item, later)
            util.debug("station: applying " .. tostring(pending.item.id) .. " once downloaded")
            applyAssignments(later, function(ok)
              self.publish()
              done(ok)
            end, { manual = reason == "manual" })
            self.refill()
            self.publish()
          end
          self.prepare(slot, pending)
        end
      end
      if ref ~= nil then
        assign(slot, ref, assignments)
      end
    end
    for _, slot in ipairs(slots) do
      -- `next right` changes the right monitor only: other monitors keep their queue heads.
      if only == nil or slot == only or slot == "*" then
        changeSlot(slot)
      end
    end
    -- Nothing to apply yet because the lists (or shape buckets) are being rebuilt: wait for
    -- them like for the first candidate lists, instead of silently doing nothing.
    if next(assignments) == nil and not waitingRemote and pendingPick then
      self.deferred = { reason = reason, only = only, done = done, at = firstAt, tried = now() }
      self.waiting = "preparing"
      self.notePreparing(announce)
      self.publish()
      return
    end
    data.rotation.nextChangeMs = rotation.nextChange(now(), cfg("interval_minutes"))
    save()
    if next(assignments) == nil and waitingRemote then
      -- Watched by tick(): a picture that never arrives ends the change at the limit.
      self.waitingFor = { reason = reason, done = done, at = firstAt }
      self.waiting = "preparing"
      self.notePreparing(announce)
      self.refill()
      self.publish()
      return
    end
    if next(assignments) == nil then
      giveUp(reason, done)
      return
    end
    applyAssignments(assignments, function(ok)
      self.publish()
      done(ok)
    end, { manual = reason == "manual" })
    if cfg("notify_on_change") and reason == "schedule" then
      self.notifyChange(assignments)
    end
    self.refill()
    self.publish()
  end

  -- One notification per picture: with per-monitor rotation each monitor that changed gets
  -- its own, named, and its Skip changes only that monitor (final check, F7). The context is
  -- "<output>\n<id>" ("" for every monitor).
  function self.notifyChange(assignments)
    local byId, order = {}, {}
    for output, ref in pairs(assignments) do
      if byId[ref.id] == nil then
        byId[ref.id] = { ref = ref, outputs = {} }
        table.insert(order, ref.id)
      end
      table.insert(byId[ref.id].outputs, output)
    end
    table.sort(order)
    local several = #order > 1
    for _, id in ipairs(order) do
      local e = byId[id]
      local ref = e.ref
      local body = util.displayName(ref.path or ref.id)
      if ref.width and ref.height then
        body = body .. " · " .. ref.width .. "x" .. ref.height
      end
      local title = util.tr("notify.changed_title")
      local only = ""
      if several and #e.outputs == 1 then
        only = e.outputs[1]
        local o = outputs.byName(ctx.outputsList(), only)
        title = util.tr("notify.changed_on_title", { output = o and o.label or only })
      end
      noctalia.notify(title, body, {
        actions = {
          { id = "keep", label = util.tr("action.keep") },
          { id = "skip", label = util.tr("action.skip") },
          { id = "open", label = util.tr("action.open") },
        },
        onAction = "onChangeNotificationAction",
        context = only .. "\n" .. tostring(ref.id),
      })
    end
  end

  -- Applies a specific item (from a UI or IPC). Remote items are fetched first.
  function self.applyItem(ref, output, done)
    done = done or function() end
    local function go(path)
      ref.path = path
      local assignments = {}
      if output ~= nil then
        assignments[output] = ref
      else
        for _, o in ipairs(ctx.outputsList()) do
          assignments[o.name] = ref
        end
      end
      if cfg("rotation_enabled") then
        data.rotation.nextChangeMs = rotation.nextChange(now(), cfg("interval_minutes"))
      end
      applyAssignments(assignments, function(ok)
        self.publish()
        done(ok)
      end, { manual = true })
      self.publish()
    end
    if ref.kind == "local" then
      if not noctalia.fileExists(ref.path) then
        self.lastError = util.tr("status.missing_file")
        self.publish()
        done(false)
        return
      end
      go(ref.path)
    elseif ref.path and noctalia.fileExists(ref.path) then
      go(ref.path)
    elseif ctx.fetchItem then
      ctx.fetchItem(ref, function(path, err)
        if path then
          go(path)
        else
          self.lastError = err or "download failed"
          self.publish()
          done(false)
        end
      end)
    else
      done(false)
    end
  end

  -- The usable pictures of a history entry: on disk and not hidden since (final check, F5:
  -- Previous brought back a picture just hidden with never).
  local function historyAssignments(entry, only, needFile)
    local assignments = {}
    for output, ref in pairs(entry.items) do
      local hidden = ref.id ~= nil and data.never[ref.id]
      local present = not needFile or (ref.path and noctalia.fileExists(ref.path))
      if (only == nil or only == output) and not hidden and present then
        assignments[output] = ref
      end
    end
    return assignments
  end

  -- Steps through history in `dir` until an entry has something to show; nil when none.
  local function stepHistory(dir, only, needFile)
    local cursor = self.historyCursor
    while true do
      local nextCursor, entry = rotation.historyStep(data.history, cursor, dir)
      if entry == nil then
        return nil
      end
      cursor = nextCursor
      local assignments = historyAssignments(entry, only, needFile)
      if next(assignments) ~= nil then
        return cursor, assignments
      end
    end
  end

  function self.prev(only)
    local cursor, assignments = stepHistory(1, only, true)
    if cursor == nil then
      return false
    end
    self.historyCursor = cursor
    applyAssignments(assignments, function()
      self.publish()
    end, { noRecord = true, manual = true })
    data.rotation.nextChangeMs = rotation.nextChange(now(), cfg("interval_minutes"))
    save()
    self.publish()
    return true
  end

  -- `next` after `prev` walks forward through history before picking something new.
  function self.next(only)
    if self.historyCursor > 1 then
      local cursor, assignments = stepHistory(-1, only, false)
      if cursor ~= nil then
        self.historyCursor = cursor
        applyAssignments(assignments, function()
          self.publish()
        end, { noRecord = true, manual = true })
        save()
        self.publish()
        return
      end
      self.historyCursor = 1
    end
    self.change("manual", only)
  end

  function self.setPaused(paused)
    util.debug("station: " .. (paused and "paused" or "resumed"))
    data.rotation.paused = paused == true
    if not paused and rotation.isDue(data.rotation, now()) then
      data.rotation.nextChangeMs = now() + 2000
    end
    save()
    self.publish()
  end

  -- "Nothing available" is about the sources as they were; a change to them drops it.
  local function sourcesChanged()
    if self.lastError == util.tr("status.nothing_available") then
      self.lastError = nil
    end
  end

  -- A preset overwrites every source's switch (and, for Mixed, weight). Hand-set switches
  -- are kept first, so the Custom chip or `preset custom` brings them back.
  function self.setPreset(name)
    if name == "custom" then
      self.restoreCustom()
      return
    end
    if not util.contains(rotation.ALL_PRESETS, name) then
      return
    end
    sourcesChanged()
    if rotation.detectPreset(data.rotation.sources, data.rotation.preset) == "custom" then
      local snap = {}
      for _, src in ipairs(data.rotation.sources) do
        snap[src.id] = { enabled = src.enabled == true, weight = src.weight }
      end
      data.rotation.customSnapshot = snap
    end
    data.rotation.preset = name
    rotation.applyPreset(data.rotation.sources, name)
    self.queues = {}
    save()
    self.refill()
    self.publish()
  end

  function self.restoreCustom()
    local snap = data.rotation.customSnapshot
    if type(snap) ~= "table" then
      return false
    end
    for _, src in ipairs(data.rotation.sources) do
      local s = snap[src.id]
      if s then
        src.enabled = s.enabled
        src.weight = s.weight or src.weight
      end
    end
    data.rotation.preset = "custom"
    self.queues = {}
    save()
    self.refill()
    self.publish()
    return true
  end

  function self.cyclePreset()
    self.setPreset(rotation.nextPreset(data.rotation.preset))
  end

  function self.updateSource(id, fields)
    local src = sources.find(data.rotation.sources, id)
    if src == nil then
      return
    end
    sourcesChanged()
    if fields.enabled ~= nil then
      src.enabled = fields.enabled == true
    end
    if fields.weight ~= nil then
      src.weight = util.clamp(math.floor(tonumber(fields.weight) or 50), 1, 100)
    end
    if fields.recursive ~= nil then
      src.recursive = fields.recursive == true
    end
    data.rotation.preset = rotation.detectPreset(data.rotation.sources, data.rotation.preset)
    self.queues = {}
    save()
    self.refill()
    self.publish()
  end

  function self.addSource(src)
    sourcesChanged()
    table.insert(data.rotation.sources, src)
    data.rotation.preset = rotation.detectPreset(data.rotation.sources, data.rotation.preset)
    save()
    self.refill()
    self.publish()
  end

  function self.removeSource(id)
    local src, i = sources.find(data.rotation.sources, id)
    if src and src.kind ~= "folder" and src.kind ~= "picks" then
      table.remove(data.rotation.sources, i)
      data.rotation.preset = rotation.detectPreset(data.rotation.sources, data.rotation.preset)
      save()
      self.publish()
    end
  end

  function self.skipQueued(slot, id)
    local q = self.queues[slot]
    if q == nil then
      return
    end
    for i, e in ipairs(q) do
      if e.item.id == id then
        table.remove(q, i)
        memory.push(id)
        break
      end
    end
    self.refill()
  end

  local function remoteNext(slot)
    local q = self.queues[slot] or {}
    local first = q[1]
    if first == nil then
      return false
    end
    return first.item.kind ~= "local" and first.state ~= "ready"
  end

  -- Scheduler tick. Fullscreen is checked by query right before a change, since the
  -- event-derived state can lag.
  -- A manual change that cannot happen at once (a download, lists being rebuilt) says so:
  -- the footer shows "Preparing…", and after a moment a notification, for `next` over IPC.
  M.PREPARING_NOTE_MS = 1500
  function self.notePreparing(reason)
    if reason ~= "manual" then
      return
    end
    ctx.timers.cancelTag("preparing-note")
    ctx.timers.after(M.PREPARING_NOTE_MS, function()
      if self.waiting == "preparing" or self.waiting == "library" then
        noctalia.notify(util.tr("notify.preparing_title"), util.tr("notify.preparing_body"))
      end
    end, "preparing-note")
  end

  function self.onCandidatesReady()
    local d = self.deferred
    self.deferred = nil
    if d ~= nil then
      if self.waiting == "library" or self.waiting == "preparing" then
        self.waiting = nil
      end
      self.change(d.reason, d.only, d.done, d.at)
    end
    self.refill()
    -- New lists mean new counts on the Rotation screen: publish now, not at the next
    -- unrelated change (final check, F1: a new folder had no count for minutes).
    self.publish()
  end

  function self.tick()
    local w = self.waitingFor
    if w ~= nil and now() - w.at >= M.DEFER_MAX_MS then
      -- The picture this change waits for never arrived: forget it and say so.
      for _, q in pairs(self.queues) do
        for _, e in ipairs(q) do
          e.onReady = nil
          e.onFail = nil
        end
      end
      giveUp(w.reason, w.done)
    end
    if not cfg("rotation_enabled") then
      self.waiting = nil
      return
    end
    if self.deferred ~= nil then
      -- Waiting for lists (or sizes): start a rebuild when they changed, which runs the
      -- deferred change once it is done. When the lists are current, try again now and then
      -- (pools and sizes arrive without a rebuild), and give up after DEFER_MAX_MS.
      local d = self.deferred
      local current = self.candidates() ~= nil
      if now() - (d.at or now()) >= M.DEFER_MAX_MS then
        self.deferred = nil
        if self.waiting == "preparing" or self.waiting == "library" then
          self.waiting = nil
        end
        self.lastError = util.tr("status.nothing_available")
        if d.reason == "manual" then
          noctalia.notify(util.tr("notify.nothing_title"), util.tr("status.nothing_available"))
        end
        self.publish()
        if d.done then
          d.done(false)
        end
      elseif current and now() - (d.tried or 0) >= M.DEFER_RETRY_MS then
        self.deferred = nil
        self.change(d.reason, d.only, d.done, d.at)
      end
      return
    end
    local rot = data.rotation
    if not rotation.isDue(rot, now()) or self.changing then
      return
    end
    if self.networkWaitUntil ~= nil then
      local stillWaiting = false
      for _, slot in ipairs(self.slots()) do
        if remoteNext(slot) then
          stillWaiting = true
        end
      end
      if stillWaiting and now() < self.networkWaitUntil then
        self.waiting = "network"
        return
      end
      self.networkWaitUntil = nil
    end
    local reason = rotation.deferReason({
      enabled = true,
      paused = rot.paused,
      pauseFullscreen = cfg("pause_fullscreen"),
      fullscreen = ctx.compositor and ctx.compositor.isFullscreen(),
    })
    if reason ~= nil then
      if self.waiting ~= reason then
        util.debug("station: change due but deferred (" .. tostring(reason) .. ")")
        self.waiting = reason
        self.publish()
      end
      return
    end
    self.changing = true
    local function proceed(fullscreen)
      self.changing = false
      if fullscreen and cfg("pause_fullscreen") then
        self.waiting = "fullscreen"
        self.publish()
        return
      end
      self.waiting = nil
      self.change("schedule")
    end
    if cfg("pause_fullscreen") and ctx.compositor and ctx.compositor.supported then
      ctx.compositor.checkNow(proceed)
    else
      proceed(false)
    end
  end

  function self.onSuspend()
    self.suspendedAt = now()
  end

  function self.onResume()
    self.suspendedAt = nil
    local needsNet = false
    for _, slot in ipairs(self.slots()) do
      if remoteNext(slot) then
        needsNet = true
      end
    end
    local action = rotation.resumeAction(data.rotation, now(), needsNet)
    if action == "wait-network" then
      self.networkWaitUntil = now() + rotation.RESUME_NETWORK_WAIT_MS
    end
    return action
  end

  function self.start()
    self.syncSources()
    data.rotation.nextChangeMs = rotation.initialSchedule(data.rotation, now(), cfg("interval_minutes"), cfg("change_on_login"))
    save()
    self.refill()
    self.publish()
  end

  function self.onConfigChanged(changed)
    memory.resize(cfg("no_repeat_size"))
    if changed.library_folders or changed.recursive then
      self.syncSources()
    end
    if changed.scope or changed.include_gifs or changed.rotation_purity or changed.renderer then
      self.queues = {}
    end
    if changed.interval_minutes then
      data.rotation.nextChangeMs = rotation.nextChange(now(), cfg("interval_minutes"))
    end
    if changed.rotation_enabled and cfg("rotation_enabled") then
      data.rotation.nextChangeMs = rotation.nextChange(now(), cfg("interval_minutes"))
    end
    save()
    self.refill()
    self.publish()
  end

  -- Noctalia's own rotation fights ours; tell the user at most once a day.
  function self.checkConflict()
    if not cfg("rotation_enabled") then
      return false
    end
    if noctalia.getSetting("wallpaper.automation.enabled") ~= true then
      return false
    end
    local last = data.rotation.conflictNotifiedMs or 0
    if last > 0 and now() - last < M.CONFLICT_REPEAT_MS then
      return true
    end
    data.rotation.conflictNotifiedMs = now()
    save()
    noctalia.notify(util.tr("notify.conflict_title"), util.tr("notify.conflict_body"), {
      actions = {
        { id = "howto", label = util.tr("action.how_to_fix") },
        { id = "turn_off", label = util.tr("action.turn_off_noctalia_rotation") },
      },
      onAction = "onConflictAction",
    })
    return true
  end

  -- "Preparing…" lasts only while something is on its way: an apply being drawn, a change
  -- waiting for lists, or a pick waiting for its download. A pick that failed or was dropped
  -- from its queue leaves nothing to wait for (report 11, S5).
  function self.stillPreparing()
    if (self.applying or 0) > 0 or self.deferred ~= nil then
      return true
    end
    for _, q in pairs(self.queues) do
      for _, e in ipairs(q) do
        if e.onReady ~= nil and e.state == "preparing" then
          return true
        end
      end
    end
    return false
  end

  function self.statusView()
    local rot = data.rotation
    if self.waiting == "preparing" and not self.stillPreparing() then
      self.waiting = nil
    end
    return {
      enabled = cfg("rotation_enabled") == true,
      paused = rot.paused == true,
      preset = rot.preset,
      nextChangeMs = rot.nextChangeMs,
      waiting = self.waiting,
      scope = cfg("scope"),
      dryRun = cfg("dry_run") == true,
      error = self.lastError,
      historyCursor = self.historyCursor,
      canPrev = stepHistory(1, nil, false) ~= nil,
      hasCustom = type(rot.customSnapshot) == "table",
      conflict = cfg("rotation_enabled") and noctalia.getSetting("wallpaper.automation.enabled") == true,
    }
  end

  function self.publish()
    if ctx.onPublish then
      ctx.onPublish()
    end
  end

  function self.memory()
    return memory
  end

  return self
end

return M
