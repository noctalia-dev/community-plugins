--!nonstrict
-- API handling follows the official wallhaven plugin (noctalia-dev/official-plugins, wallhaven/panel.luau, MIT).
local util = require("./util.luau")

local M = {}

M.BASE = "https://wallhaven.cc/api/v1"
M.PER_PAGE = 24
M.RATE_PER_MIN = 30
M.BACKOFF_START_MS = 30000
M.BACKOFF_MAX_MS = 600000
M.ALLOWED_HOSTS = { ["w.wallhaven.cc"] = true, ["th.wallhaven.cc"] = true }
M.SORTINGS = { "date_added", "relevance", "random", "views", "favorites", "toplist" }
M.TOP_RANGES = { "1d", "3d", "1w", "1M", "3M", "6M", "1y" }
M.PURITIES = { "sfw", "sketchy", "nsfw" }
M.COLORS = {
  "660000", "990000", "cc0000", "cc3333", "ea4c88", "993399", "663399", "333399", "0066cc", "0099cc",
  "66cccc", "77cc33", "669900", "336600", "666600", "999900", "cccc33", "ffff00", "ffcc33", "ff9900",
  "ff6600", "cc6633", "996633", "663300", "000000", "999999", "cccccc", "ffffff", "424153",
}
M.EXTENSIONS = { ["image/jpeg"] = "jpg", ["image/png"] = "png", ["image/gif"] = "gif", ["image/webp"] = "webp" }

-- Purity chips -> the 3-bit purity param. NSFW needs a key, so it is dropped without one.
function M.purityBits(chips, hasKey)
  local s = chips.sfw and "1" or "0"
  local k = chips.sketchy and "1" or "0"
  local n = (chips.nsfw and hasKey) and "1" or "0"
  local bits = s .. k .. n
  if bits == "000" then
    return "100"
  end
  return bits
end

function M.chipsFromSetting(setting)
  return { sfw = true, sketchy = setting == "sfw_sketchy" or setting == "all", nsfw = setting == "all" }
end

function M.allowedPurities(bits)
  return {
    sfw = string.sub(bits, 1, 1) == "1",
    sketchy = string.sub(bits, 2, 2) == "1",
    nsfw = string.sub(bits, 3, 3) == "1",
  }
end

function M.validCategories(c)
  if type(c) ~= "string" or not string.match(c, "^[01][01][01]$") or c == "000" then
    return "111"
  end
  return c
end

-- Relevance with an empty query returns an empty first page, so pages shift by one.
function M.apiPage(params)
  local page = math.max(1, math.floor(tonumber(params.page) or 1))
  if params.sorting == "relevance" and util.trim(params.q or "") == "" then
    return page + 1
  end
  return page
end

function M.buildSearchUrl(params)
  local enc = noctalia.string.urlEncode
  local parts = {}
  local function add(k, v)
    if v ~= nil and v ~= "" then
      table.insert(parts, k .. "=" .. enc(tostring(v)))
    end
  end
  add("q", util.trim(params.q or ""))
  add("categories", M.validCategories(params.categories))
  add("purity", params.purity or "100")
  local sorting = util.contains(M.SORTINGS, params.sorting) and params.sorting or "date_added"
  add("sorting", sorting)
  add("order", params.order == "asc" and "asc" or "desc")
  if sorting == "toplist" then
    add("topRange", util.contains(M.TOP_RANGES, params.topRange) and params.topRange or "1M")
  end
  if params.atleast and string.match(params.atleast, "^%d+x%d+$") then
    add("atleast", params.atleast)
  end
  if params.resolutions and string.match(params.resolutions, "^[%dx,]+$") then
    add("resolutions", params.resolutions)
  end
  if params.ratios and string.match(params.ratios, "^[%dx,]+$") then
    add("ratios", params.ratios)
  end
  if params.colors and string.match(params.colors, "^%x%x%x%x%x%x$") then
    add("colors", string.lower(params.colors))
  end
  add("page", M.apiPage({ page = params.page, sorting = sorting, q = params.q }))
  if sorting == "random" and params.seed and string.match(params.seed, "^[%w]+$") and #params.seed == 6 then
    add("seed", params.seed)
  end
  return M.BASE .. "/search?" .. table.concat(parts, "&")
