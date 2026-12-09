--!nonstrict
-- WallEverything panel: one browser for every wallpaper source.
--
-- Sources: the local library (image + video folders), favorites, moewalls.com, motionbgs.com,
-- wallhaven.cc and GitHub wallpaper collections. Listing, downloads and video previews run
-- in walls.py; applying goes to the service through noctalia.state ("command").

local HELPER = noctalia.pluginDir() .. "/walls.py"
-- runAsync kills a command after 5 s unless given a timeout (3rd argument, ms).
local HELPER_TIMEOUT_MS = 120000
local DATA_DIR = noctalia.pluginDataDir()
local FAVORITES_FILE = DATA_DIR .. "/favorites.json"
local CACHE_DIR = (noctalia.getenv("XDG_CACHE_HOME") or ((noctalia.getenv("HOME") or "") .. "/.cache")) .. "/noctalia/walleverything"
local THUMB_DIR = CACHE_DIR .. "/thumbs"
local FRAMES_DIR = CACHE_DIR .. "/frames"
local PROGRESS_FILE = CACHE_DIR .. "/download.json"
local CROPS_FILE = DATA_DIR .. "/crops.json"
local KEY_FILE = DATA_DIR .. "/wallhaven.key" -- written by helperArgs, read by walls.py
local writtenKey = nil -- key last written to KEY_FILE this session (nil: not yet)

local PANEL_WIDTH = 960
local PANEL_PADDING = 28
local COLUMNS = 4
local COLUMN_GAP = 12
local TILE_RADIUS = 12
local THUMB_MAX_CONCURRENT = 16
local PREVIEW_HEIGHT = 540
local POLL_MS = 250
local DETAIL_WIDTH = 1280 -- wsrv.nl width for the detail image of GitHub items
local CROP_MAX_ZOOM = 4

local BUILTIN_SOURCES = { "library", "favorites", "moewalls", "motionbgs", "wallhaven" }
local MIN_RES = { "", "1920x1080", "2560x1440", "3840x2160" }
local KINDS = { "", "image", "video" }
local SORTS = {
  library = { "new", "name", "size", "res", "random" },
  favorites = { "new", "name", "size", "res", "random" },
  github = { "name", "size", "res", "random" },
  wallhaven = { "date", "toplist", "views", "favorites", "random" },
}

-- ---------------------------------------------------------------- state

local closeButton = true
local sources = {}        -- source ids: builtins + "gh:owner/repo"
local sourceIndex = 0
local kindIndex = 0
local categories = {}     -- category values of the current source ("" = all is index 0)
local categoryIndex = 0
local minResIndex = 0
local sortIndex = 0
local randomSeed = 1
local query = ""
local page = 1
local hasNext = false
local total = nil
local items = {}
local loading = false
local errorMessage = ""
local probing = nil        -- {done, total} while walls.py reads image sizes of a GitHub repo
local requestSeq = 0
local needsInitialFetch = false

local thumbPaths = {}
local thumbPending = {}
local thumbQueue = {}
local thumbActive = 0

local favorites = {}      -- id -> item
local current = {}        -- output -> { kind, path } from the service

local preview = nil       -- item in the detail view
local detailImage = nil   -- larger image for the detail view (GitHub)
local targetIndex = 0     -- 0 = all outputs
local download = nil      -- { item, done, total, applyAfter = true | "crop" }
local crop = nil          -- { item, w, h, aspect, outW, zoom, px, py, busy } while cropping
local savedCrops = nil    -- item id -> { zoom, px, py }, loaded on first use
local pollMs = 0

local anim = nil          -- { id, dir, count, fps, index, accMs }
local animLoading = false
local animSeq = 0

local render
local enterCrop

-- ---------------------------------------------------------------- small helpers

local function tr(key)
  return noctalia.tr(key)
end

local function cfgString(key)
  local v = noctalia.getConfig(key)
  return if type(v) == "string" then v else ""
end

local function source()
  return sources[sourceIndex + 1] or "library"
end

local function sourceGroup(src)
  src = src or source()
  if src:sub(1, 3) == "gh:" then
    return "github"
  end
  return src
end

local function sourceLabel(src)
  if src:sub(1, 3) == "gh:" then
    return "GitHub · " .. src:sub(4)
  end
  return tr("sources." .. src)
end

local function sortOptions()
  return SORTS[sourceGroup()] or {}
end

local function kindFilterAvailable()
  local g = sourceGroup()
  return g == "library" or g == "favorites" or g == "github"
end

local function formatSize(bytes)
  bytes = tonumber(bytes) or 0
  if bytes <= 0 then
    return ""
  end
  if bytes >= 1048576 then
    return string.format("%.1f MB", bytes / 1048576)
  end
  return string.format("%d KB", math.floor(bytes / 1024))
end

local function itemMeta(item)
  local parts = {}
  if item.res and item.res ~= "" then
    table.insert(parts, (item.res:gsub("x", "×")))
  end
  local size = formatSize(item.size)
  if size ~= "" then
    table.insert(parts, size)
  end
  return table.concat(parts, " · ")
end

