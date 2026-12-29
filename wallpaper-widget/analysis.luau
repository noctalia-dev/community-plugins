-- Size and colors of the wallpapers, read once in the background and remembered.
local thumbnails = require("./thumbnails.luau")

local analysis = {
  COLORS = { "red", "orange", "yellow", "green", "teal", "blue", "purple", "pink", "gray" },
  checked = 0,
  total = 0,
}

-- Raise this when the stored numbers change their meaning.
local FORMAT = 3
local TIMEOUT_MS = 60000
-- Each callback reads the pixels of one batch, within the script time budget.
local BATCH_SIZE = 3
local STEP_SECONDS = 0.008
local BATCHES_PER_SAVE = 60
local PROGRESS_INTERVAL_MS = 500

-- Where each color ends on the color wheel, in degrees; pink continues into red.
local HUE_ENDS = { 15, 42, 68, 160, 198, 232, 285, 345 }
local GRAY = #analysis.COLORS
local FAINT_PIXEL = 16 -- colorfulness from 0 to 255 below which a pixel has no color
local FAINT_IMAGE = 0.07 -- average colorfulness from 0 to 1 below which an image is gray
local NOTABLE_SHARE = 15 -- percent of all color that a color needs to count

-- Arguments: tool, then image/small image pairs. Prints "= width height" and the pixels of a
-- tiny version for each pair.
local READ_SCRIPT = [==[
tool=$1; shift
# Photos may be stored lying on their side.
turned() {
  case $3 in
    LeftTop|RightTop|RightBottom|LeftBottom|90|-90|270|-270) echo "$2 $1" ;;
    *) echo "$1 $2" ;;
  esac
}
while [ $# -ge 2 ]; do
  src=$1; small=$2; shift 2
  [ -f "$small" ] || small=$src
  if [ "$tool" = ffmpeg ]; then
    size=$(ffprobe -v error -select_streams v:0 -read_intervals '%+#1' -show_entries frame=width,height:frame_side_data=rotation -of default=nw=1:nk=1 "file:$src" | tr '\n' ' ')
    echo "= $(turned $size)"
    nice -n 19 ffmpeg -nostdin -v error -i "file:$small" -frames:v 1 -vf scale=20:20:flags=area -f rawvideo -pix_fmt rgb24 -
  else
    size=$("$tool" -ping '-[0]' -format '%w %h %[orientation]' info: < "$src")
    echo "= $(turned $size)"
    nice -n 19 "$tool" '-[0]' -resize '20x20!' -depth 8 rgb:- < "$small"
  fi | { IFS= read -r line; echo "$line"; od -An -v -tu1; }
done 2>/dev/null
]==]

local stored = nil -- image key -> "width height colorfulness hue" and the percent of each color
local infos = {} -- path -> what analysis.get returns
local failed = {}
local requested = {} -- paths that are being read ahead of the others
local runToken = 0
local running = false
local continueTo = function(_count) end

local function storeFile()
  local dir = noctalia.pluginDataDir()
  return dir and (dir .. "/image-info.json") or nil
end

local function loadStored()
  if stored then return end
  stored = {}
  local file = storeFile()
  local text = file and noctalia.fileExists(file) and noctalia.readFile(file)
  local saved = text and noctalia.json.decode(text)
  if type(saved) == "table" and saved.format == FORMAT and type(saved.images) == "table" then
    stored = saved.images
  end
end

local function save()
  local file = storeFile()
  if file and next(stored) then
    noctalia.writeFile(file, noctalia.json.encode({ format = FORMAT, images = stored }))
  end
end

local function toInfo(text)
  if type(text) ~= "string" then return nil end
  local numbers = {}
  for number in text:gmatch("%d+") do
    table.insert(numbers, tonumber(number))
  end
  if #numbers ~= 4 + #analysis.COLORS then return nil end
  local colors = {}
  for i, color in ipairs(analysis.COLORS) do
    if numbers[i + 4] >= NOTABLE_SHARE then colors[color] = true end
  end
  return {
    width = numbers[1],
    height = numbers[2],
    colorfulness = numbers[3],
    hue = numbers[4],
    colors = colors,
  }
end

-- Returns the color and the hue in degrees, which is negative for the reds before 0.
local function colorOf(r, g, b, high, spread)
  local hue
  if high == r then
    hue = 60 * ((g - b) / spread % 6)
  elseif high == g then
    hue = 60 * ((b - r) / spread + 2)
  else
    hue = 60 * ((r - g) / spread + 4)
  end
  for i, hueEnd in ipairs(HUE_ENDS) do
    if hue < hueEnd then return i, hue end
  end
  return 1, hue - 360
end

