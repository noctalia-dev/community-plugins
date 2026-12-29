-- The colors that each style makes of a wallpaper, computed by Noctalia itself.
local looks = require("./looks.luau")
local thumbnails = require("./thumbnails.luau")

local palettes = {}

local TIMEOUT_MS = 20000
local COLOR_COUNT = 4

-- Arguments: image, then style names. Prints for each style its name, the four dark and the
-- four light colors.
local SCRIPT = [==[
image=$1; shift
for style in "$@"; do
  echo "= $style" $(nice -n 10 noctalia theme "$image" --scheme "$style" --both |
    grep -E '^ *"(primary|secondary|tertiary|surface)": *"#' | sed 's/.*"\([a-z]*\)": *"\(#[0-9a-fA-F]*\)".*/\1=\2/')
done 2>/dev/null
]==]

local cache = {} -- path -> style -> { dark = { [role] = color }, light = ... }
local isRunning = false
local wanted = nil

local function parse(output)
  local styles = {}
  for style, rest in output:gmatch("= (%S+) ([^\n]*)") do
    local dark, light, count = {}, {}, 0
    for role, color in rest:gmatch("(%a+)=(#%x+)") do
      count = count + 1
      if dark[role] then light[role] = color else dark[role] = color end
    end
    if count == 2 * COLOR_COUNT then styles[style] = { dark = dark, light = light } end
  end
  return styles
end

-- Tries again what did not work, for example each time the carousel opens.
function palettes.refresh()
  for path, styles in pairs(cache) do
    if not next(styles) then cache[path] = nil end
  end
end

-- Returns the colors of every style, or nil and calls onReady once they are known. While one
-- wallpaper is being read, only the latest request is kept.
function palettes.get(path, onReady)
  if cache[path] then return cache[path] end
  wanted = path
  if isRunning then return nil end
  local argv = { "/bin/sh", "-c", SCRIPT, "sh", thumbnails.find(path) or path }
  for _, style in ipairs(looks.STYLES) do
    table.insert(argv, style)
  end
  isRunning = noctalia.runAsync(argv, function(result)
    isRunning = false
    cache[path] = parse(result and result.stdout or "")
    if wanted ~= path then palettes.get(wanted, onReady) end
    onReady()
  end, TIMEOUT_MS)
  return nil
end

return palettes
