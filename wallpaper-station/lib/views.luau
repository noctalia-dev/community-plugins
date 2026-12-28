--!nonstrict
local util = require("./util.luau")
local libraryLib = require("./library.luau")
local sources = require("./sources.luau")
local cacheLib = require("./cache.luau")
local wallhaven = require("./wallhaven.luau")
local outputs = require("./outputs.luau")

local M = {}

M.MAX_LIMIT = 120
M.REPUBLISH_MS = 200
-- Favorites, Picks and History are built from short lists (see localList), never the
-- whole library.
local SMALL_TABS = { favorites = true, picks = true, history = true }
M.SMALL_TAB_MAX = 300

-- Compact card for a UI: everything needed to draw it and to send it back as a ref.
function M.card(ref, data, extra)
  local c = {
    id = ref.id, kind = ref.kind, path = ref.path, thumb = ref.thumb, width = ref.width, height = ref.height,
    gif = ref.gif == true, color = ref.color, size = ref.size or ref.fileSize, mtime = ref.mtime,
    fav = data.favorites[ref.id] == true, never = data.never[ref.id] == true,
    whId = ref.whId, url = ref.url, thumbUrl = ref.thumbUrl, ext = ref.ext, purity = ref.purity,
    category = ref.category, shortUrl = ref.shortUrl, source = ref.source,
  }
  c.name = ref.kind == "wallhaven" and ("wallhaven-" .. tostring(ref.whId)) or util.basename(ref.path or ref.id)
  if extra then
    for k, v in pairs(extra) do
      c[k] = v
    end
  end
  return c
end

-- Rebuilds a ref from a card a UI sent back; only known fields pass, ids are re-validated.
function M.refFromCard(card)
  if type(card) ~= "table" or type(card.id) ~= "string" then
    return nil
  end
  if card.kind == "wallhaven" then
    if not util.isValidId(card.whId) or card.id ~= "wallhaven:" .. card.whId or not wallhaven.isAllowedUrl(card.url) then
      return nil
    end
    return {
      id = card.id, kind = "wallhaven", whId = card.whId, url = card.url,
      thumbUrl = wallhaven.isAllowedUrl(card.thumbUrl) and card.thumbUrl or nil,
      ext = util.contains({ "jpg", "jpeg", "png", "gif", "webp" }, card.ext) and card.ext or "jpg",
      width = tonumber(card.width), height = tonumber(card.height), gif = card.gif == true,
      purity = util.contains(wallhaven.PURITIES, card.purity) and card.purity or "nsfw",
      shortUrl = "https://wallhaven.cc/w/" .. card.whId, path = card.path, category = card.category,
    }
  end
  if type(card.path) ~= "string" or not util.isAbsolute(card.path) then
    return nil
  end
  return { id = card.path, kind = "local", path = card.path, width = tonumber(card.width), height = tonumber(card.height), gif = util.isGif(card.path), thumb = card.thumb, color = card.color }
end

function M.clampWindow(offset, limit)
  offset = math.max(0, math.floor(tonumber(offset) or 0))
  limit = util.clamp(math.floor(tonumber(limit) or 40), 1, M.MAX_LIMIT)
  return offset, limit
end