end

-- The key only ever travels in this header, never in a URL.
function M.headers(key)
  local h = { "Accept: application/json" }
  if type(key) == "string" and key ~= "" then
    table.insert(h, "X-API-Key: " .. key)
  end
  return h
end

function M.isAllowedUrl(url)
  if type(url) ~= "string" then
    return false
  end
  local host = string.match(url, "^https://([^/:?#]+)/")
  return host ~= nil and M.ALLOWED_HOSTS[host] == true
end

function M.itemFromApi(w)
  if type(w) ~= "table" or not util.isValidId(w.id) then
    return nil
  end
  if not M.isAllowedUrl(w.path) then
    return nil
  end
  local ext = M.EXTENSIONS[w.file_type] or string.match(w.path, "%.(%w+)$")
  ext = ext and string.lower(ext) or nil
  if ext == nil or not util.contains({ "jpg", "jpeg", "png", "gif", "webp" }, ext) then
    return nil
  end
  local purity = util.contains(M.PURITIES, w.purity) and w.purity or "nsfw"
  local thumb = type(w.thumbs) == "table" and w.thumbs.large or nil
  if thumb ~= nil and not M.isAllowedUrl(thumb) then
    thumb = nil
  end
  return {
    id = "wallhaven:" .. w.id,
    kind = "wallhaven",
    whId = w.id,
    url = w.path,
    thumbUrl = thumb,
    width = tonumber(w.dimension_x),
    height = tonumber(w.dimension_y),
    purity = purity,
    category = w.category,
    gif = ext == "gif",
    ext = ext,
    colors = type(w.colors) == "table" and w.colors or {},
    color = type(w.colors) == "table" and w.colors[1] or nil,
    views = tonumber(w.views),
    favorites = tonumber(w.favorites),
    fileSize = tonumber(w.file_size),
    shortUrl = "https://wallhaven.cc/w/" .. w.id,
  }
end

function M.parseSearch(body)
  local decoded = noctalia.json.decode(body or "")
  if type(decoded) ~= "table" or type(decoded.data) ~= "table" then
    return nil, "malformed"
  end
  local items = {}
  for _, w in ipairs(decoded.data) do
    local it = M.itemFromApi(w)
    if it then
      table.insert(items, it)
    end
  end
  local meta = type(decoded.meta) == "table" and decoded.meta or {}
  local seed = type(meta.seed) == "string" and string.match(meta.seed, "^[%w]+$") and meta.seed or nil
  return {
    items = items,
    page = tonumber(meta.current_page) or 1,
    lastPage = tonumber(meta.last_page) or 1,
    total = tonumber(meta.total) or #items,
    seed = seed,
  }
end

function M.parseDetails(body)
  local decoded = noctalia.json.decode(body or "")
  if type(decoded) ~= "table" or type(decoded.data) ~= "table" then
    return nil
  end
  local d = decoded.data
  local tags = {}
  for _, t in ipairs(d.tags or {}) do
    if type(t) == "table" and type(t.name) == "string" then
      table.insert(tags, t.name)
    end
  end
  local item = M.itemFromApi(d)
  return {
    item = item,
    tags = tags,
    uploader = type(d.uploader) == "table" and d.uploader.username or nil,
    source = type(d.source) == "string" and d.source or "",
    createdAt = d.created_at,
  }
end

function M.parseCollections(body)
  local decoded = noctalia.json.decode(body or "")
  if type(decoded) ~= "table" or type(decoded.data) ~= "table" then
    return nil
  end
  local out = {}
  for _, c in ipairs(decoded.data) do
    if type(c) == "table" and tonumber(c.id) then
      table.insert(out, { id = tonumber(c.id), label = tostring(c.label or c.id), count = tonumber(c.count) or 0, public = c.public == 1 })
    end
  end
  return out
end

