--!nonstrict
-- The themes.omarchy.org catalog: Omarchy's community themes, with a CDN
-- thumbnail, colors, stars, tags and a hue bucket for each.
--
-- Luau under Noctalia's per-callback CPU budget is slow, so everything
-- costly happens once, at load, spread over callbacks: entries are decoded a
-- few milliseconds' worth at a time, then each sort order is built in a
-- callback of its own. Filtering in the panel only walks a sorted list.

local themes = require("./themes.luau")

local C = {}

C.PAGE_URL = "https://themes.omarchy.org/themes/"

C.SORT_KEYS = { "popular", "newest", "updated", "name", "featured" }
C.SORT_LABELS = { "Most stars", "Newest", "Recently updated", "Name", "Featured first" }

-- The catalog's own hue buckets, with a chip color for each.
C.HUES = { "blue", "teal", "green", "yellow", "orange", "red", "pink", "purple", "gray" }
C.HUE_SWATCH = {
  blue = "#4a7fd8", teal = "#2aa198", green = "#5fa84f", yellow = "#d8b34a", orange = "#e07b39",
  red = "#d04848", pink = "#e06aa8", purple = "#9a6ad8", gray = "#8a8a8a",
}

local cache = nil -- { stamp, items }

function C.thumbDir() return noctalia.pluginDataDir() .. "/market-thumbs" end

-- The catalog's colors are already #rrggbb; just check.
local function hex(v, fallback)
  if type(v) == "string" and #v == 7 and v:match("^#%x+$") then return v:lower() end
  return fallback
end

-- Keeps only what the panel shows.
local function compact(t)
  local c = if type(t.colors) == "table" then t.colors else {}
  local bg = hex(c.background, "#202020")
  local fg = hex(c.foreground, "#d0d0d0")
  local function role(name, alt)
    return hex(c[name], hex(c[alt or ""], fg))
  end
  local name = if type(t.name) == "string" then t.name else t.slug
  local author = (type(t.author) == "table" and type(t.author.login) == "string" and t.author.login) or ""
  local tags = if type(t.tags) == "table" then t.tags else {}
  local preview = if type(t.preview) == "table" then t.preview else {}
  local bgs = if type(t.backgrounds) == "table" then t.backgrounds else {}
  local hue = if type(t.hue) == "string" then t.hue else ""
  -- What its backgrounds folder holds, for the Animated filter and previews.
  local stills, videos, intros, loops = {}, 0, 0, 0
  local videoFiles, introStems, loopStems = {}, {}, {}
  local function stem(path) return ((path:match("([^/]+)$") or path):gsub("%.[%w]+$", "")) end
  for _, f in ipairs(if type(t.installed_files) == "table" then t.installed_files else {}) do
    if type(f) == "string" then
      local lower = f:lower()
      if lower:sub(1, 19) == "backgrounds/intros/" then
        intros += 1
        introStems[stem(f)] = true
      elseif lower:sub(1, 18) == "backgrounds/loops/" then
        loops += 1
        loopStems[stem(f)] = true
      elseif lower:sub(1, 12) == "backgrounds/" and not lower:find("/", 13, true) then
        local ext = lower:match("%.(%w+)$")
        if ext == "jpg" or ext == "jpeg" or ext == "png" or ext == "webp" or ext == "gif" then
          table.insert(stills, f:sub(13))
        elseif ext == "mp4" or ext == "webm" or ext == "mkv" or ext == "mov" then
          videos += 1
          table.insert(videoFiles, f:sub(13))
        end
      end
    end
  end
  table.sort(stills, function(a, b)
    local na, nb = tonumber(a:match("^(%d+)")), tonumber(b:match("^(%d+)"))
    if na and nb and na ~= nb then return na < nb end
    if (na == nil) ~= (nb == nil) then return na ~= nil end
    return a < b
  end)
  local owner, repoName = nil, nil
  if type(t.repo) == "string" then
    owner, repoName = t.repo:match("^https://github%.com/([%w%-_%.]+)/([%w%-_%.]+)")
    if repoName then repoName = repoName:gsub("%.git$", "") end
  end
  return {
    slug = t.slug,
    name = name,
    lname = name:lower(),
    repo = t.repo,
    author = author,
    description = if type(t.description) == "string" then t.description else "",
    mode = if t.mode == "light" then "light" else "dark",
    hue = hue,
    stars = tonumber(t.stars) or 0,
    featured = t.featured == true,
    added = if type(t.added_at) == "string" then t.added_at else "",
    pushed = if type(t.pushed_at) == "string" then t.pushed_at else "",
    search = (name .. " " .. author .. " " .. table.concat(tags, " ") .. " " .. hue):lower(),
    thumb = preview.thumb,
    placeholder = hex(preview.placeholder, bg),
    commit = tostring(t.commit or ""),
    hasVideo = bgs.has_video == true,
    stills = stills,
    videos = videos,
    videoFiles = videoFiles,
    introStems = introStems,
    loopStems = loopStems,
    intros = intros,
    loops = loops,
    animated = bgs.has_video == true or videos > 0 or intros > 0 or loops > 0,
    github = if owner and repoName then owner .. "/" .. repoName else nil,
    wallpapers = tonumber(bgs.count) or 0,
    bytes = tonumber(bgs.total_bytes) or 0,
    swatches = {
      bg, role("accent", "blue"), role("red"), role("green"), role("yellow"),
      role("blue"), role("magenta"), role("cyan"), fg,
    },
  }
