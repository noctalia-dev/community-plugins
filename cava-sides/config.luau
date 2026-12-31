--!nonstrict
-- Shared tuning model for the Cava Wallpaper plugin.
--
-- The panel edits these values and publishes the table on the plugin state
-- channel; the service saves it to pluginDataDir()/tuning.json and applies it
-- to the native renderer. Keeping defaults and limits here means the panel
-- and the service always agree on what a valid value is.

local M = {}

M.DEFAULTS = {
  bars = 160,
  max_height = 360,
  fill = 0.5,
  opacity = 85,
  radius = 4,
  peaks = true,
  mirror = true,
  gain = 1.5,
  bottom_margin = 0,
  side_margin = 24,
  silence_level = 1.2,
  cooldown_percent = 0.25,
  sensitivity = 130,
  framerate = 30,
}

local LIMITS = {
  bars = { 20, 320 },
  max_height = { 60, 800 },
  fill = { 0.1, 1.0 },
  opacity = { 5, 100 },
  radius = { 0, 20 },
  gain = { 1, 40 },
  bottom_margin = { 0, 300 },
  side_margin = { 0, 400 },
  silence_level = { 0, 10 },
  cooldown_percent = { 0, 0.9 },
  sensitivity = { 10, 300 },
  framerate = { 15, 60 },
}

local function round(value, decimals)
  local mult = 10 ^ decimals
  return math.floor(value * mult + 0.5) / mult
end

local function clamp(value, lo, hi)
  if value < lo then return lo end
  if value > hi then return hi end
  return value
end

function M.sanitize(source)
  local input = type(source) == "table" and source or {}
  local out = {}
  for key, default in pairs(M.DEFAULTS) do
    if type(default) == "boolean" then
      if type(input[key]) == "boolean" then
        out[key] = input[key]
      else
        out[key] = default
      end
    else
      local value = tonumber(input[key])
      if value == nil or value ~= value then
        value = default
      end
      local limits = LIMITS[key]
      if limits ~= nil then
        value = clamp(value, limits[1], limits[2])
      end
      out[key] = value
    end
  end
  out.bars = math.floor(out.bars + 0.5)
  out.max_height = math.floor(out.max_height + 0.5)
  out.opacity = math.floor(out.opacity + 0.5)
  out.radius = math.floor(out.radius + 0.5)
  out.bottom_margin = math.floor(out.bottom_margin + 0.5)
  out.side_margin = math.floor(out.side_margin + 0.5)
  out.sensitivity = math.floor(out.sensitivity + 0.5)
  out.framerate = math.floor(out.framerate + 0.5)
  out.fill = round(out.fill, 2)
  out.gain = round(out.gain, 1)
  out.silence_level = round(out.silence_level, 1)
  out.cooldown_percent = round(out.cooldown_percent, 2)
  return out
end

function M.dataDir()
  return noctalia.pluginDataDir()
end

function M.tuningPath()
  local dir = M.dataDir()
  if dir == nil then
    return nil
  end
  return dir .. "/tuning.json"
end

function M.load()
  local path = M.tuningPath()
  if path ~= nil then
    local raw = noctalia.readFile(path)
    if type(raw) == "string" and raw ~= "" then
      local ok, decoded = pcall(noctalia.json.decode, raw)
      if ok and type(decoded) == "table" then
        return M.sanitize(decoded)
      end
    end
  end
  return M.sanitize(nil)
end

function M.save(tuning)
  local path = M.tuningPath()
  if path == nil then
    return false
  end
  local encoded = noctalia.json.encode(M.sanitize(tuning), true)
  if type(encoded) ~= "string" then
    return false
  end
  local temporary = path .. ".tmp"
  if not noctalia.writeFile(temporary, encoded .. "\n") then
    return false
  end
  if not noctalia.renameFile(temporary, path) then
    noctalia.removeFile(temporary)
    return false
  end
  return true
end

-- Height of the bottom strip the layer and the renderer share. The 8 px pad
-- leaves headroom for peak caps above a full-height bar.
function M.layerHeight(tuning)
  return math.max(16, math.floor(tuning.max_height + tuning.bottom_margin + 8 + 0.5))
end

-- cava always renders at a fixed 320-value resolution; the renderer downsamples
-- or mirrors those bins to the number of bars chosen in the panel.
M.CAVA_BARS = 320

function M.cavaConf(tuning)
  return table.concat({
    "[general]",
    "bars = " .. tostring(M.CAVA_BARS),
    "framerate = " .. tostring(math.floor(tuning.framerate + 0.5)),
    "sensitivity = " .. tostring(math.floor(tuning.sensitivity + 0.5)),
    "",
    "[input]",
    "method = pipewire",
    "source = auto",
    "",
    "[output]",
    "method = raw",
    "raw_target = /dev/stdout",
    "data_format = ascii",
    "ascii_max_range = 100",
    "bar_delimiter = 59",
    "frame_delimiter = 10",
    "",
    "[color]",
    "background = '#000000'",
    "foreground = '#ffffff'",
    "gradient = 0",
    "",
  }, "\n")
end

return M
