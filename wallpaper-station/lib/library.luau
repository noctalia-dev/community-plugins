--!nonstrict
local util = require("./util.luau")
local store = require("./store.luau")
local cacheLib = require("./cache.luau")

local M = {}

M.THUMB_JOBS = 2
M.INDEX_SCHEMA = 1
M.HUE_BUCKETS = 12

-- Pure: one ffmpeg pass writes the WebP thumbnail and, through showinfo on a 1x1 planar
-- copy, logs the average color as text on stderr.
function M.thumbArgv(src, dest, size)
  local box = math.floor(size)
  return {
    "ffmpeg", "-nostdin", "-hide_banner", "-loglevel", "info", "-y",
    "-i", util.safeArgPath(src),
    "-filter_complex",
    string.format("[0:v]select=eq(n\\,0),split=2[a][b];[a]scale=%d:%d:force_original_aspect_ratio=decrease:flags=lanczos[t];[b]scale=1:1:flags=area,format=gbrp,showinfo[c]", box, box),
    "-map", "[t]", "-frames:v", "1", "-c:v", "libwebp", "-quality", "80", "-f", "webp", dest,
    "-map", "[c]", "-frames:v", "1", "-f", "null", "-",
  }
end

function M.parseFfmpegInfo(stderr)
  local info = {}
  if type(stderr) ~= "string" then
    return info
  end
  local w, h = string.match(stderr, "Stream #0:%d+[^\n]-: Video: [^\n]-, (%d+)x(%d+)")
  if w then
    info.width, info.height = tonumber(w), tonumber(h)
  end
  -- gbrp planes are ordered G, B, R.
  local g, b, r = string.match(stderr, "mean:%[(%d+) (%d+) (%d+)%]")
  if g then
    info.color = string.format("#%02x%02x%02x", tonumber(r), tonumber(g), tonumber(b))
  end
  return info
end

function M.parseScanLine(line)
  local mtime, size, path = string.match(line, "^([%d%.]+)\t(%d+)\t(/.+)$")
  if mtime == nil then
    return nil
  end
  return { path = path, mtime = math.floor(tonumber(mtime) or 0), size = tonumber(size) or 0 }
end

function M.hexToRgb(hex)
  local r, g, b = string.match(hex or "", "^#(%x%x)(%x%x)(%x%x)$")
  if r == nil then
    return nil
  end
  return tonumber(r, 16), tonumber(g, 16), tonumber(b, 16)
end

-- Hue bucket 1..HUE_BUCKETS, or 0 for low-saturation (gray/black/white) colors.
function M.hueBucket(hex)
  local r, g, b = M.hexToRgb(hex)
  if r == nil then
    return nil
  end
  r, g, b = r / 255, g / 255, b / 255
  local max, min = math.max(r, g, b), math.min(r, g, b)
  local delta = max - min
  if max < 0.12 or delta / math.max(max, 0.0001) < 0.18 then
    return 0
  end
  local hue
  if max == r then
    hue = ((g - b) / delta) % 6
  elseif max == g then
    hue = (b - r) / delta + 2
  else
    hue = (r - g) / delta + 4
  end
  hue = hue * 60
  return (math.floor((hue + 15) / (360 / M.HUE_BUCKETS)) % M.HUE_BUCKETS) + 1
end

function M.bucketColor(bucket)
  if bucket == 0 then
    return "#808080"
  end
  local hue = (bucket - 1) * (360 / M.HUE_BUCKETS)
  local c, x = 0.85, 0.85 * (1 - math.abs((hue / 60) % 2 - 1))
  local r, g, b
  if hue < 60 then
    r, g, b = c, x, 0
  elseif hue < 120 then
    r, g, b = x, c, 0
  elseif hue < 180 then
    r, g, b = 0, c, x
  elseif hue < 240 then
    r, g, b = 0, x, c
  elseif hue < 300 then
    r, g, b = x, 0, c
  else
    r, g, b = c, 0, x
  end
  local m = 0.1
  return string.format("#%02x%02x%02x", math.floor((r + m) * 255), math.floor((g + m) * 255), math.floor((b + m) * 255))
end

