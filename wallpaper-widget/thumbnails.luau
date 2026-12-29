-- Thumbnail cache: names, background generation, and failure tracking.
local thumbnails = {}

local home = noctalia.getenv("HOME") or "~"
local xdgCache = noctalia.getenv("XDG_CACHE_HOME")
local cacheDir = (xdgCache and xdgCache ~= "" and xdgCache or (home .. "/.cache")) .. "/noctalia/wallpaper-widget/thumbnails"

-- runAsync stops a command after 5 seconds unless told otherwise; 60 seconds is its maximum.
local GENERATE_TIMEOUT_MS = 60000
local BATCH_SIZE = 4
local MAX_BATCHES = 3 -- at the same time; Noctalia allows 8 commands per script, and others need some
-- How long one callback looks for missing thumbnails. Noctalia stops callbacks after 25 ms.
local STEP_SECONDS = 0.008

-- Arguments: tool, width, height, then source/destination pairs. Thumbnails cover that size without
-- enlarging small images, and is moved into place only once complete. Older thumbnails of
-- the same wallpaper are removed. ImageMagick reads stdin so that special characters in
-- file names are not interpreted, and [0] picks the first frame of animated images.
local GENERATE_SCRIPT = [==[
tool=$1; w=$2; h=$3; shift 3
# Several of these run at once.
export MAGICK_THREAD_LIMIT=2
tmp=
trap 'rm -f "$tmp"; exit 1' TERM INT HUP
while [ $# -ge 2 ]; do
  src=$1; dst=$2; shift 2
  [ -f "$dst" ] && continue
  mkdir -p "${dst%/*}" || exit 1
  tmp="$dst.$$.tmp"
  if [ "$tool" = ffmpeg ]; then
    nice -n 19 ffmpeg -nostdin -v error -y -threads 2 -filter_threads 2 -i "file:$src" -threads 2 -frames:v 1 -vf "scale=w='if(gt(iw/ih,16/9),-2,min($w,iw))':h='if(gt(iw/ih,16/9),min($h,ih),-2)',crop=w='min($w,iw)':h='min($h,ih)'" -q:v 3 -f mjpeg "$tmp"
  else
    nice -n 19 "$tool" '-[0]' -auto-orient -thumbnail "${w}x${h}^>" -gravity center -crop "${w}x${h}+0+0" +repage -quality 88 "jpg:$tmp" < "$src"
  fi >/dev/null 2>&1
  if [ $? -eq 0 ] && [ -s "$tmp" ]; then
    mv -f "$tmp" "$dst"
    # Not the new one, which may be on screen already.
    for old in "${dst%_*}.jpg" "${dst%_*}"_*.jpg; do
      [ "$old" = "$dst" ] || rm -f "$old"
    done
  else
    rm -f "$tmp"
  fi
done
]==]

-- The middle card takes up to this much of the screen width.
local MIDDLE_CARD_SHARE = 0.463
local BASE_WIDTH = 960
local WIDTHS = { BASE_WIDTH, 1440, 1920 }

local thumbWidth = nil
local tool = nil
local toolChecked = false
local pathCache = {}
local keyCache = {}
local folderHashes = {}
local ready = {} -- thumbnails already seen on disk, so sliding does not check again
local pending = {}
local failed = {}
local failedPaths = {} -- wallpapers of the failed thumbnails
local batchCount = 0 -- how many run now, including those of a replaced list
local isWaiting = false -- whether the search for missing thumbnails goes on in a moment
local goOn = function() end

-- The image tool in use, or nil when none is installed.
function thumbnails.tool()
  if not toolChecked then
    toolChecked = true
    tool = nil
    for _, name in ipairs({ "magick", "convert", "ffmpeg" }) do
      if noctalia.commandExists(name) then
        tool = name
        break
      end
    end
  end
  return tool
end

-- Wide enough for the middle card on the largest screen.
local function targetWidth()
  if not thumbWidth then
    local needed = 0
    for _, output in ipairs(noctalia.outputs()) do
      needed = math.max(needed, (output.pixelWidth or output.width or 0) * MIDDLE_CARD_SHARE)
    end
    needed = needed * (tonumber(noctalia.getConfig("card_size")) or 100) / 100
    thumbWidth = WIDTHS[#WIDTHS]
    for _, width in ipairs(WIDTHS) do
      if width >= needed then
        thumbWidth = width
        break
      end
    end
  end
  return thumbWidth
end

local function hashOnto(h, text)
  for i = 1, #text do
    h = bit32.bxor(h, string.byte(text, i))
    local lo = bit32.band(h, 0xFFFF) * 16777619
    local hi = bit32.band(bit32.rshift(h, 16), 0xFFFF) * 16777619
    h = bit32.band(lo + bit32.lshift(hi, 16), 0xFFFFFFFF)
  end
  return h
end

-- The hash runs from left to right, so what a folder contributes is computed only once.
local function hashPath(path)
  local folder, filename = path:match("^(.*/)([^/]*)$")
  if not folder then folder, filename = "", path end
  local folderHash = folderHashes[folder]
  if not folderHash then
    folderHash = hashOnto(2166136261, folder)
    folderHashes[folder] = folderHash
  end
  return hashOnto(folderHash, filename)
end

-- Identifies the content of an image. It includes size and modification time, so a replaced
-- image gets a new thumbnail.
function thumbnails.key(wallpaperPath)
  local cached = keyCache[wallpaperPath]
  if cached then return cached end
  local info = noctalia.fileInfo(wallpaperPath)
  if not info then return nil end
  -- Rounded because the reported time varies slightly between calls.
  local mtime = math.floor((info.mtime or 0) + 0.5)
  local key = string.format("%08x_%d-%d", hashPath(wallpaperPath), info.size or 0, mtime)
  keyCache[wallpaperPath] = key
  return key
end

local function thumbPath(wallpaperPath)
  local cached = pathCache[wallpaperPath]
  if cached then return cached end
  local key = thumbnails.key(wallpaperPath)
  if not key then return nil end
  local base = (wallpaperPath:match("^.*/(.*)$") or wallpaperPath):match("^(.+)%.") or "wp"
  local safeBase = base:gsub("[^%w_%-]", "_"):sub(1, 24)
  local width = targetWidth()
  -- The "r" tells them from those made before photos were rotated.
  local sizeSuffix = width ~= BASE_WIDTH and "r-" .. width or "r"
  local path = string.format("%s/%s_%s%s.jpg", cacheDir, safeBase, key, sizeSuffix)
  pathCache[wallpaperPath] = path
  return path
end

local function needsThumb(thumb)
  return not pending[thumb] and not failed[thumb] and not noctalia.fileExists(thumb)
end

local function generate(items, onDone)
  local argv = { "/bin/sh", "-c", GENERATE_SCRIPT, "sh", tool, tostring(targetWidth()), tostring(targetWidth() * 9 // 16) }
  for _, item in ipairs(items) do
    pending[item.dst] = true
    table.insert(argv, item.src)
    table.insert(argv, item.dst)
  end

  local started = noctalia.runAsync(argv, function(result)
    -- A batch that ran out of time says nothing about the images it did not reach.
    local conclusive = #items == 1 or not (result and result.timedOut)
    for _, item in ipairs(items) do
      pending[item.dst] = nil
      if conclusive and not noctalia.fileExists(item.dst) then
        failed[item.dst] = true
        failedPaths[item.src] = true
      end
    end
    onDone()
  end, GENERATE_TIMEOUT_MS)

  if not started then
    for _, item in ipairs(items) do
      pending[item.dst] = nil
    end
  end
  return started
end

-- Looks at files and tools afresh, for example each time the panel opens.
function thumbnails.refresh()
  pathCache = {}
  keyCache = {}
  ready = {}
  toolChecked = false
  thumbWidth = nil
end

-- Returns the thumbnail, or nil while none exists.
function thumbnails.find(wallpaperPath)
  local thumb = thumbPath(wallpaperPath)
  if not thumb then return nil end
  if not ready[thumb] then
    if not noctalia.fileExists(thumb) then return nil end
    ready[thumb] = true
  end
  return thumb
end

-- Wallpapers of which no thumbnail can be made, as path -> true.
function thumbnails.failures()
  local failures = {}
  for path in pairs(failedPaths) do
    -- A replaced image gets another thumbnail.
    local thumb = thumbPath(path)
    if thumb and failed[thumb] then
      failures[path] = true
    else
      failedPaths[path] = nil
    end
  end
  return failures
end

-- Returns the thumbnail, or the original image while none exists. onReady runs once a
-- thumbnail requested by this call has been handled.
function thumbnails.resolve(wallpaperPath, onReady)
  local existing = thumbnails.find(wallpaperPath)
  if existing then return existing end
  local thumb = thumbPath(wallpaperPath)
  if thumb and thumbnails.tool() and needsThumb(thumb) then
    generate({ { src = wallpaperPath, dst = thumb } }, onReady)
  end
  return wallpaperPath
end

-- Goes on in a callback of its own, to stay within the script time budget.
local function goOnSoon()
  if isWaiting then return end
  isWaiting = noctalia.runAsync({ "true" }, function()
    isWaiting = false
    goOn()
  end)
end

-- Generates missing thumbnails in the background. A new call replaces the previous list.
-- onReady gets the number of wallpapers, from the start of the list, that are done.
function thumbnails.generateAll(wallpapers, onProgress, onReady)
  local cursor = 1
  local unfinished = {} -- where each running batch starts, as index -> true
  local reported = 0

  -- Starts a batch with the next missing thumbnails. Returns false when that is not possible now.
  local function startBatch(stopAt)
    local first = cursor
    local missing = {}
    local isBlocked = false
    while cursor <= #wallpapers and #missing < BATCH_SIZE and os.clock() < stopAt do
      local src = wallpapers[cursor].path
      local thumb = thumbPath(src)
      -- A batch of a replaced list is still making it, and goes on here at its end.
      isBlocked = thumb ~= nil and pending[thumb] and batchCount > 0
      if isBlocked then break end
      if thumb and needsThumb(thumb) then
        table.insert(missing, { src = src, dst = thumb })
      end
      cursor = cursor + 1
    end
    if #missing == 0 then return not isBlocked end

    local started = generate(missing, function()
      batchCount = batchCount - 1
      unfinished[first] = nil
      onProgress()
      goOn()
    end)
    if started then
      batchCount = batchCount + 1
      unfinished[first] = true
    else
      cursor = first
    end
    return started
  end

  goOn = function()
    if not thumbnails.tool() then return end
    local stopAt = os.clock() + STEP_SECONDS
    local canStart = true
    while canStart and cursor <= #wallpapers and batchCount < MAX_BATCHES and os.clock() < stopAt do
      canStart = startBatch(stopAt)
    end
    -- Otherwise the end of a running batch goes on.
    if canStart and cursor <= #wallpapers and batchCount < MAX_BATCHES then goOnSoon() end

    local done = cursor - 1
    for first in pairs(unfinished) do
      done = math.min(done, first - 1)
    end
    if done > reported then
      reported = done
      onReady(done)
    end
  end

  -- Not at once, because the caller has just spent time on scanning the folder.
  goOnSoon()
end

-- False once the list is through, or when Noctalia had too many commands running to go on.
function thumbnails.isGenerating()
  return isWaiting or batchCount > 0
end

return thumbnails
