--!nonstrict
local util = require("./util.luau")

local M = {}

-- The presets cycle-preset steps through. "picks" (only the Picks source) is chosen by hand.
M.PRESETS = { "local", "wallhaven", "mixed" }
M.ALL_PRESETS = { "local", "wallhaven", "mixed", "picks" }
M.LOCAL_KINDS = { folder = true }
M.WALLHAVEN_KINDS = { wallhaven_search = true, wallhaven_collection = true }
M.MIN_INTERVAL_MIN = 1
M.RESUME_NETWORK_WAIT_MS = 20000

function M.isLocalKind(kind)
  return M.LOCAL_KINDS[kind] == true
end

-- Picks hold local and Wallhaven pictures alike, so every preset keeps the Picks source on
-- and uses the picks of its own kind (picksKind).
function M.picksKind(preset)
  if preset == "local" or preset == "wallhaven" then
    return preset
  end
  return nil
end

-- Sets switches and weights for a preset in place. Returns the sources table.
function M.applyPreset(sources, preset)
  for _, s in ipairs(sources) do
    if preset == "picks" then
      s.enabled = s.kind == "picks"
    elseif s.kind == "picks" and (preset == "local" or preset == "wallhaven") then
      s.enabled = true
    elseif preset == "local" then
      s.enabled = M.isLocalKind(s.kind)
    elseif preset == "wallhaven" then
      s.enabled = not M.isLocalKind(s.kind)
    elseif preset == "mixed" then
      s.enabled = true
      s.weight = 50
    end
    if s.weight == nil or s.weight < 1 then
      s.weight = 50
    end
  end
  return sources
end

-- Whether the switches and weights are what preset `name` sets.
function M.presetMatches(sources, name)
  if name == "mixed" then
    for _, s in ipairs(sources) do
      if not s.enabled or s.weight ~= 50 then
        return false
      end
    end
    return #sources > 0
  end
  if name == "picks" then
    local picksOn = false
    for _, s in ipairs(sources) do
      if (s.enabled == true) ~= (s.kind == "picks") then
        return false
      end
      picksOn = picksOn or s.kind == "picks"
    end
    return picksOn
  end
  if name ~= "local" and name ~= "wallhaven" then
    return false
  end
  -- Picks are on in both; at least one source of the preset's own kind must be on too.
  local own = false
  for _, s in ipairs(sources) do
    local want = s.kind == "picks" or ((name == "local") == M.isLocalKind(s.kind))
    if (s.enabled == true) ~= want then
      return false
    end
    if s.kind ~= "picks" and s.enabled == true then
      own = true
    end
  end
  return own
end

-- Names the preset the current switches correspond to, or "custom". `current` is the preset
-- in use: it stays while it still matches, and a named preset that stops matching becomes
-- Custom rather than another preset the switches happen to fit (round 20, G2: with no
-- Wallhaven source, a weight change under Mixed read as Local). From Custom (or unknown)
-- an exact match is recognised again, Mixed first.
function M.detectPreset(sources, current)
  if #sources == 0 then
    return "local"
  end
  if current ~= nil and current ~= "custom" then
    return M.presetMatches(sources, current) and current or "custom"
  end
  for _, name in ipairs({ "mixed", "local", "wallhaven", "picks" }) do
    if M.presetMatches(sources, name) then
      return name
    end
  end
  return "custom"
end

