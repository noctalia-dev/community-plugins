--!nonstrict
-- Config patching for Monitor Control, kept free of host globals so it can be
-- unit-tested outside Noctalia (see tests/run.lua).
--
-- The Umbriel config is TOML: we locate the [output.<name>] section (bare or
-- quoted connector/monitor name, matched case-insensitively like Umbriel
-- itself), replace or append the `mode` / `position` / `transform` keys in
-- place, and touch nothing else - comments, other sections, and hand edits
-- survive.

local M = {}

-- The transform vocabulary Umbriel accepts for [output.*] transform, in the
-- order the compositor prints them: the four rotations, then the same four
-- mirrored. Only these values are ever written, so a bad rotation cannot
-- reach the config.
M.TRANSFORMS = {
  "normal", "90", "180", "270",
  "flipped", "flipped-90", "flipped-180", "flipped-270",
}

function M.isTransform(value)
  if type(value) ~= "string" then
    return false
  end
  for _, transform in ipairs(M.TRANSFORMS) do
    if transform == value then
      return true
    end
  end
  return false
end

-- The four rotations the panel's buttons offer, in degrees; "flipped" is a
-- separate toggle on top of any of them, which covers all eight transforms.
M.ROTATIONS = { 0, 90, 180, 270 }

-- A transform value split into its rotation (degrees) and whether it is
-- mirrored: "normal" -> 0, false; "flipped-90" -> 90, true. An unknown or
-- absent value reads as no rotation, not mirrored.
function M.transformParts(value)
  if not M.isTransform(value) then
    return 0, false
  end
  if value == "normal" then
    return 0, false
  end
  if value == "flipped" then
    return 0, true
  end
  local mirrored = string.match(value, "^flipped%-(%d+)$")
  if mirrored ~= nil then
    return tonumber(mirrored), true
  end
  return tonumber(value), false
end

-- The inverse of transformParts: a rotation (one of ROTATIONS) and a mirror
-- flag back to Umbriel's value. Any other angle yields nil.
function M.composeTransform(degrees, flipped)
  local angle = tonumber(degrees)
  local known = false
  for _, rotation in ipairs(M.ROTATIONS) do
    if rotation == angle then
      known = true
    end
  end
  if not known then
    return nil
  end
  if angle == 0 then
    return flipped and "flipped" or "normal"
  end
  return (flipped and "flipped-" or "") .. tostring(angle)
end

function M.splitLines(text)
  local lines = {}
  for line in (text .. "\n"):gmatch("([^\n]*)\n") do
    table.insert(lines, line)
  end
  return lines
end

-- Output name (lowercased) from a [output.X] or [output."Make Model Serial"]
-- header line, or nil. Nested headers like [output.DP-1.layout.scrolling]
-- return their full dotted tail, which never equals a bare connector name -
-- so they correctly count as the end of the base section.
local function headerName(line)
  local tail = string.match(line, '^%s*%[output%.(.-)%]%s*$')
  if tail == nil then
    return nil
  end
  local quoted = string.match(tail, '^"(.*)"$')
  if quoted ~= nil then
    tail = quoted
  end
  return string.lower(tail)
end

-- Index of the [output.<name>] header and the exclusive end index: the next
-- table header of any kind (keys below it belong to that table), or just past
-- the last line. nil when the section is absent.
function M.findSection(lines, name)
  local wanted = string.lower(name)
  local found = nil
  for index, line in ipairs(lines) do
    if found == nil then
      if headerName(line) == wanted then
        found = index
      end
    elseif string.match(line, '^%s*%[') then
      return found, index
    end
  end
  if found == nil then
    return nil
  end
  return found, #lines + 1
end

-- Trailing TOML comment on a line, or nil. Returned WITHOUT its leading '#',
-- so callers can re-attach exactly one. A '#' inside a double-quoted string is
-- not a comment; scan for the first one outside quotes so values containing
-- '#' survive.
local function trailingComment(line)
  local inString = false
  for index = 1, #line do
    local c = line:sub(index, index)
    if c == '"' then
      inString = not inString
    elseif c == "#" and not inString then
      return line:sub(index + 1):match("^%s*(.-)%s*$")
    end
  end
  return nil
