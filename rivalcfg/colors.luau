--!nonstrict
local M = {}

-- Keep the hue with a small white component for a slightly softer vivid tone.
-- Brightness remains a separate control. Near-neutral colors stay neutral.
function M.vivid(color)
  if type(color) ~= "string" or not string.match(color, "^#%x%x%x%x%x%x$") then return color end
  local r, g, b = tonumber(string.sub(color, 2, 3), 16), tonumber(string.sub(color, 4, 5), 16), tonumber(string.sub(color, 6, 7), 16)
  local high, low = math.max(r, g, b), math.min(r, g, b)
  local chroma = high - low
  if high == 0 or chroma / high < 0.08 then return color end
  local function channel(value) return math.floor(32 + (value - low) * 223 / chroma + 0.5) end
  return string.format("#%02x%02x%02x", channel(r), channel(g), channel(b))
end

-- Start from the raw palette each time. Keep teal/cyan slightly greener, and
-- retain more of a pastel blue/lavender's original softness instead of forcing
-- every blue-heavy theme color to the same high saturation.
function M.theme(color)
  local vivid = M.vivid(color)
  if type(color) ~= "string" or not string.match(color, "^#%x%x%x%x%x%x$") then return vivid end
  local r, g, b = tonumber(string.sub(color, 2, 3), 16), tonumber(string.sub(color, 4, 5), 16), tonumber(string.sub(color, 6, 7), 16)
  local high, low = math.max(r, g, b), math.min(r, g, b)
  local chroma = high - low
  if high == 0 or chroma / high < 0.08 or high == r then return vivid end
  local hue = if high == g then 60 * ((b - r) / chroma + 2) else 60 * ((r - g) / chroma + 4)
  if hue <= 135 or hue >= 300 then return vivid end
  local originalHue = hue
  if hue < 210 then
    local weight = math.min(1, (hue - 135) / 30, (210 - hue) / 20)
    weight = weight * weight * (3 - 2 * weight)
    hue -= 10 * weight
  end
  local saturation = 223 / 255
  if originalHue > 180 then
    local weight = math.min(1, (originalHue - 180) / 30, (300 - originalHue) / 30)
    weight = weight * weight * (3 - 2 * weight)
    local sourceSaturation = chroma / high
    local gentle = math.min(saturation, sourceSaturation + 0.2 * (saturation - sourceSaturation))
    saturation += (gentle - saturation) * weight
  end
  local base, spread = 255 * (1 - saturation), 255 * saturation
  local red, green, blue = base, base, 255
  if hue <= 180 then
    green, blue = 255, base + spread * (hue - 120) / 60
  elseif hue < 240 then
    green = base + spread * (240 - hue) / 60
  else
    red = base + spread * (hue - 240) / 60
  end
  return string.format("#%02x%02x%02x", math.floor(red + 0.5), math.floor(green + 0.5), math.floor(blue + 0.5))
end

function M.source(color)
  if type(color) == "string" then
    if string.match(color, "^#%x%x%x%x%x%x$") then return color end
    if string.match(color, "^#%x%x%x%x%x%x%x%x$") then return string.sub(color, 1, 7) end
    local themed = noctalia.getColor(color)
    if themed then return themed end
  end
  return noctalia.getColor("primary") or "#ffffff"
end

function M.resolve(color)
  -- Explicit picker colors and palette swatches keep their exact RGB values.
  -- Only the wallpaper-following service calls theme() for calibrated output.
  return M.source(color)
end

return M