-- Client-side checks: Wallhaven applies account defaults when a key is sent and its ratio
-- filter is loose, so purity, ratio and resolution are re-checked here.
function M.filterItems(items, opts)
  local out = {}
  for _, it in ipairs(items) do
    local keep = true
    if opts.purities and not opts.purities[it.purity] then
      keep = false
    end
    if keep and opts.includeGifs == false and it.gif then
      keep = false
    end
    if keep and opts.minWidth and it.width and (it.width < opts.minWidth or (it.height or 0) < (opts.minHeight or 0)) then
      keep = false
    end
    if keep and opts.ratios and #opts.ratios > 0 and it.width and it.height then
      local any = false
      for _, r in ipairs(opts.ratios) do
        if util.ratioMatches(it.width, it.height, r[1], r[2], opts.ratioTolerance or 0.05) then
          any = true
        end
      end
      keep = any
    end
    if keep then
      table.insert(out, it)
    end
  end
  return out
end

function M.parseRatios(text)
  local out = {}
  for _, part in ipairs(util.split(text or "", ",")) do
    local w, h = string.match(util.trim(part), "^(%d+)x(%d+)$")
    if w then
      table.insert(out, { tonumber(w), tonumber(h) })
    end
  end
  return out
end

function M.nearestColor(hex)
  local r, g, b = string.match(hex or "", "^#?(%x%x)(%x%x)(%x%x)$")
  if r == nil then
    return nil
  end
  r, g, b = tonumber(r, 16), tonumber(g, 16), tonumber(b, 16)
  local best, bestD = nil, math.huge
  for _, c in ipairs(M.COLORS) do
    local cr, cg, cb = tonumber(string.sub(c, 1, 2), 16), tonumber(string.sub(c, 3, 4), 16), tonumber(string.sub(c, 5, 6), 16)
    local d = (r - cr) ^ 2 + (g - cg) ^ 2 + (b - cb) ^ 2
    if d < bestD then
      best, bestD = c, d
    end
  end
  return best
end

function M.newSeed(rng)
  return util.randomToken(6, rng)
end

-- Sliding one-minute window of request timestamps.
function M.newLimiter(perMin)
  local self = { stamps = {}, perMin = perMin or M.RATE_PER_MIN }
  function self.prune(now)
    while #self.stamps > 0 and now - self.stamps[1] >= 60000 do
      table.remove(self.stamps, 1)
    end
  end
  function self.take(now)
    self.prune(now)
    if #self.stamps >= self.perMin then
      return false
    end
    table.insert(self.stamps, now)
    return true
  end
  function self.waitMs(now)
    self.prune(now)
    if #self.stamps < self.perMin then
      return 0
    end
    return 60000 - (now - self.stamps[1])
  end
  return self
end

function M.nextBackoff(current)
  if current == nil or current <= 0 then
    return M.BACKOFF_START_MS
  end
  return math.min(current * 2, M.BACKOFF_MAX_MS)
end