function M.new(core)
  local data = core.state.data
  local cfg = core.cfg
  local self = { last = {}, baseCache = nil, sessions = {}, pendingRepublish = {}, rerun = {} }
  local jobs = core.jobs
  local step = jobs and jobs.step or function() end

  -- Everything but the text: the sorted list for a key is reused while only the text changes.
  -- Name, date and random order do not depend on the sizes and colors the periodic index
  -- save fills in, so only a new item set rebuilds them.
  local function baseKey(args, favoritesOnly)
    local lib = core.library
    local meta = args.sort == "color" or (args.orientation or "") ~= "" or args.hue ~= nil
    return table.concat({
      meta and ("l" .. tostring(lib.listVersion)) or ("i" .. tostring(lib.itemsVersion)), tostring(args.type or ""),
      tostring(args.orientation or ""), tostring(args.folder or ""), tostring(args.hue or ""), tostring(args.sort or "name"),
      args.sort == "random" and tostring(args.seed or "") or "", tostring(args.showGifs), tostring(cfg("include_gifs")),
      tostring(self.favVersion or 0), tostring(favoritesOnly),
    }, "|")
  end
  self.baseKey = baseKey

  M.TEXT_CACHE = 12

  -- Typing in a large library: the sorted list is built once per base key, and each text
  -- change only filters it. Recent texts are kept, so Backspace and clearing are instant,
  -- and a text that contains a kept one filters that smaller list.
  local function localList(args, favoritesOnly)
    local key = baseKey(args, favoritesOnly)
    local text = string.lower(util.trim(args.text or ""))
    local base = self.baseCache
    if base == nil or base.key ~= key then
      self.building = key
      -- With a color filter, how many pictures have no color yet (see colors_pending).
      local stats = args.hue ~= nil and { total = 0, noColor = 0 } or nil
      -- Favorites: only the favorite items are filtered, not the whole library, so the tab
      -- shows at once instead of after a sliced pass over thousands (report 13, U4).
      local items = core.library.items
      if favoritesOnly then
        items = {}
        for id in pairs(data.favorites) do
          local it = core.library.get(id)
          if it then
            table.insert(items, it)
          end
        end
      end
      local list = libraryLib.query(items, {
        stats = stats,
        type = args.type, orientation = args.orientation, folder = args.folder,
        hue = tonumber(args.hue), sort = args.sort, seed = args.seed, lastUsed = data.lastUsed,
        favoritesOnly = favoritesOnly, favorites = data.favorites, never = data.never,
        includeGifs = cfg("include_gifs") ~= false or args.showGifs == true,
      }, step)
      self.building = nil
      base = { key = key, list = list, texts = { [""] = list }, order = {}, stats = stats }
      self.baseCache = base
    end
    local hit = base.texts[text]
    if hit then
      return hit
    end
    local from = base.list
    for t, list in pairs(base.texts) do
      if #list < #from and string.find(text, t, 1, true) ~= nil then
        from = list
      end
    end
    local list = libraryLib.filterText(from, text, step)
    base.texts[text] = list
    table.insert(base.order, text)
    if #base.order > M.TEXT_CACHE then
      base.texts[table.remove(base.order, 1)] = nil
    end
    return list
  end

  function self.invalidate()
    self.favVersion = (self.favVersion or 0) + 1
  end

  local function scheduleRepublish(sender)
    if self.pendingRepublish[sender] then
      return
    end
    self.pendingRepublish[sender] = true
    core.timers.after(M.REPUBLISH_MS, function()
      self.pendingRepublish[sender] = nil
      local args = self.last[sender]
      if args then
        self.query(args, sender, true)
      end
    end, "republish")
  end

  local function decorate(cards, sender)
    for _, c in ipairs(cards) do
      step(60)
      if c.kind == "local" then
        local item = core.library.get(c.path) or core.library.extraItem(c.path)
        if item then
          c.width = c.width or item.width
          c.height = c.height or item.height
          c.size = c.size or item.size
        end
        -- A picture outside the library folders (a crop in the save folder) has no index
        -- entry with its size: read it from the file, so its details match (report 18, Z1).
        if c.size == nil and c.path then
          local info = noctalia.fileInfo(c.path)
          c.size = info and not info.isDir and info.size or nil
        end
        if item then
          if item.thumb and util.fileReady(item.thumb) then
            c.thumb = item.thumb
          else
            c.thumb = nil
            core.library.requestThumb(item, true)
          end
        end
      elseif c.kind == "wallhaven" then
        local tp = core.remote.thumbPath(c)
        if util.fileReady(tp) then
          c.thumb = tp
        else
          c.thumb = nil
          c.thumbWant = tp
          core.remote.fetchThumb(c, function(path)
            if path then
              scheduleRepublish(sender)
            end
          end)
        end
        -- Saved by Download: the entry says so and shows the copy (report 11, S16).
        local folder = util.expand(noctalia.getConfig("save_folder") or "")
        if folder ~= "" then
          local saved = util.joinPath(folder, cacheLib.keptName(c))
          c.savedPath = noctalia.fileExists(saved) and saved or nil
        end
        -- Only this cache's download or the saved copy count as the file. A path from an
        -- earlier epoch or an older cache folder is dropped and fetched again on apply.
        local full = core.remote.fullPath(c)
        if util.fileReady(full) then
          c.path = full
        elseif c.path and c.path ~= c.savedPath then
          c.path = nil
        end
      end
      c.pick = self.isPicked(c.id)
    end
    return cards
  end

  function self.isPicked(id)
    for _, p in ipairs(data.picks) do
      if p.id == id then
        return true
      end
    end
    return false
  end

  local function slice(list, offset, limit, toCard)
    local out = {}
    for i = offset + 1, math.min(#list, offset + limit) do
      step(60)
      table.insert(out, toCard(list[i], i))
    end
    return out
  end

  local function whParams(args)
    local wh = args.wh or {}
    local chips = { sfw = wh.sfw ~= false, sketchy = wh.sketchy == true, nsfw = wh.nsfw == true }
    local list = core.outputsList()
    local atleast = wh.atleast
    if atleast == nil or atleast == "auto" then
      local setting = cfg("min_resolution")
      if setting == "auto" then
        local big = outputs.largest(list)
        atleast = big and outputs.resolutionLabel(big) or nil
      elseif util.parseResolution(setting) then
        atleast = setting
      else
        atleast = nil
      end
    end
    local ratios = wh.ratios
    if ratios == nil or ratios == "auto" then
      local setting = cfg("ratios")
      ratios = setting == "auto" and outputs.ratioParam(list) or (setting ~= "" and setting or nil)
    end
    local q = util.trim(args.text or "")
    if wh.like and util.isValidId(wh.like) then
      q = "like:" .. wh.like
    end
    return {
      q = q,
      categories = wallhaven.validCategories(wh.categories or cfg("categories_default")),
      purity = wallhaven.purityBits(chips, core.client.key() ~= ""),
      sorting = wh.sorting or cfg("sorting_default"),
      topRange = wh.topRange or cfg("toplist_range_default"),
      atleast = atleast ~= "" and atleast or nil,
      ratios = ratios,
      colors = wh.colors,
      collection = wh.collection,
    }
  end

  local function sessionKey(p)
    return table.concat({ p.q, p.categories, p.purity, p.sorting, p.topRange or "", p.atleast or "", p.ratios or "", p.colors or "", tostring(p.collection or "") }, "|")
  end

  local function fetchPage(session, sender)
    if session.loading or (session.lastPage and session.page >= session.lastPage) then
      return
    end
    local blocked = core.client.blockedReason()
    if blocked then
      session.error = blocked
      return
    end
    session.loading = true
    local p = session.params
    local nextPage = session.page + 1
    local function done(parsed, err)
      session.loading = false
      if parsed == nil then
        session.error = err
      else
        session.error = nil
        session.page = parsed.page
        session.lastPage = parsed.lastPage
        session.total = parsed.total
        if parsed.seed then
          session.seed = parsed.seed
        end
        local filter = { purities = wallhaven.allowedPurities(p.purity), includeGifs = cfg("include_gifs") ~= false }
        if p.ratios and p.ratios ~= "" then
          filter.ratios = wallhaven.parseRatios(p.ratios)
        end
        for _, it in ipairs(wallhaven.filterItems(parsed.items, filter)) do
          if not session.seen[it.id] and not data.never[it.id] then
            session.seen[it.id] = true
            table.insert(session.items, it)
          end
        end
      end
      scheduleRepublish(sender)
    end
    if p.collection then
      core.client.collection(p.collection.user, p.collection.id, nextPage, p.purity, done)
    else
      local params = util.copy(p)
      params.page = nextPage
      params.seed = session.seed
      if params.sorting == "random" and params.seed == nil then
        params.seed = wallhaven.newSeed()
        session.seed = params.seed
      end
      core.client.search(params, done)
    end
  end

  -- Builds and publishes one result; runs as a job (see util.newJobs), so a large library
  -- is filtered, sorted and turned into cards over several update ticks. A newer query from
  -- the same UI replaces one still running.
  local function smallEnough(tab)
    local n
    if tab == "favorites" then
      n = util.count(data.favorites)
    elseif tab == "picks" then
      n = #data.picks
    else
      n = #data.history
    end
    return n <= M.SMALL_TAB_MAX
  end

  function self.query(args, sender, republish)
    if type(sender) ~= "string" then
      return
    end
    self.last[sender] = args
    if jobs == nil then
      self.build(args, sender, republish)
      return
    end
    local key = "query:" .. sender
    -- Short lists answer at once, an empty one included: as a job they waited for the next
    -- tick and showed "Loading…" first (report 15, W3).
    if SMALL_TABS[args.tab or ""] and smallEnough(args.tab) then
      jobs.cancel(key)
      self.building = nil
      self.build(args, sender, republish)
      return
    end
    -- A republish (the library changed, a thumbnail arrived) must not restart a query that
    -- is still running, or a large library's query never finishes: run once more after it.
    if republish and jobs.busy(key) then
      self.rerun[sender] = true
      return
    end
    -- Keystrokes must not restart the sorted-list build they all need: it finishes, then
    -- the newest text runs.
    if jobs.busy(key) and self.building ~= nil and (args.tab == "local" or args.tab == "favorites")
      and self.building == baseKey(args, args.tab == "favorites") then
      self.rerun[sender] = true
      return
    end
    jobs.start(key, function()
      self.building = nil
      self.build(args, sender, republish)
    end, function(ok)
      if not ok then
        -- A failed query still answers, or the UI waits on "Loading…" for good.
        self.building = nil
        noctalia.state.set("result:" .. sender, { reqId = args.reqId, tab = args.tab or "local", offset = 0, items = {}, total = 0,
          empty = "query_failed" })
      end
      if self.rerun[sender] then
        self.rerun[sender] = nil
        self.query(self.last[sender], sender, true)
      end
    end)
  end

  -- A local picture shows the same details in every tab: Picks, History and Hidden hold
  -- stored refs, so they take size and tags from the library item (report 11, S14).
  local function refCard(ref, extra)
    local it = ref.kind == "local" and ref.path and core.library.get(ref.path) or nil
    if it == nil then
      return M.card(ref, data, extra)
    end
    local more = { tags = it.tags, source = ref.source }
    for k, v in pairs(extra or {}) do
      more[k] = v
    end
    return M.card(sources.itemFromLocal(it), data, more)
  end

  function self.build(args, sender, republish)
    local offset, limit = M.clampWindow(args.offset, args.limit)
    local tab = args.tab or "local"
    local result = { reqId = args.reqId, tab = tab, offset = offset, items = {}, total = 0 }
    if tab == "local" or tab == "favorites" then
      local list = localList(args, tab == "favorites")
      result.total = #list
      result.items = slice(list, offset, limit, function(it)
        return M.card(sources.itemFromLocal(it), data, { tags = it.tags })
      end)
      if tab == "favorites" then
        local extra = {}
        for id, ref in pairs(data.favoriteRefs or {}) do
          if data.favorites[id] then
            table.insert(extra, ref)
          end
        end
        table.sort(extra, function(a, b)
          return a.id < b.id
        end)
        local base = #list
        result.total = base + #extra
        for i = math.max(offset + 1, base + 1), math.min(result.total, offset + limit) do
          table.insert(result.items, refCard(extra[i - base]))
        end
      end
      result.scanning = core.library.scanning
      result.empty = #core.library.items == 0 and "no_folders" or (result.total == 0 and "no_results" or nil)
      if tab == "favorites" and result.total == 0 and (args.text or "") == "" and next(data.favorites) == nil then
        result.empty = "no_favorites"
      end
      -- A color filter that finds nothing while colors are still being read says so instead
      -- of No results (report 11, S17).
      local stats = self.baseCache and self.baseCache.stats
      if result.empty == "no_results" and stats and stats.noColor > 0 then
        result.empty = "colors_pending"
        result.colorsKnown = stats.total - stats.noColor
        result.colorsTotal = stats.total
      end
    elseif tab == "hidden" then
      local list = {}
      for id in pairs(data.never) do
        step(20)
        local ref = (data.neverRefs or {})[id]
        local item = core.library.get(id)
        if item then
          ref = sources.itemFromLocal(item)
        elseif ref == nil then
          ref = util.isAbsolute(id) and { id = id, kind = "local", path = id, gif = util.isGif(id) } or nil
        end
        if ref then
          table.insert(list, ref)
        end
      end
      table.sort(list, function(a, b)
        return a.id < b.id
      end)
      result.total = #list
      result.items = slice(list, offset, limit, function(ref)
        return refCard(ref)
      end)
      result.empty = result.total == 0 and "no_hidden" or nil
    elseif tab == "picks" then
      result.total = #data.picks
      result.items = slice(data.picks, offset, limit, function(ref)
        return refCard(ref)
      end)
      result.empty = result.total == 0 and "no_picks" or nil
    elseif tab == "history" then
      local flat = {}
      for _, entry in ipairs(data.history) do
        step(10)
        local seen = {}
        local outs = util.keys(entry.items)
        for _, out in ipairs(outs) do
          local ref = entry.items[out]
          if ref and not seen[ref.id] then
            seen[ref.id] = true
            table.insert(flat, { ref = ref, at = entry.at, outputs = outs })
          end
        end
      end
      result.total = #flat
      result.items = slice(flat, offset, limit, function(e)
        return refCard(e.ref, { at = e.at, outputs = e.outputs })
      end)
      result.empty = result.total == 0 and "no_history" or nil
    elseif tab == "wallhaven" then
      local p = whParams(args)
      local key = sessionKey(p)
      local session = self.sessions[sender]
      if session == nil or session.key ~= key then
        session = { key = key, params = p, items = {}, seen = {}, page = 0, loading = false }
        self.sessions[sender] = session
      end
      if not republish and offset + limit >= #session.items then
        fetchPage(session, sender)
      end
      result.total = #session.items
      result.hasMore = session.lastPage == nil or session.page < session.lastPage
      result.loading = session.loading
      result.error = session.error or core.client.blockedReason()
      result.page = session.page
      result.lastPage = session.lastPage
      result.remoteTotal = session.total
      result.items = slice(session.items, offset, limit, function(ref)
        return M.card(ref, data)
      end)
      result.empty = (result.total == 0 and not session.loading) and (result.error or "no_results") or nil
      result.purityBits = p.purity
    end
    result.items = decorate(result.items, sender)
    noctalia.state.set("result:" .. sender, result)
  end

  -- Every item of a view as refs, for "select all" in the grid: the same lists build()
  -- slices, without turning them into cards. Wallhaven gives the results loaded so far.
  -- Runs inside a job (localList steps).
  function self.collect(args, sender)
    local tab = args.tab or "local"
    local out = {}
    if tab == "local" or tab == "favorites" then
      for _, it in ipairs(localList(args, tab == "favorites")) do
        step(20)
        table.insert(out, sources.itemFromLocal(it))
      end
      if tab == "favorites" then
        for id, ref in pairs(data.favoriteRefs or {}) do
          if data.favorites[id] then
            table.insert(out, ref)
          end
        end
      end
    elseif tab == "hidden" then
      for id in pairs(data.never) do
        step(20)
        local item = core.library.get(id)
        local ref = item and sources.itemFromLocal(item) or (data.neverRefs or {})[id]
        if ref == nil and util.isAbsolute(id) then
          ref = { id = id, kind = "local", path = id, gif = util.isGif(id) }
        end
        if ref then
          table.insert(out, ref)
        end
      end
    elseif tab == "picks" then
      for _, ref in ipairs(data.picks) do
        table.insert(out, ref)
      end
    elseif tab == "history" then
      local seen = {}
      for _, entry in ipairs(data.history) do
        for _, ref in pairs(entry.items) do
          if ref and not seen[ref.id] then
            seen[ref.id] = true
            table.insert(out, ref)
          end
        end
      end
    elseif tab == "wallhaven" then
      local session = self.sessions[sender]
      for _, ref in ipairs(session and session.items or {}) do
        table.insert(out, ref)
      end
    end
    return out
  end

  function self.republishAll()
    for sender in pairs(self.last) do
      scheduleRepublish(sender)
    end
  end

  function self.details(id, sender)
    if not util.isValidId(id) then
      return
    end
    core.client.details(id, function(d, err)
      noctalia.state.set("details:" .. sender, { id = id, tags = d and d.tags or {}, uploader = d and d.uploader, source = d and d.source, error = err })
    end)
  end

  return self
end

return M