function M.nextPreset(current)
  local i = util.indexOf(M.PRESETS, current) or 0
  return M.PRESETS[(i % #M.PRESETS) + 1]
end

-- Weighted choice among enabled sources that `isAvailable` accepts. Unavailable sources
-- (empty, unreachable, exhausted) drop out, so their weight is spread over the rest.
function M.pickSource(sources, isAvailable, rng)
  rng = rng or math.random
  local pool, total = {}, 0
  for _, s in ipairs(sources) do
    local w = math.floor(tonumber(s.weight) or 0)
    if s.enabled and w > 0 and (isAvailable == nil or isAvailable(s)) then
      table.insert(pool, { s = s, w = w })
      total = total + w
    end
  end
  if total == 0 then
    return nil
  end
  local r = rng() * total
  local acc = 0
  for _, entry in ipairs(pool) do
    acc = acc + entry.w
    if r < acc then
      return entry.s
    end
  end
  return pool[#pool].s
end

-- Picks one candidate. Prefers items not in the no-repeat memory, not excluded (already
-- chosen for another output this round), and with the best fit score for the output.
-- `fit(item)` returns 0..2; nil fit treats everything equally.
-- Large lists are sampled: scoring every candidate of a big library in one callback
-- would blow the host's CPU budget, and a sample this size picks just as well.
M.PICK_SAMPLE = 24

function M.pickItem(candidates, opts)
  opts = opts or {}
  local rng = opts.rng or math.random
  -- Library items (folder candidates) have no id; their path is the id.
  local function eligible(it, strict)
    local id = it.id or it.path
    if opts.exclude and opts.exclude[id] then
      return false
    end
    if strict and opts.memory and opts.memory.has(id) then
      return false
    end
    return true
  end
  -- Orientation wins over recency: an image shown recently beats a fresh one of the wrong
  -- or an unknown orientation (fit below 0), which is only used when nothing else is left.
  -- Ranks, best first: right orientation and not recent, right orientation, wrong or
  -- unknown orientation and not recent, anything not excluded. Within the best rank the
  -- best fit wins (unknown before wrong). One pass over the list.
  local function choose(list)
    local best, bestRank, bestScore = {}, 5, -math.huge
    local unknown = 0
    for _, it in ipairs(list) do
      if eligible(it, false) then
        local score = opts.fit and opts.fit(it) or 0
        -- outputs.UNKNOWN_FIT (-0.5); squares (-0.25) are measured.
        if score < -0.4 and score > -0.6 then
          unknown = unknown + 1
        end
        local recent = not eligible(it, true)
        local rank = (score >= 0 and 1 or 3) + (recent and 1 or 0)
        if rank < bestRank or (rank == bestRank and score > bestScore) then
          best, bestRank, bestScore = { it }, rank, score
        elseif rank == bestRank and score == bestScore then
          table.insert(best, it)
        end
      end
    end
    if #best == 0 then
      return nil
    end
    return best[rng(1, #best)], bestRank, bestScore, unknown
  end
  if #candidates <= M.PICK_SAMPLE then
    return (choose(candidates))
  end
  -- quick: the list is already filtered (one shape bucket), so one sample is as good as
  -- several; nil when the sample held nothing eligible.
  if opts.quick then
    local sample, seen = {}, {}
    for _ = 1, M.PICK_SAMPLE do
      local i = rng(1, #candidates)
      if not seen[i] then
        seen[i] = true
        table.insert(sample, candidates[i])
      end
    end
    return (choose(sample))
  end
  -- A sample can miss every good item when most are excluded or of the wrong orientation:
  -- a few more samples keep the best seen, then the full list only when no sample had
  -- anything eligible at all. A library nobody has measured yet (all sizes unknown) stays
  -- on the cheap path.
  local fallback, fbRank, fbScore = nil, 5, -math.huge
  for _ = 1, 4 do
    local sample, seen = {}, {}
    for _ = 1, M.PICK_SAMPLE do
      local i = rng(1, #candidates)
      if not seen[i] then
        seen[i] = true
        table.insert(sample, candidates[i])
      end
    end
    local it, rank, score, unknown = choose(sample)
    if it ~= nil and rank <= 2 then
      return it
    end
    -- Mostly unmeasured (a library just scanned): more samples would find the same.
    if it ~= nil and score > -1 and unknown * 2 >= #sample then
      return it
    end
    if it ~= nil and (rank < fbRank or (rank == fbRank and score > fbScore)) then
      fallback, fbRank, fbScore = it, rank, score
    end
  end
  if fallback ~= nil and fbScore > -1 then
    return fallback
  end
  return (choose(candidates))
end

-- Bounded recency memory of ids. `list` is persisted (oldest first).
function M.newMemory(list, size)
  local self = { list = list or {}, set = {}, size = size or 500 }
  for _, id in ipairs(self.list) do
    self.set[id] = true
  end
  function self.has(id)
    return self.set[id] == true
  end
  function self.push(id)
    if self.set[id] then
      util.removeValue(self.list, id)
    end
    table.insert(self.list, id)
    self.set[id] = true
    self.trim()
  end
  function self.trim()
    while #self.list > math.max(0, self.size) do
      local old = table.remove(self.list, 1)
      self.set[old] = nil
    end
  end
  function self.resize(n)
    self.size = n
    self.trim()
  end
  return self
end

-- History is newest-first; entries are { at, items = { [slot] = itemRef } }.
function M.pushHistory(history, entry, size)
  table.insert(history, 1, entry)
  while #history > (size or 30) do
    table.remove(history)
  end
  return history
end

-- Moves a cursor through history. Cursor 1 is the entry on screen. dir = 1 goes back in
-- time (prev), -1 forward. Returns new cursor and entry, or nil when out of range.
function M.historyStep(history, cursor, dir)
  local target = (cursor or 1) + dir
  if target < 1 or target > #history then
    return nil, nil
  end
  return target, history[target]
end

-- Queue entries: { item, state = "pending"|"preparing"|"ready"|"failed", path, error }.
function M.queueNeeds(queue, target)
  local live = 0
  for _, e in ipairs(queue) do
    if e.state ~= "failed" then
      live = live + 1
    end
  end
  return math.max(0, (target or 0) - live)
end

function M.queuePush(queue, item)
  table.insert(queue, { item = item, state = "pending" })
  return queue[#queue]
end

function M.queueMark(queue, id, state, path, err)
  for _, e in ipairs(queue) do
    if e.item.id == id then
      e.state = state
      e.path = path or e.path
      e.error = err
      return e
    end
  end
  return nil
end

-- Takes the first ready entry and drops failed ones in front of it.
function M.queueTake(queue)
  local i = 1
  while i <= #queue do
    local e = queue[i]
    if e.state == "ready" then
      table.remove(queue, i)
      return e
    elseif e.state == "failed" then
      table.remove(queue, i)
    else
      i = i + 1
    end
  end
  return nil
end

function M.queueHasPending(queue)
  for _, e in ipairs(queue) do
    if e.state == "pending" or e.state == "preparing" then
      return true
    end
  end
  return false
end

function M.queueIds(queue)
  local ids = {}
  for _, e in ipairs(queue) do
    ids[e.item.id] = true
  end
  return ids
end

function M.intervalMs(minutes)
  local m = math.max(M.MIN_INTERVAL_MIN, math.floor(tonumber(minutes) or 10))
  return m * 60000
end

function M.nextChange(now, minutes)
  return now + M.intervalMs(minutes)
end

function M.isDue(rot, now)
  return rot.nextChangeMs ~= nil and rot.nextChangeMs > 0 and now >= rot.nextChangeMs
end

-- Why a due change has to wait, or nil when it may run now.
function M.deferReason(ctx)
  if not ctx.enabled then
    return "disabled"
  end
  if ctx.paused then
    return "paused"
  end
  if ctx.pauseFullscreen and ctx.fullscreen then
    return "fullscreen"
  end
  if ctx.locked then
    return "locked"
  end
  return nil
end

-- What to do after a resume: "change" when overdue and the next item is ready or local,
-- "wait-network" when overdue but it still needs the network, "none" otherwise.
function M.resumeAction(rot, now, nextNeedsNetwork)
  if not M.isDue(rot, now) then
    return "none"
  end
  if nextNeedsNetwork then
    return "wait-network"
  end
  return "change"
end

-- First-start schedule: keep a persisted future time, otherwise start a fresh interval.
-- An overdue persisted time fires on the first tick unless change-on-login is off, in which
-- case the interval restarts from now.
function M.initialSchedule(rot, now, minutes, changeOnLogin)
  if changeOnLogin then
    return now
  end
  if rot.nextChangeMs and rot.nextChangeMs > now then
    return rot.nextChangeMs
  end
  return M.nextChange(now, minutes)
end

function M.purityAllowed(setting, purity)
  if purity == "sfw" or purity == nil then
    return true
  end
  if purity == "sketchy" then
    return setting == "sfw_sketchy" or setting == "all"
  end
  if purity == "nsfw" then
    return setting == "all"
  end
  return false
end

return M