local function helperArgs(cmd)
  local argv = { "python3", HELPER, cmd, "--data-dir", DATA_DIR, "--cache-dir", CACHE_DIR }
  local imageDir, videoDir = cfgString("image_dir"), cfgString("video_dir")
  if imageDir ~= "" then
    table.insert(argv, "--image-dir")
    table.insert(argv, noctalia.expandPath(imageDir))
  end
  if videoDir ~= "" then
    table.insert(argv, "--video-dir")
    table.insert(argv, noctalia.expandPath(videoDir))
  end
  -- The API key goes through a file in the private data dir (0700), never on the command
  -- line, where any local process could read it from /proc/<pid>/cmdline.
  local key = cfgString("wallhaven_api_key")
  if key ~= "" then
    if key ~= writtenKey then
      noctalia.writeFile(KEY_FILE, key)
      writtenKey = key
    end
    table.insert(argv, "--wallhaven-key-file")
    table.insert(argv, KEY_FILE)
  elseif writtenKey ~= "" then
    noctalia.removeFile(KEY_FILE)
    writtenKey = ""
  end
  table.insert(argv, "--quality")
  table.insert(argv, if cfgString("motionbgs_quality") == "hd" then "hd" else "4k")
  return argv
end

local function decodeResult(res)
  local data = res and res.exitCode == 0 and noctalia.json.decode(res.stdout or "") or nil
  if type(data) == "table" then
    return data
  end
  if res and res.timedOut then
    return { ok = false, error = tr("errors.timeout") }
  end
  local detail = ""
  if res and res.stderr and res.stderr ~= "" then
    noctalia.log("walleverything: " .. res.stderr)
    -- The last stderr line (usually the Python exception) is shown, as plugin logs are easy to miss.
    detail = ": " .. (string.match(res.stderr, "([^\n]+)%s*$") or "")
  end
  return { ok = false, error = tr("errors.helper") .. detail }
end

local function sendCommand(cmd)
  cmd.nonce = noctalia.nowMs()
  noctalia.state.set("command", cmd)
end

-- "owner/name" (GitHub owners have no dots) from what people paste: owner/name, github.com/owner/name, https://…/name.git,
-- git@github.com:owner/name.git or a link into the repo (…/tree/main/dir). nil if it is not a repo.
local function normalizeRepo(value)
  local repo = noctalia.string.trim(tostring(value))
  repo = repo:gsub("^git@github%.com:", ""):gsub("^%a+://", ""):gsub("^www%.", ""):gsub("^github%.com/", "")
  local owner, name = repo:match("^([%w%-]+)/([%w%.%-_]+)")
  if not owner then
    return nil
  end
  name = name:gsub("%.git$", "")
  return owner .. "/" .. name
end

local function buildSources()
  sources = {}
  for _, s in ipairs(BUILTIN_SOURCES) do
    table.insert(sources, s)
  end
  local repos = noctalia.getConfig("github_repos")
  if type(repos) == "table" then
    for _, r in ipairs(repos) do
      local repo = normalizeRepo(r)
      if repo then
        table.insert(sources, "gh:" .. repo)
      end
    end
  end
  if sourceIndex >= #sources then
    sourceIndex = 0
  end
end

-- ---------------------------------------------------------------- favorites

local function loadFavorites()
  favorites = {}
  local text = noctalia.fileExists(FAVORITES_FILE) and noctalia.readFile(FAVORITES_FILE) or nil
  local list = text and noctalia.json.decode(text) or nil
  if type(list) == "table" then
    for _, f in ipairs(list) do
      if type(f) == "table" and f.id then
        favorites[f.id] = f
      end
    end
  end
end

local function saveFavorites()
  local list = {}
  for _, f in pairs(favorites) do
    table.insert(list, f)
  end
  noctalia.writeFile(FAVORITES_FILE, noctalia.json.encode(list))
end

local function toggleFavorite(item)
  if favorites[item.id] then
    favorites[item.id] = nil
    item.fav = false
  else
    local copy = table.clone(item)
    copy.fav = nil
    copy.downloaded = nil
    copy.mtime = math.floor(noctalia.nowMs() / 1000) -- "new" sort = most recently favorited
    favorites[item.id] = copy
    item.fav = true
  end
  saveFavorites()
  render()
end

-- ---------------------------------------------------------------- thumbnails

local function isUrl(s)
  return type(s) == "string" and (s:sub(1, 7) == "http://" or s:sub(1, 8) == "https://")
end