-- opts: getKey(), offline(), timers, onAuthError(), onChange()
function M.newClient(opts)
  local self = {
    limiter = M.newLimiter(M.RATE_PER_MIN),
    backoffMs = 0,
    backoffUntil = 0,
    authFailedFor = nil,
    lastError = nil,
    reachable = nil,
    pending = {},
    detailsCache = {},
    detailsOrder = {},
    requests = 0,
  }

  local function changed()
    if opts.onChange then
      opts.onChange()
    end
  end

  function self.key()
    local k = opts.getKey and opts.getKey() or ""
    return type(k) == "string" and k or ""
  end

  -- Why requests are not possible right now, or nil.
  function self.blockedReason()
    if opts.offline and opts.offline() then
      return "offline"
    end
    if self.authFailedFor ~= nil and self.authFailedFor == self.key() then
      return "auth"
    end
    if util.nowMs() < self.backoffUntil then
      return "rate_limited"
    end
    return nil
  end

  -- A failed request only marks Wallhaven unreachable for display; the next request is
  -- still allowed, so a boot before the network comes up does not stop rotation.
  function self.available()
    return self.blockedReason() == nil
  end

  local pump

  local function send(url, cb, needsKey)
    self.requests = self.requests + 1
    local key = self.key()
    local accepted = noctalia.http({ url = url, headers = M.headers(key) }, function(res)
      if res == nil or not res.ok then
        self.reachable = false
        self.lastError = "network"
        changed()
        cb(nil, "network")
        return
      end
      self.reachable = true
      if res.status == 429 then
        self.backoffMs = M.nextBackoff(self.backoffMs)
        self.backoffUntil = util.nowMs() + self.backoffMs
        self.lastError = "rate_limited"
        changed()
        cb(nil, "rate_limited")
        return
      end
      if res.status == 401 then
        if self.authFailedFor ~= key then
          self.authFailedFor = key
          if opts.onAuthError then
            opts.onAuthError()
          end
        end
        self.lastError = "auth"
        changed()
        cb(nil, "auth")
        return
      end
      if res.status ~= 200 then
        self.lastError = "http_" .. tostring(res.status)
        changed()
        cb(nil, self.lastError)
        return
      end
      self.backoffMs = 0
      self.lastError = nil
      changed()
      cb(res.body, nil)
    end)
    if not accepted then
      cb(nil, "busy")
    end
  end

  pump = function()
    while #self.pending > 0 do
      local reason = self.blockedReason()
      if reason ~= nil then
        local queued = self.pending
        self.pending = {}
        for _, p in ipairs(queued) do
          p.cb(nil, reason)
        end
        return
      end
      local now = util.nowMs()
      if not self.limiter.take(now) then
        if opts.timers and not opts.timers.hasTag("wallhaven-pump") then
          opts.timers.after(self.limiter.waitMs(now) + 50, pump, "wallhaven-pump")
        end
        return
      end
      local p = table.remove(self.pending, 1)
      send(p.url, p.cb)
    end
  end

  function self.get(url, cb)
    table.insert(self.pending, { url = url, cb = cb })
    pump()
  end

  function self.search(params, cb)
    self.get(M.buildSearchUrl(params), function(body, err)
      if body == nil then
        cb(nil, err)
        return
      end
      local parsed, perr = M.parseSearch(body)
      cb(parsed, perr)
    end)
  end

  function self.details(id, cb)
    if not util.isValidId(id) then
      cb(nil, "invalid_id")
      return
    end
    if self.detailsCache[id] then
      cb(self.detailsCache[id])
      return
    end
    self.get(M.BASE .. "/w/" .. id, function(body, err)
      if body == nil then
        cb(nil, err)
        return
      end
      local d = M.parseDetails(body)
      if d then
        self.detailsCache[id] = d
        table.insert(self.detailsOrder, id)
        if #self.detailsOrder > 64 then
          self.detailsCache[table.remove(self.detailsOrder, 1)] = nil
        end
      end
      cb(d, d == nil and "malformed" or nil)
    end)
  end

  function self.collections(cb)
    if self.key() == "" then
      cb(nil, "no_key")
      return
    end
    self.get(M.BASE .. "/collections", function(body, err)
      if body == nil then
        cb(nil, err)
        return
      end
      cb(M.parseCollections(body))
    end)
  end

  function self.collection(user, id, page, purity, cb)
    if not util.isValidId(user) or not tonumber(id) then
      cb(nil, "invalid_collection")
      return
    end
    local url = string.format("%s/collections/%s/%d?page=%d&purity=%s", M.BASE, user, math.floor(tonumber(id)), math.max(1, page or 1), purity or "100")
    self.get(url, function(body, err)
      if body == nil then
        cb(nil, err)
        return
      end
      cb(M.parseSearch(body))
    end)
  end

  function self.status()
    return {
      blocked = self.blockedReason(),
      reachable = self.reachable,
      lastError = self.lastError,
      backoffUntil = self.backoffUntil,
      hasKey = self.key() ~= "",
      keyRejected = self.authFailedFor ~= nil and self.authFailedFor == self.key(),
    }
  end

  return self
end

return M
