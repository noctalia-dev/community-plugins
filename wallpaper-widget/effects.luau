-- Effects on wallpapers: a quick preview while choosing, then a new image next to the original.
local analysis = require("./analysis.luau")
local thumbnails = require("./thumbnails.luau")

local effects = {
  -- In the order of the buttons.
  NAMES = { "blur", "dim", "grayscale", "warm", "vignette", "pixelate", "mirror" },
  levels = {}, -- name -> chosen strength, nothing when off
  isSaving = false,
}

-- Strengths of the effects that have more than one. Blur is a share of the image height.
local BLUR = { 0.004, 0.012, 0.03 }
local BRIGHTNESS = { 0.8, 0.6, 0.4 }
local MAX_LEVELS = { blur = #BLUR, dim = #BRIGHTNESS }
local WARM_RED, WARM_BLUE = 1.08, 0.78
local PIXELS_HIGH = 108 -- how many blocks a pixelated image is high

local PREVIEW_WIDTH = 1280
local PREVIEW_TIMEOUT_MS = 20000
local SAVE_TIMEOUT_MS = 60000

local home = noctalia.getenv("HOME") or "~"
local xdgCache = noctalia.getenv("XDG_CACHE_HOME")
local previewDir = (xdgCache and xdgCache ~= "" and xdgCache or (home .. "/.cache")) .. "/noctalia/wallpaper-widget/effects"

-- Arguments: source, result, then the command, which writes the image to its output. It is moved
-- into place only once complete and never replaces a file.
local SCRIPT = [==[
src=$1; dst=$2; shift 2
dir=${dst%/*}
tmp="$dir/.wallpaper-widget-$$.tmp"
trap 'rm -f "$tmp"; exit 1' TERM INT HUP
mkdir -p "$dir" && nice -n 10 "$@" < "$src" > "$tmp" 2>/dev/null && [ -s "$tmp" ] && mv -n "$tmp" "$dst"
[ ! -e "$tmp" ] && [ -s "$dst" ] && exit 0
rm -f "$tmp"
exit 1
]==]

local shown = nil -- the newest preview: { path, key, file }, without a file when it failed
local previewCount = 0
local isRendering = false
local discardCount = 0

function effects.active()
  return next(effects.levels) ~= nil
end

function effects.clear()
  effects.levels = {}
end

-- Turns an effect on, makes it stronger, and turns it off after its strongest level.
function effects.cycle(name)
  local level = (effects.levels[name] or 0) + 1
  effects.levels[name] = if level <= (MAX_LEVELS[name] or 1) then level else nil
end

-- For example "blur 2, dim".
local function describe()
  local parts = {}
  for _, name in ipairs(effects.NAMES) do
    local level = effects.levels[name]
    if level then table.insert(parts, level > 1 and name .. " " .. level or name) end
  end
  return table.concat(parts, ", ")
end

local function add(list, ...)
  for _, value in ipairs({ ... }) do
    table.insert(list, tostring(value))
  end
end

local function magickCommand(width, height, isPreview, format)
  local levels = effects.levels
  local size = width .. "x" .. height .. "!"
  local command = { thumbnails.tool(), "-[0]" }
  if isPreview then add(command, "-resize", size) end
  if levels.mirror then add(command, "-flop") end
  -- As TrueColor, because later steps cannot tint an image that is stored as gray.
  if levels.grayscale then add(command, "-colorspace", "Gray", "-colorspace", "sRGB", "-type", "TrueColor") end
  if levels.warm then add(command, "-color-matrix", ("%g 0 0 0 1 0 0 0 %g"):format(WARM_RED, WARM_BLUE)) end
  if levels.pixelate then
    local block = height / PIXELS_HIGH
    add(command, "-scale", ("%dx%d!"):format(math.max(1, math.round(width / block)), PIXELS_HIGH), "-scale", size)
  end
  if levels.blur then
    local sigma = BLUR[levels.blur] * height
    if sigma > 6 then
      -- Looks the same on a quarter of the size and is many times faster.
      add(command, "-resize", ("%dx%d!"):format(math.ceil(width / 4), math.ceil(height / 4)))
      add(command, "-blur", ("0x%.2f"):format(sigma / 4), "-resize", size)
    else
      add(command, "-blur", ("0x%.2f"):format(sigma))
    end
  end
  if levels.dim then add(command, "-evaluate", "multiply", BRIGHTNESS[levels.dim]) end
  if levels.vignette then
    add(command, "(", "-size", width .. "x" .. height, "radial-gradient:white-gray25", ")", "-compose", "multiply", "-composite")
  end
  add(command, "-quality", 92, format .. ":-")
  return command
end

local function ffmpegCommand(path, width, height, isPreview, format)
  local levels = effects.levels
  local filters = {}
  if isPreview then add(filters, ("scale=%d:%d"):format(width, height)) end
  if levels.mirror then add(filters, "hflip") end
  if levels.grayscale then add(filters, "hue=s=0") end
  if levels.warm then add(filters, ("colorchannelmixer=rr=%g:bb=%g"):format(WARM_RED, WARM_BLUE)) end
  if levels.pixelate then
    local block = math.max(1, math.round(height / PIXELS_HIGH))
    add(filters, ("pixelize=w=%d:h=%d"):format(block, block))
  end
  if levels.blur then add(filters, ("gblur=sigma=%.2f:steps=2"):format(BLUR[levels.blur] * height)) end
  if levels.dim then
    local value = "val*" .. BRIGHTNESS[levels.dim]
    add(filters, ("format=gbrp,lutrgb=r=%s:g=%s:b=%s"):format(value, value, value))
  end
  if levels.vignette then add(filters, "vignette=PI/4") end
  local command = {
    "ffmpeg", "-nostdin", "-v", "error", "-i", "file:" .. path, "-frames:v", "1",
    "-vf", table.concat(filters, ","), "-f", "image2pipe",
  }
  if format == "png" then
    add(command, "-c:v", "png", "-")
  else
    add(command, "-c:v", "mjpeg", "-pix_fmt", "yuvj444p", "-q:v", 2, "-")
  end
  return command
end

local function run(path, result, format, previewWidth, timeout, onDone)
  local info = analysis.get(path)
  local width, height = info.width, info.height
  if previewWidth and width > previewWidth then
    height = math.max(1, math.round(height * previewWidth / width))
    width = previewWidth
  end
  local isPreview = previewWidth ~= nil
  local command
  if thumbnails.tool() == "ffmpeg" then
    command = ffmpegCommand(path, width, height, isPreview, format)
  else
    command = magickCommand(width, height, isPreview, format)
  end
  local argv = { "/bin/sh", "-c", SCRIPT, "sh", path, result }
  table.move(command, 1, #command, #argv + 1, argv)
  return noctalia.runAsync(argv, function(outcome)
    onDone(outcome ~= nil and outcome.exitCode == 0)
  end, timeout)
end

-- Returns the newest preview of this wallpaper, or nil without one, and calls onReady when a
-- newer one is there. Only one is made at a time; asking again after that makes the next.
function effects.preview(path, onReady)
  if not effects.active() or not thumbnails.tool() then return nil end
  if not analysis.get(path) then
    -- The effects depend on the size.
    analysis.request(path, onReady)
    return nil
  end
  local key = path .. "|" .. describe()
  if not isRendering and (not shown or shown.key ~= key) then
    previewCount = previewCount + 1
    -- Always a new name, because images are remembered by their path.
    local file = ("%s/%d-%d.jpg"):format(previewDir, math.floor(noctalia.nowMs()), previewCount)
    local discardsBefore = discardCount
    isRendering = run(path, file, "jpg", PREVIEW_WIDTH, PREVIEW_TIMEOUT_MS, function(success)
      isRendering = false
      if discardsBefore ~= discardCount then
        if success then noctalia.removeFile(file) end
        onReady()
        return
      end
      local previous = shown and shown.file
      shown = { path = path, key = key, file = success and file or nil }
      onReady()
      if previous then noctalia.removeFile(previous) end
    end)
  end
  return shown and shown.path == path and shown.file or nil
end

function effects.discardPreview()
  if shown and shown.file then noctalia.removeFile(shown.file) end
  shown = nil
  discardCount = discardCount + 1
end

function effects.canSave(path)
  return effects.active() and not effects.isSaving and analysis.get(path) ~= nil
end

-- Saves the wallpaper with its effects as a new file beside it, then calls onDone(path), or
-- onDone(nil) when that failed.
function effects.save(path, onDone)
  if not effects.canSave(path) then return end
  local base, extension = path:match("^(.*)%.(%w+)$")
  local format = extension:lower() == "png" and "png" or "jpg"
  local name = ("%s (%s)"):format(base, describe())
  local result, number = name .. "." .. format, 1
  while noctalia.fileExists(result) do
    number = number + 1
    result = ("%s %d.%s"):format(name, number, format)
  end
  effects.isSaving = run(path, result, format, nil, SAVE_TIMEOUT_MS, function(success)
    effects.isSaving = false
    onDone(success and result or nil)
  end)
  if not effects.isSaving then onDone(nil) end
end

return effects