end

-- Sets key = value inside [start, stop): replaces an active line for that key
-- (keeping any trailing comment), otherwise appends it at the end of the
-- section. The comment is re-attached with a single "# ", so patching the same
-- key repeatedly leaves the line's comment count unchanged.
function M.setKey(lines, start, stop, key, value)
  for index = start + 1, stop - 1 do
    local trimmed = string.match(lines[index], "^%s*(.-)%s*$")
    if string.match(trimmed, "^" .. key .. "%s*=") then
      local comment = trailingComment(trimmed)
      if comment ~= nil and comment ~= "" then
        lines[index] = key .. " = " .. value .. " # " .. comment
      else
        lines[index] = key .. " = " .. value
      end
      return
    end
  end
  table.insert(lines, stop, key .. " = " .. value)
end

-- fields.mode / fields.x,y / fields.transform / fields.scale are optional; only present keys
-- are written. Returns patched text, or nil plus a reason.
function M.patchConfig(text, name, fields)
  if type(name) ~= "string" or name == "" then
    return nil, "empty output name"
  end
  local lines = M.splitLines(text)
  local start, stop = M.findSection(lines, name)

  if start == nil then
    local quote = string.match(name, "[^%w_%-%.]") ~= nil
    local header
    if quote then
      header = '[output."' .. name .. '"]'
    else
      header = "[output." .. name .. "]"
    end
    table.insert(lines, "")
    table.insert(lines, header)
    start, stop = #lines - 1, #lines + 1
  end

  -- Each write re-locates the section afterwards: setKey inserts AT `stop`, and
  -- that insert is the new end of the section, so a second key written with the
  -- stale boundary would land before the first - a freshly appended section
  -- would come out in reverse key order.
  local function writeKey(key, value)
    M.setKey(lines, start, stop, key, value)
    start, stop = M.findSection(lines, name)
  end

  if type(fields.mode) == "string" then
    writeKey("mode", '"' .. fields.mode .. '"')
  end
  if type(fields.x) == "number" and type(fields.y) == "number" then
    writeKey("position", "[" .. fields.x .. ", " .. fields.y .. "]")
  end
  if M.isTransform(fields.transform) then
    writeKey("transform", '"' .. fields.transform .. '"')
  end
  if M.isScale(fields.scale) then
    writeKey("scale", M.scaleToml(fields.scale))
  end
  return table.concat(lines, "\n")
end

-- refresh_mhz -> short Hz label: 143999 -> "144", 59940 -> "59.94".
function M.hzText(refreshMhz)
  local hz = refreshMhz / 1000
  local rounded = math.floor(hz + 0.5)
  if math.abs(hz - rounded) < 0.02 then
    return tostring(rounded)
  end
  return string.format("%.2f", hz)
end

-- "WxH@Hz", the mode string the service writes and Umbriel parses.
function M.modeId(mode)
  return mode.width .. "x" .. mode.height .. "@" .. M.hzText(mode.refresh_mhz)
end

-- The resolutions worth offering, smallest first so they read like a slider:
-- the display's native size (its preferred mode, else its largest) and the
-- others with the same shape down to 1080p, so nothing comes out stretched;
-- odd legacy modes stay out, and the list stops at RESOLUTION_LIMIT. The
-- current size always shows, so the panel can stand on it. A display whose
-- modes are all below 1080p offers its native size. Each step is
-- { key = "WxH", width, height }.
M.RESOLUTION_LIMIT = 5
M.RESOLUTION_MIN_HEIGHT = 1080