local function cacheName(id)
  local name = id:gsub("[^%w%-]", "_")
  if #name > 150 then
    name = name:sub(1, 100) .. "_" .. tostring(#id) .. name:sub(-40)
  end
  return name
end

local function thumbPath(item)
  return `{THUMB_DIR}/r-{cacheName(item.id)}.jpg`
end

local function pumpThumbs()
  while thumbActive < THUMB_MAX_CONCURRENT and #thumbQueue > 0 do
    local item = table.remove(thumbQueue, 1)
    local id = item.id
    if thumbPaths[id] == nil and not thumbPending[id] then
      local dest = thumbPath(item)
      if noctalia.fileExists(dest) then
        thumbPaths[id] = dest
      else
        thumbPending[id] = true
        thumbActive += 1
        local started = noctalia.download(item.thumb, dest, function(ok)
          thumbActive -= 1
          thumbPending[id] = nil
          if ok then
            thumbPaths[id] = dest
            render()
          end
          pumpThumbs()
        end)
        if not started then
          thumbActive -= 1
          thumbPending[id] = nil
          table.insert(thumbQueue, 1, item)
          break
        end
      end
    end
  end
end

local function queueThumbs()
  thumbQueue = {}
  for _, item in ipairs(items) do
    if isUrl(item.thumb) then
      table.insert(thumbQueue, item)
    elseif type(item.thumb) == "string" and item.thumb ~= "" then
      thumbPaths[item.id] = item.thumb -- local thumbnail made by walls.py
    end
  end
  pumpThumbs()
  render()
end

-- ---------------------------------------------------------------- listing

local function fetchCategories()
  local src = source()
  local argv = helperArgs("categories")
  table.insert(argv, "--source")
  table.insert(argv, src)
  noctalia.runAsync(argv, function(res)
    if src ~= source() then
      return
    end
    local data = decodeResult(res)
    categories = if data.ok and type(data.categories) == "table" then data.categories else {}
    render()
  end, HELPER_TIMEOUT_MS)
end

local function fetchItems(continueProbing)
  requestSeq += 1
  local seq = requestSeq
  loading = true
  errorMessage = ""
  if not continueProbing then
    probing = nil
  end
  render()

  local argv = helperArgs("list")
  local function add(k, v)
    if v ~= nil and v ~= "" then
      table.insert(argv, k)
      table.insert(argv, tostring(v))
    end
  end
  add("--source", source())
  add("--page", page)
  add("--query", noctalia.string.trim(query))
  add("--category", categories[categoryIndex] or "")
  add("--min-res", MIN_RES[minResIndex + 1])
  local sort = sortOptions()[sortIndex + 1] or ""
  add("--sort", sort)
  if sort == "random" then
    add("--seed", randomSeed)
  end
  if kindFilterAvailable() then
    add("--kind", KINDS[kindIndex + 1])
  end

  noctalia.runAsync(argv, function(res)
    if seq ~= requestSeq then
      return -- a newer request replaced this one
    end
    local data = decodeResult(res)
    if data.ok and type(data.probing) == "table" then
      -- walls.py reads image sizes a few seconds per run and saves them; ask again until done,
      -- but stop when a run learned nothing (offline, rate-limited) instead of looping forever.
      local before = probing and probing.done or -1
      if (tonumber(data.probing.done) or 0) <= before then
        loading, probing, items, hasNext, total = false, nil, {}, false, nil
        errorMessage = tr("errors.probe_stuck")
        render()
        return
      end
      probing = data.probing
      fetchItems(true)
      return
    end
    loading = false
    probing = nil
    if not data.ok then
      items, hasNext, total = {}, false, nil
      errorMessage = tostring(data.error or tr("errors.helper"))
      render()
      return
    end
    items = data.items or {}
    hasNext = data.hasNext == true
    total = tonumber(data.total)
    noctalia.runAsync({ "mkdir", "-p", THUMB_DIR }, function()
      queueThumbs()
    end)
  end, HELPER_TIMEOUT_MS)
end

local function refetch()
  page = 1
  fetchItems()
end

-- ---------------------------------------------------------------- preview animation

local function removeFrames()
  noctalia.runAsync({ "rm", "-rf", FRAMES_DIR })
end

local function stopAnim()
  animSeq += 1 -- a frames job still running is dropped (and its dir removed)
  anim = nil
  animLoading = false
  removeFrames()
end

local function startAnim(item)
  -- No removeFrames() here: it would race with the new job. Frames go in closeDetail().
  animSeq += 1
  anim = nil
  local seq = animSeq
  animLoading = true
  local dir = FRAMES_DIR .. "/" .. cacheName(item.id)
  local argv = helperArgs("frames")
  table.insert(argv, "--item")
  table.insert(argv, noctalia.json.encode(item))
  table.insert(argv, "--out")
  table.insert(argv, dir)
  noctalia.runAsync(argv, function(res)
    if seq ~= animSeq then
      noctalia.runAsync({ "rm", "-rf", dir })
      return
    end
    animLoading = false
    local data = decodeResult(res)
    if data.ok and (tonumber(data.count) or 0) > 0 then
      anim = { id = item.id, dir = dir, count = data.count, fps = tonumber(data.fps) or 10, index = 1, accMs = 0 }
      panel.setNeedsFrameTick(true)
    else
      noctalia.log("walleverything: preview: " .. tostring(data.error))
    end
    render()
  end, HELPER_TIMEOUT_MS)
end

local function framePath()
  return string.format("%s/f%03d.jpg", anim.dir, anim.index)
end

local function loadDetailImage(item)
  detailImage = nil
  if item.kind ~= "image" or item.path ~= "" and item.path ~= nil then
    return
  end
  if sourceGroup(item.source) ~= "github" then
    return
  end
  local url = "https://wsrv.nl/?url=" .. noctalia.string.urlEncode(item.url) .. "&w=" .. DETAIL_WIDTH .. "&output=jpg&q=85"
  local dest = `{FRAMES_DIR}/detail-{cacheName(item.id)}.jpg`
  noctalia.runAsync({ "mkdir", "-p", FRAMES_DIR }, function()
    noctalia.download(url, dest, function(ok)
      if ok and preview and preview.id == item.id then
        detailImage = dest
        render()
      end
    end)
  end)
end

local function openDetail(item)
  preview = item
  detailImage = nil
  if item.kind == "video" then
    startAnim(item)
  else
    loadDetailImage(item)
  end
  render()
end

local function closeDetail()
  crop = nil
  if preview ~= nil then
    preview = nil
    detailImage = nil
    stopAnim()
  end
end

-- ---------------------------------------------------------------- apply / download

local function outputTargets()
  if targetIndex == 0 then
    return nil -- all outputs
  end
  local outs = noctalia.outputs() or {}
  local o = outs[targetIndex]
  return if o then { o.name } else nil
end

local function applyItem(item)
  sendCommand({ action = "apply", path = item.path, kind = item.kind, outputs = outputTargets() })
  noctalia.notify("WallEverything", tr("applied") .. ": " .. item.title)
end

local function startDownload(item, applyAfter)
  if download ~= nil then
    return
  end
  download = { item = item, done = 0, total = tonumber(item.size) or 0, applyAfter = applyAfter }
  pollMs = 0
  noctalia.removeFile(PROGRESS_FILE)
  local argv = { "setsid", "-f" }
  for _, a in ipairs(helperArgs("fetch")) do
    table.insert(argv, a)
  end
  table.insert(argv, "--item")
  table.insert(argv, noctalia.json.encode(item))
  table.insert(argv, "--progress")
  table.insert(argv, PROGRESS_FILE)
  noctalia.runAsync({ "mkdir", "-p", CACHE_DIR }, function()
    noctalia.runAsync(argv) -- detached: keeps going when the panel closes
  end)
  panel.setNeedsFrameTick(true)
  render()
end

local function finishDownload(state)
  local d = download
  download = nil
  noctalia.removeFile(PROGRESS_FILE)
  if state.state == "done" and type(state.path) == "string" then
    d.item.path = state.path
    d.item.downloaded = true
    if favorites[d.item.id] then
      favorites[d.item.id].path = state.path
    end
    if d.applyAfter == "crop" then
      if preview and preview.id == d.item.id then
        enterCrop(d.item)
      end
    elseif d.applyAfter then
      applyItem(d.item)
    else
      noctalia.notify("WallEverything", tr("downloaded") .. ": " .. d.item.title)
    end
  else
    noctalia.notifyError("WallEverything", tr("errors.download") .. ": " .. tostring(state.error or "?"))
  end
  render()
end

local function pollDownload()
  if download == nil or not noctalia.fileExists(PROGRESS_FILE) then
    return
  end
  local text = noctalia.readFile(PROGRESS_FILE)
  local state = text and noctalia.json.decode(text) or nil
  if type(state) ~= "table" then
    return
  end
  if state.state == "downloading" then
    download.done = tonumber(state.done) or 0
    if (tonumber(state.total) or 0) > 0 then
      download.total = tonumber(state.total)
    end
    render()
  else
    finishDownload(state)
  end
end

local function setWallpaper(item)
  if item.path and item.path ~= "" then
    applyItem(item)
  else
    startDownload(item, true)
  end
end


-- ---------------------------------------------------------------- crop

-- The crop frame has the target output's aspect ratio. At zoom 1 it is the largest such frame that
-- fits the image; zoom z shrinks it by z. px/py (0..1) place it inside the room left over.

local function targetOutput()
  local outs = noctalia.outputs() or {}
  if targetIndex > 0 and outs[targetIndex] then
    return outs[targetIndex]
  end
  for _, o in ipairs(outs) do
    if o.focused then
      return o
    end
  end
  return outs[1]
end

local function loadCrops()
  if savedCrops == nil then
    local text = noctalia.fileExists(CROPS_FILE) and noctalia.readFile(CROPS_FILE) or nil
    local data = text and noctalia.json.decode(text) or nil
    savedCrops = if type(data) == "table" then data else {}
  end
  return savedCrops
end

local function cropRect(c)
  local w, h = c.w, c.h
  local cw, ch
  if w / h > c.aspect then
    ch = h
    cw = h * c.aspect
  else
    cw = w
    ch = w / c.aspect
  end
  cw /= c.zoom
  ch /= c.zoom
  return (w - cw) * c.px, (h - ch) * c.py, cw, ch
end

local function cropTarget()
  local o = targetOutput()
  local ow, oh = 16, 9
  local outW = 3840
  if o and (tonumber(o.width) or 0) > 0 and (tonumber(o.height) or 0) > 0 then
    ow, oh = o.width, o.height
    outW = math.floor(o.width * (tonumber(o.scale) or 1) + 0.5)
  end
  return ow / oh, outW
end

enterCrop = function(item)
  local aspect, outW = cropTarget()
  local saved = loadCrops()[item.id] or {}
  crop = { item = item, w = 0, h = 0, aspect = aspect, outW = outW,
    zoom = tonumber(saved.zoom) or 1, px = tonumber(saved.px) or 0.5, py = tonumber(saved.py) or 0.5, busy = true }
  stopAnim()
  local argv = helperArgs("dims")
  table.insert(argv, "--path")
  table.insert(argv, item.path)
  noctalia.runAsync(argv, function(res)
    if crop == nil or crop.item.id ~= item.id then
      return
    end
    local data = decodeResult(res)
    if data.ok and (tonumber(data.w) or 0) > 0 and (tonumber(data.h) or 0) > 0 then
      crop.w, crop.h, crop.busy = data.w, data.h, false
    else
      noctalia.notifyError("WallEverything", tr("errors.crop") .. ": " .. tostring(data.error))
      crop = nil
    end
    render()
  end, HELPER_TIMEOUT_MS)
  render()
end

local function leaveCrop()
  crop = nil
end

local function startCrop(item)
  if item.path and item.path ~= "" then
    enterCrop(item)
  else
    startDownload(item, "crop")
  end
end

local function applyCrop()
  local c = crop
  if c == nil or c.busy then
    return
  end
  local x, y, cw, ch = cropRect(c)
  x, y, cw, ch = math.floor(x), math.floor(y), math.floor(cw), math.floor(ch)
  local crops = loadCrops()
  crops[c.item.id] = { zoom = c.zoom, px = c.px, py = c.py }
  noctalia.writeFile(CROPS_FILE, noctalia.json.encode(crops))
  c.busy = true
  render()
  local argv = helperArgs("crop")
  table.insert(argv, "--path")
  table.insert(argv, c.item.path)
  table.insert(argv, "--rect")
  table.insert(argv, `{x}:{y}:{cw}:{ch}`)
  table.insert(argv, "--width")
  table.insert(argv, tostring(c.outW))
  noctalia.runAsync(argv, function(res)
    local data = decodeResult(res)
    if crop == c then
      c.busy = false
    end
    if data.ok and type(data.path) == "string" then
      sendCommand({ action = "apply", path = data.path, kind = "image", outputs = outputTargets() })
      noctalia.notify("WallEverything", tr("applied") .. ": " .. c.item.title)
    else
      noctalia.notifyError("WallEverything", tr("errors.crop") .. ": " .. tostring(data.error))
    end
    render()
  end, HELPER_TIMEOUT_MS)
end

local function openInMpv(item)
  local argv = helperArgs("preview")
  table.insert(argv, "--item")
  table.insert(argv, noctalia.json.encode(item))
  noctalia.runAsync(argv, function(res)
    local data = decodeResult(res)
    if not data.ok then
      noctalia.notifyError("WallEverything", tostring(data.error))
      return
    end
    noctalia.runAsync({ "setsid", "-f", "mpv", "--loop-file=inf", "--mute=yes", "--really-quiet",
      "--title=" .. item.title, data.url })
  end, HELPER_TIMEOUT_MS)
end

-- ---------------------------------------------------------------- UI pieces

local function tileSize()
  local gridWidth = PANEL_WIDTH - PANEL_PADDING
  local w = math.floor((gridWidth - COLUMN_GAP * (COLUMNS - 1)) / COLUMNS)
  return w, math.floor(w * 9 / 16)
end

local function itemTile(item)
  local w, h = tileSize()
  local thumb = thumbPaths[item.id]
  local onClick = function()
    openDetail(item)
  end
  local border = if item.downloaded then "primary" else "outline_variant"
  local frame = if thumb
    then ui.image({ width = w, height = h, path = thumb, fit = "cover", radius = TILE_RADIUS, border = border, borderWidth = 1, onClick = onClick })
    else ui.box({ width = w, height = h, fill = "surface_container", radius = TILE_RADIUS, border = border, borderWidth = 1, onClick = onClick })
  local titleRow = {}
  if item.kind == "video" then
    table.insert(titleRow, ui.glyph({ name = "movie", size = 12, color = "primary" }))
  end
  table.insert(titleRow, ui.label({ text = item.title, fontSize = 11, color = "on_surface", maxLines = 1, flexGrow = 1 }))
  if favorites[item.id] then
    table.insert(titleRow, ui.glyph({ name = "star-filled", size = 12, color = "tertiary" }))
  end
  return ui.column({ key = item.id, gap = 3, flexGrow = 1, align = "stretch", width = w }, {
    frame,
    ui.row({ gap = 4, align = "center" }, titleRow),
    ui.label({ text = itemMeta(item), fontSize = 10, color = "on_surface_variant", maxLines = 1 }),
  })
end

local function grid()
  if loading then
    local text = tr("loading")
    if probing then
      text = `{tr("indexing")} {probing.done or 0} / {probing.total or 0}`
    elseif sourceGroup() == "github" and (minResIndex > 0 or sortOptions()[sortIndex + 1] == "res") then
      text = tr("indexing") .. " …"
    end
    return ui.label({ text = text, color = "on_surface_variant" })
  end
  if errorMessage ~= "" then
    return ui.label({ text = errorMessage, color = "error" })
  end
  if #items == 0 then
    return ui.label({ text = tr("empty"), color = "on_surface_variant" })
  end
  local rows, row = {}, {}
  for i, item in ipairs(items) do
    table.insert(row, itemTile(item))
    if #row == COLUMNS or i == #items then
      while #row < COLUMNS do
        table.insert(row, ui.box({ flexGrow = 1 }))
      end
      table.insert(rows, ui.row({ gap = COLUMN_GAP, align = "start" }, row))
      row = {}
    end
  end
  return ui.column({ gap = 14, align = "stretch" }, rows)
end

local function labels(prefix, values)
  local out = {}
  for i, v in ipairs(values) do
    out[i] = tr(prefix .. (if v == "" then "any" else v))
  end
  return out
end

local function categoryLabels()
  local out = { tr("category_all") }
  for _, c in ipairs(categories) do
    table.insert(out, c)
  end
  return out
end

local function filters()
  local row1 = {
    ui.select({ key = "source", options = (function()
      local l = {}
      for i, s in ipairs(sources) do
        l[i] = sourceLabel(s)
      end
      return l
    end)(), selectedIndex = sourceIndex, onChange = "onSourceChange", width = 250, controlSize = "sm" }),
  }
  if kindFilterAvailable() then
    table.insert(row1, ui.select({ key = "kind", options = labels("kinds.", KINDS), selectedIndex = kindIndex,
      onChange = "onKindChange", width = 130, controlSize = "sm" }))
  end
  table.insert(row1, ui.select({ key = "category_" .. source(), options = categoryLabels(), selectedIndex = categoryIndex,
    onChange = "onCategoryChange", width = 170, controlSize = "sm" }))
  table.insert(row1, ui.select({ key = "minres", options = labels("min_res.", MIN_RES), selectedIndex = minResIndex,
    onChange = "onMinResChange", width = 150, controlSize = "sm" }))
  local sorts = sortOptions()
  if #sorts > 0 then
    table.insert(row1, ui.select({ key = "sort_" .. sourceGroup(), options = labels("sorts.", sorts), selectedIndex = sortIndex,
      onChange = "onSortChange", flexGrow = 1, controlSize = "sm" }))
  end
  if sourceGroup() == "github" then
    table.insert(row1, ui.button({ key = "ghrefresh", glyph = "refresh", variant = "ghost", controlSize = "sm",
      tooltip = tr("refresh_repo"), enabled = not loading, onClick = "onRefreshRepo" }))
  end
  return ui.column({ gap = 8, align = "stretch" }, {
    ui.row({ gap = 8, align = "center" }, row1),
    ui.row({ gap = 8, align = "center" }, {
      ui.input({ key = "search", placeholder = tr("search_placeholder"), value = query, flexGrow = 1, controlSize = "sm",
        onChange = "onSearchChange", onSubmit = "onSearchSubmit" }),
      ui.button({ text = tr("search"), glyph = "search", variant = "primary", controlSize = "sm", onClick = "onSearchClicked", enabled = not loading }),
    }),
  })
end

local function currentSummary()
  local parts = {}
  local anyVideo = false
  for _, o in ipairs(noctalia.outputs() or {}) do
    local c = current[o.name]
    if c and c.path and c.path ~= "" then
      local name = c.path:match("([^/]+)$") or c.path
      table.insert(parts, `{o.name}: {if c.kind == "video" then "▶ " else ""}{name}`)
      anyVideo = anyVideo or c.kind == "video"
    end
  end
  return table.concat(parts, "   "), anyVideo
end

local function footer()
  local summary, anyVideo = currentSummary()
  local right = {
    ui.button({ key = "rotate", glyph = "arrows-shuffle", variant = "ghost", controlSize = "sm", tooltip = tr("rotate_now"),
      onClick = function() sendCommand({ action = "rotate" }) end }),
  }
  if anyVideo then
    table.insert(right, 1, ui.button({ key = "stopvideo", text = tr("stop_video"), glyph = "player-stop", variant = "ghost",
      controlSize = "sm", onClick = function() sendCommand({ action = "stop-video" }) end }))
  end
  return ui.row({ align = "center", gap = 8 }, {
    ui.label({ text = summary, fontSize = 11, color = "on_surface_variant", maxLines = 1, flexGrow = 1 }),
    ui.button({ key = "prev", glyph = "chevron-left", variant = "ghost", controlSize = "sm", onClick = "onPrevPage", enabled = not loading and page > 1 }),
    ui.label({ text = `{tr("page")} {page}` .. (if total then ` · {total}` else ""), color = "on_surface_variant", fontSize = 12 }),
    ui.button({ key = "next", glyph = "chevron-right", variant = "ghost", controlSize = "sm", onClick = "onNextPage", enabled = not loading and hasNext }),
    ui.row({ gap = 4, align = "center" }, right),
  })
end

local function browseView()
  return ui.column({ key = "browse", visible = preview == nil, flexGrow = 1, gap = 12, align = "stretch" }, {
    filters(),
    ui.scroll({ flexGrow = 1 }, { grid() }),
    footer(),
  })
end

local function downloadStatus()
  if download == nil then
    return nil
  end
  local progress = if download.total > 0 then math.min(1, download.done / download.total) else 0
  local text = formatSize(download.done)
  if download.total > 0 then
    text ..= " / " .. formatSize(download.total)
  end
  return ui.row({ gap = 8, align = "center" }, {
    ui.label({ text = `{tr("downloading")} {text}`, color = "on_surface_variant", fontSize = 12 }),
    ui.progress({ width = 180, height = 6, radius = 3, progress = progress, fill = "primary", track = "surface_container" }),
  })
end

local function targetLabels()
  local out = { tr("all_monitors") }
  for _, o in ipairs(noctalia.outputs() or {}) do
    local vendor = (o.description or ""):match("^([^%-]+)") or ""
    vendor = noctalia.string.trim(vendor)
    if #vendor > 18 then
      vendor = vendor:sub(1, 18) .. "…"
    end
    table.insert(out, if vendor ~= "" then `{o.name} · {vendor}` else o.name)
  end
  return out
end

local function cropSlider(key, label, value, min, max, step, enabled, onChange)
  return ui.column({ gap = 4, align = "stretch", flexGrow = 1 }, {
    ui.label({ text = label, fontSize = 12, color = "on_surface_variant" }),
    ui.slider({ key = key, min = min, max = max, step = step, value = value, enabled = enabled, onChange = onChange }),
  })
end

local function cropView()
  local c = crop
  local item = c.item
  local maxW, maxH = PANEL_WIDTH - PANEL_PADDING, PREVIEW_HEIGHT
  local vw = math.min(maxW, maxH * c.aspect)
  local vh = vw / c.aspect
  local viewport
  if c.w > 0 then
    local x, y, cw, ch = cropRect(c)
    local s = vw / cw
    viewport = ui.column({ key = "cropview", width = vw, height = vh, clip = true, radius = TILE_RADIUS, fill = "surface_container" }, {
      ui.image({ key = "cropimg", path = item.path, width = c.w * s, height = c.h * s, fit = "stretch",
        translateX = -x * s, translateY = -y * s }),
    })
  else
    viewport = ui.box({ width = vw, height = vh, fill = "surface_container", radius = TILE_RADIUS })
  end
  -- room to move: at zoom 1 one axis always fills the frame
  local roomX, roomY = false, false
  if c.w > 0 then
    local _, _, cw, ch = cropRect(c)
    roomX = c.w - cw >= 1
    roomY = c.h - ch >= 1
  end
  local ready = not c.busy and c.w > 0

  local status = if c.w == 0 then tr("crop_loading") elseif c.busy then tr("crop_working") else `{c.w}×{c.h} · {string.format("%.2f", c.zoom)}×`

  return ui.column({ key = "crop", flexGrow = 1, gap = 12, align = "stretch" }, {
    ui.row({ justify = "center" }, { viewport }),
    ui.row({ gap = 16, align = "center" }, {
      cropSlider("cropzoom", tr("crop_zoom"), c.zoom, 1, CROP_MAX_ZOOM, 0.05, ready, function(v)
        c.zoom = tonumber(v) or 1
        render()
      end),
      cropSlider("cropx", tr("crop_x"), c.px * 100, 0, 100, 1, ready and roomX, function(v)
        c.px = (tonumber(v) or 50) / 100
        render()
      end),
      cropSlider("cropy", tr("crop_y"), c.py * 100, 0, 100, 1, ready and roomY, function(v)
        c.py = (tonumber(v) or 50) / 100
        render()
      end),
    }),
    ui.row({ gap = 8, align = "center" }, {
      ui.label({ text = item.title, fontSize = 15, fontWeight = "bold", color = "on_surface", maxLines = 1, flexGrow = 1 }),
      ui.label({ text = status, color = "on_surface_variant", fontSize = 12, maxLines = 1 }),
    }),
    ui.row({ align = "center", gap = 8 }, {
      ui.button({ key = "cropback", text = tr("back"), glyph = "chevron-left", variant = "ghost",
        onClick = function() leaveCrop(); render() end }),
      ui.box({ flexGrow = 1 }),
      ui.button({ key = "cropreset", text = tr("crop_reset"), glyph = "refresh", variant = "ghost", enabled = ready,
        onClick = function() c.zoom, c.px, c.py = 1, 0.5, 0.5; render() end }),
      ui.select({ key = "target", options = targetLabels(), selectedIndex = targetIndex, onChange = "onTargetChange", width = 190 }),
      ui.button({ key = "cropapply", glyph = "wallpaper", variant = "primary", text = tr("set_wallpaper"), enabled = ready,
        onClick = applyCrop }),
    }),
  })
end

local function detailView()
  if crop ~= nil and preview and crop.item.id == preview.id then
    return cropView()
  end
  local item = preview
  local busyHere = download ~= nil and download.item.id == item.id
  local local_ = item.path ~= nil and item.path ~= ""

  local actions = {
    ui.button({ key = "fav", glyph = if favorites[item.id] then "star-filled" else "star", variant = "ghost",
      tooltip = tr("favorite"), onClick = function() toggleFavorite(item) end }),
  }
  if item.kind == "video" then
    table.insert(actions, ui.button({ key = "mpv", glyph = "external-link", variant = "ghost", tooltip = tr("open_mpv"),
      onClick = function() openInMpv(item) end }))
  end
  if local_ then
    table.insert(actions, ui.button({ key = "folder", glyph = "folder", variant = "ghost", tooltip = tr("show_folder"),
      onClick = function() noctalia.revealPath(item.path) end }))
  else
    table.insert(actions, ui.button({ key = "download", glyph = "download", variant = "outline", text = tr("download"),
      enabled = download == nil, onClick = function() startDownload(item, false) end }))
  end
  if item.kind == "image" then
    table.insert(actions, ui.button({ key = "crop", glyph = "crop", variant = "outline", text = tr("crop"),
      tooltip = tr("crop_tooltip"), enabled = download == nil or local_,
      onClick = function() startCrop(item) end }))
  end
  table.insert(actions, ui.select({ key = "target", options = targetLabels(), selectedIndex = targetIndex,
    onChange = "onTargetChange", width = 190 }))
  table.insert(actions, ui.button({ key = "apply", glyph = "wallpaper", variant = "primary",
    text = if busyHere then tr("downloading") else tr("set_wallpaper"), enabled = download == nil or busyHere == false and local_,
    onClick = function() setWallpaper(item) end }))

  local path
  if anim and anim.id == item.id then
    path = framePath()
  elseif item.kind == "image" and local_ then
    path = item.path
  else
    path = detailImage or thumbPaths[item.id]
  end
  local image = if path
    then ui.image({ width = PANEL_WIDTH - PANEL_PADDING, height = PREVIEW_HEIGHT, path = path, fit = "contain", radius = TILE_RADIUS })
    else ui.box({ width = PANEL_WIDTH - PANEL_PADDING, height = PREVIEW_HEIGHT, fill = "surface_container", radius = TILE_RADIUS })

  local info = { sourceLabel(item.source) }
  if item.category and item.category ~= "" then
    table.insert(info, item.category)
  end
  local meta = itemMeta(item)
  if meta ~= "" then
    table.insert(info, meta)
  end
  if animLoading then
    table.insert(info, 1, tr("preview_loading"))
  end

  return ui.column({ key = "detail", flexGrow = 1, gap = 12, align = "stretch" }, {
    ui.scroll({ flexGrow = 1 }, { image }),
    ui.row({ gap = 8, align = "center" }, {
      ui.label({ text = item.title, fontSize = 15, fontWeight = "bold", color = "on_surface", maxLines = 1, flexGrow = 1 }),
      ui.label({ text = table.concat(info, " · "), color = "on_surface_variant", fontSize = 12, maxLines = 1 }),
    }),
    ui.row({ align = "center", gap = 8 }, {
      ui.button({ key = "back", text = tr("back"), glyph = "chevron-left", variant = "ghost", onClick = "onBack" }),
      downloadStatus() or ui.box({ flexGrow = 1 }),
      ui.box({ flexGrow = 1 }),
      ui.row({ gap = 6, align = "center" }, actions),
    }),
  })
end

render = function()
  local header = {
    ui.glyph({ name = "photo", size = 18, color = "primary" }),
    ui.label({ text = "WallEverything", fontSize = 16, fontWeight = "bold", color = "on_surface", flexGrow = 1 }),
  }
  if preview == nil then
    local status = downloadStatus()
    if status then
      table.insert(header, status)
    end
  end
  table.insert(header, ui.button({ glyph = "settings", variant = "ghost", tooltip = tr("settings_button"),
    onClick = function() noctalia.openSettings() end }))
  if closeButton then
    table.insert(header, ui.button({ glyph = "close", variant = "ghost", onClick = "onCloseClicked" }))
  end
  local children = { ui.row({ align = "center", gap = 8 }, header), browseView() }
  if preview ~= nil then
    table.insert(children, detailView())
  end
  panel.render(ui.column({ flexGrow = 1, gap = 12, align = "stretch" }, children))
end

-- ---------------------------------------------------------------- lifecycle

noctalia.state.watch("current", function(value)
  if type(value) == "table" then
    current = value
    render()
  end
end)

function onOpen(_context)
  closeButton = noctalia.getSetting("shell.show_close_buttons") ~= false
  loadFavorites()
  local before = #sources
  buildSources()
  if before ~= #sources then
    categories = {}
  end
  current = noctalia.state.get("current") or current
  -- Leftover preview frames; thumbnails are pruned by walls.py (prune_thumbs).
  noctalia.runAsync({ "rm", "-rf", FRAMES_DIR })
  if #items == 0 and not loading then
    needsInitialFetch = true -- next frame: a freshly loaded script has little CPU budget left
  end
  panel.setNeedsFrameTick(true)
  render()
end

function onClose()
  closeDetail()
  render() -- a reopened panel starts from the last tree, which must not name deleted frames
end

function onExit()
  removeFrames()
end

function onFrameTick(deltaMs)
  if needsInitialFetch then
    needsInitialFetch = false
    fetchCategories()
    fetchItems()
  end
  if download == nil and anim == nil then
    panel.setNeedsFrameTick(false)
    return
  end
  if download ~= nil then
    pollMs += deltaMs
    if pollMs >= POLL_MS then
      pollMs = 0
      pollDownload()
    end
  end
  if anim ~= nil then
    anim.accMs += deltaMs
    local step = 1000 / anim.fps
    if anim.accMs >= step then
      anim.index = (anim.index + math.floor(anim.accMs / step) - 1) % anim.count + 1
      anim.accMs %= step
      render()
    end
  end
end

-- ---------------------------------------------------------------- events

function onSourceChange(index, _text)
  sourceIndex = tonumber(index) or 0
  -- The search text is kept and applied to the new source: clearing only the variable left the old
  -- text visible in the input while the list ignored it.
  categories, categoryIndex, sortIndex = {}, 0, 0
  if not kindFilterAvailable() then
    kindIndex = 0
  end
  fetchCategories()
  refetch()
end

function onRefreshRepo()
  -- The file list and image sizes of a repo are cached forever; this is the only way to refresh them.
  local argv = helperArgs("reset-gh")
  table.insert(argv, "--source")
  table.insert(argv, source())
  loading = true
  render()
  noctalia.runAsync(argv, function()
    fetchCategories()
    refetch()
  end, HELPER_TIMEOUT_MS)
end

function onKindChange(index, _text)
  kindIndex = tonumber(index) or 0
  refetch()
end

function onCategoryChange(index, _text)
  categoryIndex = tonumber(index) or 0
  refetch()
end

function onMinResChange(index, _text)
  minResIndex = tonumber(index) or 0
  refetch()
end

function onSortChange(index, _text)
  sortIndex = tonumber(index) or 0
  randomSeed = math.floor(noctalia.nowMs() % 100000) -- a new shuffle every time "random" is picked
  refetch()
end

function onSearchChange(value)
  query = value
end

function onSearchSubmit(value)
  query = value
  refetch()
end

function onSearchClicked()
  refetch()
end

function onPrevPage()
  if page > 1 then
    page -= 1
    fetchItems()
  end
end

function onNextPage()
  if hasNext then
    page += 1
    fetchItems()
  end
end

function onTargetChange(index, _text)
  targetIndex = tonumber(index) or 0
  if crop ~= nil then
    crop.aspect, crop.outW = cropTarget()
  end
  render()
end

function onBack()
  closeDetail()
  render()
end

function onCloseClicked()
  panel.close()
end