function M.orientation(item)
  if not item.width or not item.height then
    return nil
  end
  local r = item.width / item.height
  if r > 1.05 then
    return "landscape"
  elseif r < 0.95 then
    return "portrait"
  end
  return "square"
end

-- Tags are the folder names between the library root and the file.
function M.tagsFor(path, roots)
  for _, root in ipairs(roots) do
    local prefix = util.endsWith(root, "/") and root or (root .. "/")
    if util.startsWith(path, prefix) then
      local rel = string.sub(path, #prefix + 1)
      local parts = util.split(rel, "/")
      table.remove(parts)
      return parts, root
    end
  end
  return {}, nil
end

local function lowerName(item)
  item.lname = item.lname or string.lower(util.basename(item.path))
  return item.lname
end

local NOSTEP = function() end

-- Lowercase name and tags, cached on the item until its tags table changes.
local function searchText(item)
  if item.hay == nil or item.hayTags ~= item.tags then
    item.hayTags = item.tags
    item.hay = lowerName(item) .. " " .. string.lower(table.concat(item.tags or {}, " "))
  end
  return item.hay
end

-- Keeps the items whose name or tags contain `text`, in order. Much cheaper than a full
-- query: a text change only filters an already sorted list.
function M.filterText(list, text, step)
  step = step or NOSTEP
  text = string.lower(util.trim(text or ""))
  if text == "" then
    return list
  end
  local out = {}
  local find = string.find
  for j, it in ipairs(list) do
    if j % 16 == 0 then
      step(16 * 8)
    end
    local hay = it.hay
    if hay == nil or it.hayTags ~= it.tags then
      step(16)
      hay = searchText(it)
    end
    if find(hay, text, 1, true) then
      out[#out + 1] = it
    end
  end
  return out
end

-- Hue buckets are cached on the item. An item without a colour yet gets 99, so it sorts
-- after every hue; the check on item.hue covers items loaded with no cached bucket, whose
-- hueFor and color are both nil.
local function hueOf(item)
  if item.hueFor ~= item.color or item.hue == nil then
    item.hueFor = item.color
    item.hue = M.hueBucket(item.color) or 99
  end
  return item.hue
end

local SEP = "\1"

-- A random key per (seed, position): two rounds of a Lehmer step mod 2^31 - 1, so every
-- product stays below 2^53 and the result is exact in Luau and Lua alike.
local function seedParts(seed)
  local h = util.hash(tostring(seed or ""))
  return tonumber(string.sub(h, 1, 7), 16) or 1, tonumber(string.sub(h, 9, 15), 16) or 7
end

local function shuffleKey(j, a, b)
  local x = ((j + a) * 48271) % 2147483647
  x = (x * 48271 + b) % 2147483647
  return x
end

-- Pure query over index items. opts: type ("still"|"gif"), includeGifs, orientation,
-- folder, favoritesOnly + favorites set, never set, text, hue, sort, seed, lastUsed.
-- step(cost) lets a job yield between items (see util.newJobs). Sorting uses one string
-- key per item and a comparator-free table.sort, which runs in native code: a Lua
-- comparator would be called thousands of times on a large library.
function M.query(items, opts, step)
  opts = opts or {}
  step = step or NOSTEP
  local text = opts.text and string.lower(util.trim(opts.text)) or ""
  local sort = opts.sort or "name"
  local used = opts.lastUsed or {}
  local a, b = 0, 0
  if sort == "random" then
    a, b = seedParts(opts.seed or "")
  end
  local keys, byKey = {}, {}
  for j, it in ipairs(items) do
    if j % 8 == 0 then
      step(8 * 40)
    end
    local keep = true
    if opts.stats then
      opts.stats.total = opts.stats.total + 1
      if it.color == nil then
        opts.stats.noColor = opts.stats.noColor + 1
      end
    end
    if opts.never and opts.never[it.path] and not opts.showNever then
      keep = false
    elseif opts.includeGifs == false and it.gif then
      keep = false
    elseif opts.type == "still" and it.gif then
      keep = false
    elseif opts.type == "gif" and not it.gif then
      keep = false
    elseif opts.favoritesOnly and not (opts.favorites and opts.favorites[it.path]) then
      keep = false
    elseif opts.folder and opts.folder ~= "" and not util.startsWith(it.path, opts.folder .. "/") then
      keep = false
    elseif opts.orientation and opts.orientation ~= "" and M.orientation(it) ~= opts.orientation then
      keep = false
    elseif opts.hue ~= nil and hueOf(it) ~= opts.hue then
      keep = false
    elseif text ~= "" then
      keep = string.find(searchText(it), text, 1, true) ~= nil
    end
    if keep then
      local k
      if sort == "date" then
        k = string.format("%013d", 9999999999999 - math.floor(tonumber(it.mtime) or 0))
      elseif sort == "recent" then
        k = string.format("%015d", 999999999999999 - math.floor(tonumber(used[it.path]) or 0))
      elseif sort == "color" then
        k = string.format("%03d", hueOf(it))
      elseif sort == "random" then
        k = string.format("%010d", shuffleKey(j, a, b))
      else
        k = lowerName(it)
      end
      k = k .. SEP .. it.path
      table.insert(keys, k)
      byKey[k] = it
    end
  end
  table.sort(keys)
  local out = {}
  for i, k in ipairs(keys) do
    if i % 32 == 0 then
      step(32 * 3)
    end
    out[i] = byKey[k]
  end
  return out
end

function M.new(opts)
  local self = {
    items = {},
    byPath = {},
    roots = {},
    scanning = false,
    scanError = nil,
    lastScanMs = 0,
    thumbQueue = {},
    thumbQueued = {},
    sizeWaiters = {},
    thumbRunning = 0,
    onChange = opts.onChange,
    timers = opts.timers,
    cacheDir = opts.cacheDir,
    -- Working files (scan output, size and colour lists) in a subfolder of their own, so
    -- the plugin never writes or deletes loose files in a shared cache folder.
    workDir = function()
      local root = opts.cacheDir()
      return root and util.joinPath(root, "work") or nil
    end,
    dataDir = opts.dataDir,
    thumbSize = opts.thumbSize or 400,
    jobs = opts.jobs,
    canThumb = opts.canThumb,
    canSize = opts.canSize,
    -- The size pass (see startSizing): running, and the paths it could not read this session.
    sizing = false,
    sizeTried = {},
    -- The color pass (see startColors): batches running, and paths it could not read.
    coloring = 0,
    colorTried = {},
    canColor = opts.canColor,
    version = 0,
    -- Changes only when the item list changes (load, scan) or when the periodic index save
    -- folds in new colors and sizes; thumbnail progress alone does not invalidate queries.
    listVersion = 0,
    -- Changes only when the set of items changes (load, scan), not when sizes or colors fill in.
    itemsVersion = 0,
  }

  local function indexPath()
    return self.dataDir and util.joinPath(self.dataDir, "library.json") or nil
  end

  -- nil when there is no cache folder: no thumbnails are made then.
  function self.thumbPath(item)
    local root = self.cacheDir()
    if root == nil then
      return nil
    end
    local key = item.path .. "|" .. tostring(item.mtime) .. "|" .. tostring(self.thumbSize) .. "|" .. cacheLib.epoch(root)
    return util.joinPath(root, "thumbs/" .. util.hash(key) .. ".webp")
  end

  local step = opts.jobs and opts.jobs.step or NOSTEP

  -- Runs fn as a background job when a job runner is available, otherwise right away.
  local function background(key, fn, done)
    if self.jobs then
      self.jobs.start(key, fn, done)
    else
      local ok, err = pcall(fn)
      if done then
        done(ok, not ok and err or nil)
      end
    end
  end

  local function touch()
    self.version = self.version + 1
    if self.onChange then
      self.onChange()
    end
  end

  local function ownThumb(path)
    local root = self.cacheDir()
    return root ~= nil and type(path) == "string" and not string.find(path, "/../", 1, true)
      and util.startsWith(path, util.joinPath(root, "thumbs") .. "/")
  end

  function self.load()
    local data = store.readJson(indexPath())
    if type(data) ~= "table" or data.schema ~= M.INDEX_SCHEMA or type(data.items) ~= "table" then
      self.listVersion = self.listVersion + 1
      self.itemsVersion = self.itemsVersion + 1
      touch()
      return
    end
    self.lastScanMs = tonumber(data.scannedMs) or 0
    local list = data.items
    self.loading = true
    background("library-load", function()
      local items, byPath = {}, {}
      for j, it in ipairs(list) do
        if j % 32 == 0 then
          step(32 * 6)
        end
        if type(it) == "table" and type(it.path) == "string" and byPath[it.path] == nil then
          -- A thumbnail outside the current cache (an older version's cache folder) is made
          -- again here, so the old folder is never read or kept alive.
          if it.thumb ~= nil and not ownThumb(it.thumb) then
            it.thumb = nil
          end
          table.insert(items, it)
          byPath[it.path] = it
        end
      end
      -- A scan that finished meanwhile is newer than the index on disk.
      if not self.scannedSinceLoad then
        self.items, self.byPath = items, byPath
      end
    end, function()
      self.loading = false
      self.listVersion = self.listVersion + 1
      self.itemsVersion = self.itemsVersion + 1
      self.warmSearch()
      touch()
      self.startSizing()
      self.colorCursor = 1
      self.startColors()
    end)
  end

  -- Builds every item's search text in the background, so the first keystroke in a large
  -- library only filters.
  function self.warmSearch()
    if self.jobs == nil then
      return
    end
    local items = self.items
    background("library-search-text", function()
      for j, it in ipairs(items) do
        if j % 16 == 0 then
          step(16 * 24)
        end
        searchText(it)
      end
    end)
  end

  function self.save()
    local items, scannedMs = self.items, self.lastScanMs
    background("library-save", function()
      local compact = {}
      for j, it in ipairs(items) do
        if j % 32 == 0 then
          step(32 * 5)
        end
        table.insert(compact, {
          path = it.path, mtime = it.mtime, size = it.size, gif = it.gif, width = it.width,
          height = it.height, color = it.color, tags = it.tags, thumb = it.thumb,
        })
      end
      store.writeJson(indexPath(), { schema = M.INDEX_SCHEMA, scannedMs = scannedMs, items = compact })
    end)
  end

  function self.setRoots(roots)
    self.roots = roots
  end

  -- Parses the scan output and merges it with the index, as one background job.
  local function processScan(text, done)
    background("library-scan", function()
      local fresh, byPath = {}, {}
      local n = 0
      for line in string.gmatch(text, "[^\n]+") do
        n = n + 1
        if n % 8 == 0 then
          step(8 * 70)
        end
        local rec = M.parseScanLine(line)
        if rec and not byPath[rec.path] then
          local old = self.byPath[rec.path]
          local it
          if old and old.mtime == rec.mtime and old.size == rec.size then
            it = old
          else
            it = { path = rec.path, mtime = rec.mtime, size = rec.size }
          end
          it.gif = util.isGif(rec.path)
          it.tags = M.tagsFor(rec.path, self.roots)
          byPath[it.path] = it
          table.insert(fresh, it)
        end
      end
      self.items = fresh
      self.byPath = byPath
      self.scannedSinceLoad = true
    end, function(ok, err)
      -- Whatever happened, the scan is over: a failure must not leave scanning stuck.
      self.scanning = false
      if ok then
        self.lastScanMs = util.nowMs()
        self.save()
        self.listVersion = self.listVersion + 1
        self.itemsVersion = self.itemsVersion + 1
        self.warmSearch()
        self.startSizing()
        self.colorCursor = 1
        self.startColors()
      else
        self.scanError = tostring(err)
      end
      touch()
      done(ok, err)
    end)
  end

  function self.scan(params, done)
    done = done or function() end
    if self.scanning then
      done(false, "busy")
      return
    end
    local folders = {}
    for _, f in ipairs(params.folders or {}) do
      if util.isAbsolute(f) then
        table.insert(folders, f)
      end
    end
    self.setRoots(folders)
    if #folders == 0 then
      self.items, self.byPath = {}, {}
      touch()
      done(true)
      return
    end
    if self.workDir() == nil then
      self.scanError = "no cache folder"
      touch()
      done(false, "no_cache")
      return
    end
    self.scanning = true
    self.scanError = nil
    touch()
    local out = util.joinPath(self.workDir(), "library-scan.tsv")
    noctalia.mkdirAll(self.workDir())
    local argv = { "sh", util.joinPath(noctalia.pluginDir() or ".", "scripts/scan.sh"), out, params.recursive and "1" or "0", table.concat(params.formats or {}, ",") }
    for _, f in ipairs(folders) do
      table.insert(argv, f)
    end
    util.run(argv, function(res)
      if res == nil or res.exitCode ~= 0 then
        self.scanning = false
        self.scanError = res and util.trim(res.stderr or "") or "scan failed"
        touch()
        done(false, self.scanError)
        return
      end
      local accepted = noctalia.readFileAsync(out, function(text, err)
        if text == nil then
          self.scanning = false
          self.scanError = err or "cannot read scan output"
          touch()
          done(false, self.scanError)
          return
        end
        processScan(text, done)
      end)
      if not accepted then
        self.scanning = false
        self.scanError = "read queue full"
        touch()
        done(false, self.scanError)
      end
    end, 60000)
  end

  local pumpThumbs

  local function runThumb(item)
    local dest = self.thumbPath(item)
    local tmp = dest .. ".part"
    self.thumbRunning = self.thumbRunning + 1
    util.run(M.thumbArgv(item.path, tmp, self.thumbSize), function(res)
      self.thumbRunning = self.thumbRunning - 1
      self.thumbQueued[item.path] = nil
      if res ~= nil and res.exitCode == 0 and noctalia.fileExists(tmp) then
        noctalia.renameFile(tmp, dest)
        local info = M.parseFfmpegInfo(res.stderr)
        item.thumb = dest
        -- A size from the header pass wins: it follows EXIF rotation, ffmpeg's does not.
        if tonumber(item.width) == nil or tonumber(item.height) == nil then
          item.width, item.height = info.width, info.height
        end
        item.color = info.color or item.color
      else
        item.thumbFailed = true
        if noctalia.fileExists(tmp) then
          noctalia.removeFile(tmp)
        end
      end
      self.dirtyIndex = true
      touch()
      local waiters = self.sizeWaiters[item.path]
      self.sizeWaiters[item.path] = nil
      for _, cb in ipairs(waiters or {}) do
        cb()
      end
      pumpThumbs()
    end, 60000)
  end

  pumpThumbs = function()
    while self.thumbRunning < M.THUMB_JOBS and #self.thumbQueue > 0 do
      local item = table.remove(self.thumbQueue, 1)
      if item.thumb == nil or not noctalia.fileExists(item.thumb) then
        runThumb(item)
      else
        self.thumbQueued[item.path] = nil
      end
    end
  end

  -- Visible items go to the front of the queue; background work appends.
  function self.requestThumb(item, urgent)
    if item == nil or item.thumbFailed or self.thumbQueued[item.path] then
      return
    end
    if self.canThumb ~= nil and not self.canThumb() then
      return
    end
    if item.thumb ~= nil and noctalia.fileExists(item.thumb) then
      return
    end
    if self.cacheDir() == nil then
      item.thumbFailed = true
      return
    end
    self.thumbQueued[item.path] = true
    noctalia.mkdirAll(util.joinPath(self.cacheDir(), "thumbs"))
    if urgent then
      table.insert(self.thumbQueue, 1, item)
    else
      table.insert(self.thumbQueue, item)
    end
    pumpThumbs()
  end

  -- Sizes for the whole library, read from file headers (scripts/sizes.py) in batches after
  -- every load and scan, independent of thumbnails: rotation needs them to give a portrait
  -- monitor portrait pictures, and the lazy thumbnail pass alone measured a few percent of a
  -- large library. Sizes are kept in the index; a thumbnail Clear does not touch them.
  M.SIZE_BATCH = 400

  local function finishSized(path)
    local waiters = self.sizeWaiters[path]
    self.sizeWaiters[path] = nil
    for _, cb in ipairs(waiters or {}) do
      cb()
    end
  end

  local function needsSize(it)
    return (tonumber(it.width) == nil or tonumber(it.height) == nil) and not self.sizeTried[it.path]
  end

  function self.startSizing()
    if self.sizing or self.workDir() == nil or (self.canSize ~= nil and not self.canSize()) then
      return
    end
    local batch = {}
    for _, it in ipairs(self.items) do
      if needsSize(it) then
        table.insert(batch, it.path)
        if #batch >= M.SIZE_BATCH then
          break
        end
      end
    end
    if #batch == 0 then
      return
    end
    self.sizing = true
    touch()
    noctalia.mkdirAll(self.workDir())
    local list = util.joinPath(self.workDir(), "sizes-list.txt")
    noctalia.writeFile(list, table.concat(batch, "\n") .. "\n")
    local argv = { "python3", util.joinPath(noctalia.pluginDir() or ".", "scripts/sizes.py"), list }
    util.run(argv, function(res)
      local text = res ~= nil and res.exitCode == 0 and res.stdout or ""
      if text == "" then
        util.log("wallpaper-station: size reader failed: " .. tostring(res and util.trim(res.stderr or "") or "not started"))
      end
      background("library-sizes", function()
        local n = 0
        for line in string.gmatch(text, "[^\n]+") do
          n = n + 1
          if n % 16 == 0 then
            step(16 * 10)
          end
          local w, h, path = string.match(line, "^([%d%-]+)\t([%d%-]+)\t(.+)$")
          local it = path and self.byPath[path]
          if it and tonumber(w) and tonumber(h) then
            it.width, it.height = tonumber(w), tonumber(h)
          end
        end
        -- Unreadable (or a failed run): not asked again this session; the thumbnail pass
        -- can still measure those.
        for _, path in ipairs(batch) do
          self.sizeTried[path] = true
        end
      end, function(ok, err)
        util.debug(string.format("library: size pass read %d files%s", #batch, ok and "" or (", failed: " .. tostring(err))))
        self.sizing = false
        self.dirtyIndex = true
        self.listVersion = self.listVersion + 1
        for _, path in ipairs(batch) do
          finishSized(path)
        end
        touch()
        if #batch >= M.SIZE_BATCH then
          self.timers.after(0, self.startSizing, "library-sizes")
        else
          self.flushIndex(true)
          self.startColors()
        end
      end)
    end, 120000)
  end

  -- Average colors for the whole library (scripts/colors.sh, ffmpeg with JPEGs decoded at
  -- an eighth of their size), in batches after the size pass, so the color ribbon and sort
  -- work long before every thumbnail exists (report 11, S17: 128 of 3,422 after minutes).
  M.COLOR_BATCH = 60
  M.COLOR_JOBS = 2
  M.COLOR_SCAN = 120
  M.COLOR_PUBLISH_MS = 10000

  function self.colorProgress()
    local known = 0
    for _, it in ipairs(self.items) do
      if it.color ~= nil then
        known = known + 1
      end
    end
    return known, #self.items
  end

  function self.startColors()
    if self.sizing or self.workDir() == nil or self.coloring >= M.COLOR_JOBS or (self.canColor ~= nil and not self.canColor()) then
      return
    end
    local claimed = self.colorClaimed or {}
    self.colorClaimed = claimed
    -- A cursor through the items, a bounded number per call, one batch per call: each
    -- callback stays small in a library of thousands.
    local batch, looked = {}, 0
    local i = self.colorCursor or 1
    while #batch < M.COLOR_BATCH and looked < M.COLOR_SCAN and i <= #self.items do
      local it = self.items[i]
      if it.color == nil and not self.colorTried[it.path] and not claimed[it.path] then
        table.insert(batch, it.path)
        claimed[it.path] = true
      end
      i = i + 1
      looked = looked + 1
    end
    self.colorCursor = i
    if #batch == 0 then
      if i <= #self.items then
        self.timers.after(0, self.startColors, "library-colors-scan")
      end
      return
    end
    self.coloring = self.coloring + 1
    self.colorSeq = (self.colorSeq or 0) + 1
    local seq = self.colorSeq
    noctalia.mkdirAll(self.workDir())
    local list = util.joinPath(self.workDir(), "colors-list-" .. seq .. ".txt")
    noctalia.writeFile(list, table.concat(batch, "\n") .. "\n")
    local argv = { "sh", util.joinPath(noctalia.pluginDir() or ".", "scripts/colors.sh"), list }
    util.run(argv, function(res)
      local text = res ~= nil and res.exitCode == 0 and res.stdout or ""
      if noctalia.fileExists(list) then
        noctalia.removeFile(list)
      end
      background("library-colors-" .. seq, function()
        local n = 0
        for line in string.gmatch(text, "[^\n]+") do
          n = n + 1
          if n % 16 == 0 then
            step(16 * 10)
          end
          local color, path = string.match(line, "^(#%x%x%x%x%x%x)\t(.+)$")
          local it = path and self.byPath[path]
          if it and it.color == nil then
            it.color = color
          end
        end
        for _, path in ipairs(batch) do
          claimed[path] = nil
          self.colorTried[path] = true
        end
      end, function(ok, err)
        util.debug(string.format("library: color pass read %d files%s", #batch, ok and "" or (", failed: " .. tostring(err))))
        self.coloring = self.coloring - 1
        self.dirtyIndex = true
        -- Queries see the new colors; at most every few seconds, since a new list version
        -- also rebuilds rotation's candidate lists.
        local now = util.nowMs()
        if self.coloring == 0 or now - (self.colorBumpAt or 0) >= M.COLOR_PUBLISH_MS then
          self.colorBumpAt = now
          self.listVersion = self.listVersion + 1
        end
        touch()
        self.timers.after(0, self.startColors, "library-colors-next-" .. seq)
      end)
    end, 600000)
    -- The second batch starts on a later tick.
    if self.coloring < M.COLOR_JOBS then
      self.timers.after(0, self.startColors, "library-colors-more")
    end
  end

  -- Calls cb once the item's size is known: the thumbnail pass reads it. Calls it right away
  -- when the size is known or cannot be measured (no ffmpeg, a file ffmpeg cannot read).
  function self.measure(item, cb)
    if tonumber(item.width) ~= nil and tonumber(item.height) ~= nil then
      cb()
      return
    end
    -- The size pass reads headers far faster than a thumbnail is made: wait for it.
    if self.sizing and needsSize(item) then
      self.sizeWaiters[item.path] = self.sizeWaiters[item.path] or {}
      table.insert(self.sizeWaiters[item.path], cb)
      return
    end
    -- Already queued behind background work: move it to the front.
    for i, queued in ipairs(self.thumbQueue) do
      if queued.path == item.path and i > 1 then
        table.remove(self.thumbQueue, i)
        table.insert(self.thumbQueue, 1, queued)
        break
      end
    end
    self.requestThumb(item, true)
    if not self.thumbQueued[item.path] then
      cb()
      return
    end
    self.sizeWaiters[item.path] = self.sizeWaiters[item.path] or {}
    table.insert(self.sizeWaiters[item.path], cb)
  end

  function self.backfill(limit)
    local n = 0
    for _, it in ipairs(self.items) do
      if n >= (limit or 50) then
        break
      end
      if it.thumb == nil and not it.thumbFailed and not self.thumbQueued[it.path] then
        self.requestThumb(it, false)
        n = n + 1
      end
    end
    return n
  end

  -- Thumbnail results arrive one by one; saving the whole index each time would cost a
  -- full encode per thumbnail, so saves are spaced out unless forced.
  function self.flushIndex(force)
    if self.dirtyIndex and (force or util.nowMs() - (self.lastSaveMs or 0) > 30000) then
      self.dirtyIndex = false
      self.lastSaveMs = util.nowMs()
      self.save()
      self.listVersion = self.listVersion + 1
    end
  end

  function self.get(path)
    return self.byPath[path]
  end

  -- Files shown in History, Favorites or Picks that live outside the library folders (a
  -- crop saved to the save folder, a kept download): tracked here so their cards still get
  -- a thumbnail and a size. Not saved; the thumbnail file itself is reused next time.
  self.extras = {}
  function self.extraItem(path)
    if type(path) ~= "string" or self.byPath[path] then
      return self.byPath[path]
    end
    local it = self.extras[path]
    if it == nil then
      local info = noctalia.fileInfo(path)
      if info == nil or info.isDir then
        return nil
      end
      it = { path = path, mtime = info.mtime, size = info.size, gif = util.isGif(path) }
      self.extras[path] = it
    end
    return it
  end

  return self
end

return M