function M.resolutionSteps(modes)
  local seen, all, native, current = {}, {}, nil, nil
  for _, mode in ipairs(modes or {}) do
    local w, h = tonumber(mode.width), tonumber(mode.height)
    if w ~= nil and h ~= nil and w > 0 and h > 0 then
      local key = w .. "x" .. h
      if not seen[key] then
        seen[key] = { key = key, width = w, height = h }
        table.insert(all, seen[key])
      end
      if mode.preferred == true and native == nil then
        native = seen[key]
      end
      if mode.current == true then
        current = seen[key]
      end
    end
  end
  if #all == 0 then
    return {}
  end
  -- largest first while choosing
  table.sort(all, function(a, b)
    local areaA, areaB = a.width * a.height, b.width * b.height
    if areaA ~= areaB then
      return areaA > areaB
    end
    return a.width > b.width
  end)
  native = native or all[1]
  local aspect = native.width / native.height
  local list, listed = {}, {}
  for _, size in ipairs(all) do
    if #list < M.RESOLUTION_LIMIT and size.height >= M.RESOLUTION_MIN_HEIGHT
      and math.abs(size.width / size.height - aspect) < 0.01 then
      table.insert(list, size)
      listed[size.key] = true
    end
  end
  for _, extra in ipairs({ native, current }) do
    if extra ~= nil and not listed[extra.key] then
      table.insert(list, extra)
      listed[extra.key] = true
    end
  end
  table.sort(list, function(a, b)
    local areaA, areaB = a.width * a.height, b.width * b.height
    if areaA ~= areaB then
      return areaA < areaB
    end
    return a.width < b.width
  end)
  return list
end

-- Short name of a resolution, the one people know: "4K", "1440p".
function M.resolutionLabel(key)
  local w, h = string.match(tostring(key), "^(%d+)x(%d+)$")
  w, h = tonumber(w), tonumber(h)
  if w == nil then
    return tostring(key)
  end
  if h >= 4320 then
    return "8K"
  elseif w >= 6000 then
    return "6K"
  elseif w >= 5120 and h >= 2880 then
    return "5K"
  elseif w >= 5120 and h >= 2160 then
    return "5K2K"
  elseif w >= 3840 and h >= 2160 then
    return "4K"
  end
  return h .. "p"
end

-- The refresh rates one resolution offers, slowest first: one per whole rate,
-- since 59.94 and 60 are the same choice (the faster exact mode is kept), and
-- from 60 Hz up - slower rates only when there is nothing else. Each step is
-- { label = "144", mode = <the mode line> }.
M.REFRESH_MIN_MHZ = 59500

function M.refreshSteps(modes, resolution)
  local byWhole, wholes, slow = {}, {}, {}
  for _, mode in ipairs(modes or {}) do
    if mode.width .. "x" .. mode.height == resolution and tonumber(mode.refresh_mhz) ~= nil then
      local whole = math.floor(mode.refresh_mhz / 1000 + 0.5)
      local bucket = mode.refresh_mhz >= M.REFRESH_MIN_MHZ and byWhole or slow
      local kept = bucket[whole]
      if kept == nil then
        bucket[whole] = mode
      elseif mode.refresh_mhz > kept.refresh_mhz then
        bucket[whole] = mode
      end
    end
  end
  if next(byWhole) == nil then
    byWhole = slow
  end
  for whole, mode in pairs(byWhole) do
    table.insert(wholes, { label = tostring(whole), mode = mode })
  end
  table.sort(wholes, function(a, b)
    return a.mode.refresh_mhz < b.mode.refresh_mhz
  end)
  return wholes
end

-- Index (1-based) of the step whose rate is nearest `refreshMhz`, so moving
-- the resolution slider keeps the refresh rate when the new size offers it.
-- nil for an empty list.
function M.nearestRefresh(steps, refreshMhz)
  local best, bestGap = nil, math.huge
  for index, step in ipairs(steps or {}) do
    local gap = math.abs(step.mode.refresh_mhz - (tonumber(refreshMhz) or 0))
    if gap < bestGap then
      best, bestGap = index, gap
    end
  end
  return best
end

-- Output scale: the range Umbriel accepts (0.25 to 4.0).
M.SCALE_MIN, M.SCALE_MAX = 0.25, 4

function M.isScale(value)
  return type(value) == "number" and value == value
    and value >= M.SCALE_MIN and value <= M.SCALE_MAX
end

-- Short reading of a scale: 1 -> "1", 1.25 -> "1.25", 1.5 -> "1.5".
function M.scaleText(value)
  local text = string.format("%.2f", tonumber(value) or 1)
  text = string.gsub(text, "0+$", "")
  text = string.gsub(text, "%.$", "")
  return text
end