-- Returns the percent of each color, the colorfulness from 0 to 1000, and the average hue of
-- the strongest color. Vivid pixels count more than pale ones.
local function readColors(pixels)
  local weights = table.create(GRAY, 0)
  local hueSums = table.create(GRAY, 0)
  local colorful, total, count = 0, 0, 0
  for r, g, b in pixels:gmatch("(%d+)%s+(%d+)%s+(%d+)") do
    r, g, b = tonumber(r), tonumber(g), tonumber(b)
    local high = math.max(r, g, b)
    local spread = high - math.min(r, g, b)
    total = total + spread
    count = count + 1
    if spread >= FAINT_PIXEL then
      local i, hue = colorOf(r, g, b, high, spread)
      weights[i] = weights[i] + spread
      hueSums[i] = hueSums[i] + hue * spread
      colorful = colorful + spread
    end
  end
  if count == 0 then return nil end
  local colorfulness = total / count / 255
  if colorful == 0 or colorfulness < FAINT_IMAGE then
    weights = table.create(GRAY, 0)
    weights[GRAY] = 100
    return weights, math.round(colorfulness * 1000), 0
  end
  local strongest = 1
  for i, weight in ipairs(weights) do
    if weight > weights[strongest] then strongest = i end
  end
  local hue = math.round(hueSums[strongest] / weights[strongest]) % 360
  for i, weight in ipairs(weights) do
    weights[i] = math.round(weight * 100 / colorful)
  end
  return weights, math.round(colorfulness * 1000), hue
end

local function readOutput(items, output)
  local at = 0
  for size, pixels in output:gmatch("=([^\n]*)\n([^=]*)") do
    at = at + 1
    local item = items[at]
    local width, height = size:match("^%s*(%d+)%s+(%d+)")
    local shares, colorfulness, hue
    if width and tonumber(width) * tonumber(height) > 0 then
      shares, colorfulness, hue = readColors(pixels)
    end
    if item and shares then
      stored[item.key] = ("%s %s %d %d %s"):format(width, height, colorfulness, hue, table.concat(shares, " "))
      infos[item.path] = toInfo(stored[item.key])
    end
  end
end

-- Returns { width, height, colorfulness, hue, colors = { [name] = true } }, or nil while unknown.
function analysis.get(path)
  return infos[path]
end

-- Lets the reading go on to this place in the list. Reading a finished thumbnail is much
-- faster than reading the wallpaper, so it follows behind their generation.
function analysis.continueTo(count)
  continueTo(count)
end

local function read(items, onDone)
  local argv = { "/bin/sh", "-c", READ_SCRIPT, "sh", thumbnails.tool() }
  for _, item in ipairs(items) do
    table.insert(argv, item.path)
    table.insert(argv, thumbnails.find(item.path) or item.path)
  end
  return noctalia.runAsync(argv, function(result)
    readOutput(items, result and result.stdout or "")
    -- A batch that ran out of time says nothing about the images it did not reach.
    local isConclusive = #items == 1 or not (result and result.timedOut)
    for _, item in ipairs(items) do
      if isConclusive and not infos[item.path] then failed[item.key] = true end
    end
    onDone()
  end, TIMEOUT_MS)
end

-- Reads one wallpaper ahead of the others and calls onReady once it is known. Does nothing
-- when it is known already, cannot be read, or is being read.
function analysis.request(path, onReady)
  if infos[path] or requested[path] or not thumbnails.tool() then return end
  local key = thumbnails.key(path)
  if not key or failed[key] then return end
  loadStored()
  infos[path] = toInfo(stored[key])
  if infos[path] then
    onReady()
    return
  end
  requested[path] = read({ { path = path, key = key } }, function()
    requested[path] = nil
    onReady()
  end) or nil
end

-- True when the reading stopped early, because Noctalia had too many commands running to go on.
function analysis.isStuck()
  return not running and analysis.checked < analysis.total
end

-- Reads what is not known yet in the background. A new call replaces the previous one.
function analysis.start(wallpapers, onProgress)
  runToken = runToken + 1
  local token = runToken
  continueTo = function(_count) end
  if not thumbnails.tool() then return end
  loadStored()
  analysis.checked = 0
  analysis.total = #wallpapers
  local cursor = 1
  local limit = 0
  running = false
  local batches = 0
  local savedBatches = 0
  local progressAt = 0

  local function step()
    if token ~= runToken then return end
    -- Each of these is a step of its own, to stay within the script time budget.
    local done = cursor > #wallpapers
    if batches > savedBatches and (done or batches - savedBatches >= BATCHES_PER_SAVE) then
      savedBatches = batches
      save()
      running = noctalia.runAsync({ "true" }, step)
      return
    end
    local now = noctalia.nowMs()
    if analysis.checked < cursor - 1 and (done or now - progressAt >= PROGRESS_INTERVAL_MS) then
      progressAt = now
      analysis.checked = cursor - 1
      onProgress()
      running = noctalia.runAsync({ "true" }, step)
      return
    end
    running = cursor <= limit
    if not running then return end
    local items = {}
    local stopAt = os.clock() + STEP_SECONDS
    while cursor <= limit and #items < BATCH_SIZE and os.clock() < stopAt do
      local path = wallpapers[cursor].path
      local key = thumbnails.key(path)
      infos[path] = key and toInfo(stored[key]) or nil
      if key and not infos[path] and not failed[key] then
        table.insert(items, { path = path, key = key })
      end
      cursor = cursor + 1
    end

    if #items == 0 then
      running = noctalia.runAsync({ "true" }, step)
      return
    end

    running = read(items, function()
      if token ~= runToken then return end
      batches = batches + 1
      running = noctalia.runAsync({ "true" }, step)
    end)
  end

  continueTo = function(count)
    limit = count
    if not running then step() end
  end
end

return analysis