end

local SORTS = {
  featured = function(a, b)
    if a.featured ~= b.featured then return a.featured end
    if a.stars ~= b.stars then return a.stars > b.stars end
    return a.lname < b.lname
  end,
  popular = function(a, b)
    if a.stars ~= b.stars then return a.stars > b.stars end
    return a.lname < b.lname
  end,
  newest = function(a, b)
    if a.added ~= b.added then return a.added > b.added end
    return a.lname < b.lname
  end,
  updated = function(a, b)
    if a.pushed ~= b.pushed then return a.pushed > b.pushed end
    return a.lname < b.lname
  end,
  name = function(a, b) return a.lname < b.lname end,
}

local sorted = {} -- sort key -> { items, list }

function C.sorted(items, key)
  local s = sorted[key]
  if s and s.items == items then return s.list end
  local list = table.clone(items)
  table.sort(list, SORTS[key] or SORTS.popular)
  sorted[key] = { items = items, list = list }
  return list
end

local function yield(fn)
  themes.defer(fn)
end

-- cb(items or nil, err). The catalog is about 800 KB of compact JSON;
-- decoding it whole would blow the budget, so each theme's entry is cut out
-- with a plain search and decoded on its own.
function C.load(cb)
  local fetch = themes.fetchCatalog
  if noctalia.getSetting("shell.offline_mode") == true then
    fetch = function(done)
      done(noctalia.readFile(noctalia.pluginDataDir() .. "/catalog.json"), "Noctalia is in offline mode")
    end
  end
  fetch(function(body, err)
    if not body then
      cb(nil, err)
      return
    end
    local stamp = body:match('"generated_at":"([^"]+)"') or tostring(#body)
    if cache and cache.stamp == stamp then
      cb(cache.items)
      return
    end
    local marker = '{"slug":"'
    local items, pos = {}, 1

    local k = 0
    local function sortNext()
      k += 1
      local key = C.SORT_KEYS[k]
      if not key then
        cache = { stamp = stamp, items = items }
        cb(items)
        return
      end
      C.sorted(items, key)
      yield(sortNext)
    end

    local parseSome
    local function step()
      local ok, err = pcall(parseSome)
      if not ok then cb(nil, "Couldn't read the themes.omarchy.org catalog: " .. tostring(err)) end
    end

    parseSome = function()
      local t0 = os.clock()
      while os.clock() - t0 < 0.008 do
        local s = body:find(marker, pos, true)
        if not s then
          yield(sortNext)
          return
        end
        local nxt = body:find(marker, s + 1, true)
        local chunk = body:sub(s, (nxt or (#body + 1)) - 1)
        pos = nxt or (#body + 1)
        -- Each entry ends "}," except the last, which ends "}]}". (Plain
        -- checks: an end-anchored gsub costs milliseconds per entry here.)
        if chunk:sub(-1) == "," then
          chunk = chunk:sub(1, -2)
        elseif chunk:sub(-3) == "}]}" then
          chunk = chunk:sub(1, -3)
        end
        local ok, t = pcall(noctalia.json.decode, chunk)
        if ok and type(t) == "table" and type(t.slug) == "string" and type(t.repo) == "string" then
          table.insert(items, compact(t))
        end
      end
      yield(step)
    end
    yield(step)
  end)
end

local memo = nil

-- Items matching a search string, mode ("all"/"dark"/"light") and hue (""
-- for any), in the given sort. The last answer is kept, since the panel
-- re-renders each time a thumbnail arrives.
function C.query(items, text, mode, hue, sortKey, animated)
  local key = table.concat({ text or "", mode, hue, sortKey, if animated then "a" else "" }, "\0")
  if memo and memo.items == items and memo.key == key then return memo.out end
  local list = C.sorted(items, sortKey)
  local words = {}
  for w in (text or ""):lower():gmatch("%S+") do table.insert(words, w) end
  local out
  if #words == 0 and mode == "all" and hue == "" and not animated then
    out = list
  else
    out = {}
    for _, it in ipairs(list) do
      local ok = (mode == "all" or it.mode == mode) and (hue == "" or it.hue == hue) and (not animated or it.animated)
      if ok then
        for _, w in ipairs(words) do
          if not it.search:find(w, 1, true) then
            ok = false
            break
          end
        end
      end
      if ok then table.insert(out, it) end
    end
  end
  memo = { items = items, key = key, out = out }
  return out
end

function C.thumbPath(item)
  local slug = item.slug:gsub("[^%w%-_%.]", "_")
  return C.thumbDir() .. "/" .. slug .. "-" .. item.commit:sub(1, 10) .. ".webp"
end

function C.thumbIfPresent(item)
  local p = C.thumbPath(item)
  if noctalia.fileExists(p) then return p end
  return nil
end

function C.fetchThumb(item, cb)
  if type(item.thumb) ~= "string" or not item.thumb:match("^https://") then
    cb(false)
    return
  end
  noctalia.mkdirAll(C.thumbDir())
  local accepted = noctalia.download(item.thumb, C.thumbPath(item), function(ok) cb(ok) end)
  if not accepted then cb(false) end
end

---------------------------------------------------------------------------
-- Wallpaper previews: a theme's stills, fetched from its repo at the
-- catalog's commit and shrunk to card size. Only the theme being previewed
-- is kept; the full-size downloads are deleted once shrunk.
---------------------------------------------------------------------------

function C.previewRoot() return noctalia.pluginDataDir() .. "/market-walls" end

local function safe(s) return (s:gsub("[^%w%-_%.]", "_")) end

function C.previewDir(item)
  return C.previewRoot() .. "/" .. safe(item.slug) .. "-" .. item.commit:sub(1, 10)
end

function C.previewPath(item, file)
  return C.previewDir(item) .. "/" .. safe(file) .. ".png"
end

-- The downloaded still itself, kept when no thumbnail tool is installed.
local function originalPath(item, file)
  return C.previewDir(item) .. "/" .. safe(file)
end

local function urlEncode(s)
  return (s:gsub("[^%w%-_%.~]", function(c) return string.format("%%%02X", c:byte()) end))
end

function C.canPreview(item)
  if noctalia.getSetting("shell.offline_mode") == true then return false end
  return item.github ~= nil and item.commit:match("^%x+$") ~= nil and (#item.stills > 0 or #item.videoFiles > 0)
end

-- Whether a still has an intro or a live loop (matched by name, as Omarchy does).
function C.stillExtras(item, file)
  local s = (file:gsub("%.[%w]+$", ""))
  return item.introStems[s] == true, item.loopStems[s] == true
end

-- cb(path or nil)
function C.fetchPreview(item, file, cb)
  if not C.canPreview(item) then
    cb(nil)
    return
  end
  local dst = C.previewPath(item, file)
  local orig = originalPath(item, file)
  if noctalia.fileExists(dst) then
    cb(dst)
    return
  end
  if noctalia.fileExists(orig) then
    cb(orig)
    return
  end
  noctalia.mkdirAll(C.previewDir(item))
  local url = "https://raw.githubusercontent.com/" .. item.github .. "/" .. item.commit
    .. "/backgrounds/" .. urlEncode(file)
  local tmp = C.previewDir(item) .. "/" .. safe(file) .. ".download"
  local accepted = noctalia.download(url, tmp, function(ok)
    if not ok then
      noctalia.removeFile(tmp)
      cb(nil)
      return
    end
    themes.thumbnail(tmp, dst, function(made)
      if made then
        noctalia.removeFile(tmp)
        cb(dst)
        return
      end
      -- No thumbnail tool (or it failed): show the still itself, as the
      -- installed wallpaper picker does.
      if noctalia.renameFile(tmp, orig) then
        cb(orig)
      else
        noctalia.removeFile(tmp)
        cb(nil)
      end
    end)
  end)
  if not accepted then cb(nil) end
end

local function shq(v) return "'" .. tostring(v):gsub("'", "'\\''") .. "'" end

function C.canPreviewVideo() return noctalia.commandExists("ffmpeg") end

-- At most two ffmpeg streams at once, leaving the panel's other streams
-- (git, the catalog timeout) room under Noctalia's four-stream cap.
local FRAME_JOBS = 2
local framesRunning = 0
local frameQueue = {}

local fetchVideoFrameNow

-- A video wallpaper's first frame, read straight from the repo: ffmpeg
-- only fetches the start of the file it needs. cb(path or nil)
function C.fetchVideoFrame(item, file, cb)
  local function pump()
    while framesRunning < FRAME_JOBS and #frameQueue > 0 do
      local job = table.remove(frameQueue, 1)
      framesRunning += 1
      fetchVideoFrameNow(job.item, job.file, function(path)
        framesRunning -= 1
        job.cb(path)
        pump()
      end)
    end
  end
  table.insert(frameQueue, { item = item, file = file, cb = cb })
  pump()
end

fetchVideoFrameNow = function(item, file, cb)
  if not C.canPreview(item) or not C.canPreviewVideo() then
    cb(nil)
    return
  end
  local dst = C.previewPath(item, file)
  if noctalia.fileExists(dst) then
    cb(dst)
    return
  end
  noctalia.mkdirAll(C.previewDir(item))
  local url = "https://raw.githubusercontent.com/" .. item.github .. "/" .. item.commit
    .. "/backgrounds/" .. urlEncode(file)
  -- runStream: on a slow connection this can outlast runAsync's time limit.
  local cmd = "timeout 30 ffmpeg -nostdin -loglevel error -y -protocol_whitelist https,tls,tcp,crypto -i " .. shq(url)
    .. " -vf scale=640:360:force_original_aspect_ratio=increase,crop=640:360 -frames:v 1 " .. shq(dst)
    .. " </dev/null >/dev/null 2>&1; echo \"__FF__ $?\""
  -- Noctalia runs at most four streams per entry and refuses the rest;
  -- a refused frame shows as not loaded instead of stalling the queue.
  if not noctalia.runStream(cmd, function(line)
    local code = line:match("^__FF__ (%d+)")
    if code then cb(if code == "0" and noctalia.fileExists(dst) then dst else nil) end
  end) then
    cb(nil)
  end
end

-- Deletes the previews of every theme but `keep` (nil for all).
function C.prunePreviews(keep)
  local keepName = keep and C.previewDir(keep):match("[^/]+$")
  for _, name in ipairs(noctalia.listDir(C.previewRoot()) or {}) do
    if name ~= keepName and not name:find("/", 1, true) and name ~= "." and name ~= ".." then
      themes.removeTree(C.previewRoot() .. "/" .. name)
    end
  end
end

function C.sizeText(bytes)
  if bytes >= 1e9 then return string.format("%.1f GB", bytes / 1e9) end
  if bytes >= 1e6 then return string.format("%d MB", math.floor(bytes / 1e6 + 0.5)) end
  return string.format("%d KB", math.floor(bytes / 1e3 + 0.5))
end

function C.openPage(item)
  noctalia.runAsync({ "xdg-open", C.PAGE_URL .. item.slug })
end

return C