-- A scale as a TOML float: always with a decimal point, since Umbriel types
-- `scale` as a float ("2.0", "1.25").
function M.scaleToml(value)
  local text = M.scaleText(value)
  if string.find(text, ".", 1, true) == nil then
    text = text .. ".0"
  end
  return text
end

-- The scale buttons for an output: the presets that leave its short side at
-- least SCALE_MIN_SIDE logical pixels (a 1080p panel stops at 1.5x, 1440p at
-- 2x, 4K goes to 3x - five at most, so they fit one row), plus its live scale in order when that is something else (set
-- by hand or another tool), so it still shows. Without a mode size every
-- preset up to 2x is offered.
M.SCALE_PRESETS = { 1, 1.25, 1.5, 2, 3 }
M.SCALE_MIN_SIDE = 720

function M.scaleSteps(live, modeWidth, modeHeight)
  local side = math.min(tonumber(modeWidth) or 0, tonumber(modeHeight) or 0)
  local current = tonumber(live)
  local steps, listed = {}, false
  for _, value in ipairs(M.SCALE_PRESETS) do
    local fits = side > 0 and side / value >= M.SCALE_MIN_SIDE or (side <= 0 and value <= 2)
    if value == 1 or fits then
      table.insert(steps, value)
      if current ~= nil and math.abs(value - current) < 0.001 then
        listed = true
      end
    end
  end
  if current ~= nil and not listed and M.isScale(current) then
    table.insert(steps, current)
    table.sort(steps)
  end
  return steps
end

-- ── what to call a display, and what it is ──────────────────────────────────

-- A laptop's own panel, by its connector.
function M.isBuiltIn(name)
  local value = tostring(name or "")
  return string.match(value, "^eDP%-") ~= nil or string.match(value, "^LVDS%-") ~= nil
    or string.match(value, "^DSI%-") ~= nil
end

-- The built-in panel by what it is (laptops report a panel code as model),
-- any other by its model, else its make, else its connector.
function M.displayTitle(output, builtInLabel)
  local name = tostring((output or {}).name or "")
  if M.isBuiltIn(name) then
    return builtInLabel or "Built-in Display"
  end
  local model = string.match(tostring(output.model or ""), "^%s*(.-)%s*$")
  if model ~= "" and string.match(model, "^0[xX]%x+$") == nil and string.match(model, "^%x+$") == nil then
    return model
  end
  local make = string.match(tostring(output.make or ""), "^%s*(.-)%s*$")
  if make ~= "" then
    return make
  end
  return name
end

-- Pixels per inch from the mode and the size in mm the EDID reports, or nil
-- when that size cannot be trusted: none at all, a shape that disagrees with
-- the mode's, or a TV's made-up figure (outside 50-600 ppi).
function M.pixelDensity(width, height, widthMm, heightMm)
  width, height = tonumber(width) or 0, tonumber(height) or 0
  widthMm, heightMm = tonumber(widthMm) or 0, tonumber(heightMm) or 0
  if width <= 0 or height <= 0 or widthMm <= 0 or heightMm <= 0 then
    return nil
  end
  local across = width / (widthMm / 25.4)
  local down = height / (heightMm / 25.4)
  if math.abs(across - down) / math.max(across, down) > 0.1 then
    return nil
  end
  local ppi = math.floor((across + down) / 2 + 0.5)
  if ppi < 50 or ppi > 600 then
    return nil
  end
  return ppi
end

-- "1920×1080 · 120 Hz · 144 ppi" for a live mode; the density is left out
-- when it cannot be trusted (see pixelDensity).
function M.displaySpecs(mode, physical)
  if mode == nil then
    return ""
  end
  local parts = { mode.width .. "×" .. mode.height }
  local hz = math.floor((tonumber(mode.refresh_mhz) or 0) / 1000 + 0.5)
  if hz > 0 then
    table.insert(parts, hz .. " Hz")
  end
  physical = physical or {}
  local ppi = M.pixelDensity(mode.width, mode.height, physical.width_mm, physical.height_mm)
  if ppi ~= nil then
    table.insert(parts, ppi .. " ppi")
  end
  return table.concat(parts, " · ")
end

return M
