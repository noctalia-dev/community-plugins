--!nonstrict
local util = require("./util.luau")

local M = {}

M.RATIO_TOLERANCE = 0.05

-- Make and model from the compositor's description, for people to read and to show in
-- screenshots: no serial number ("0x9510B47F"), no "(DP-5)" (the connector is shown on its
-- own), and the long EDID vendor names shortened.
M.VENDORS = {
  ["Acer Technologies"] = "Acer", ["Microstep"] = "MSI", ["Micro-Star International"] = "MSI",
  ["Dell Inc."] = "Dell", ["Samsung Electric Company"] = "Samsung", ["LG Electronics"] = "LG",
  ["ASUSTek COMPUTER INC"] = "ASUS", ["Lenovo Group Limited"] = "Lenovo", ["Hewlett Packard"] = "HP",
  ["BOE Technology Group Co., Ltd"] = "BOE", ["AU Optronics"] = "AUO", ["Chimei Innolux Corporation"] = "Innolux",
}

function M.modelName(description, connector)
  local s = tostring(description or "")
  if connector then
    s = string.gsub(s, "%s*%(" .. string.gsub(connector, "%p", "%%%0") .. "%)%s*$", "")
  end
  s = string.gsub(s, "%s*%([%w_.:-]+%)%s*$", "")
  local words = {}
  for w in string.gmatch(s, "%S+") do
    -- Serial numbers: 0x-prefixed hex, or long runs of digits.
    if not (string.match(w, "^0[xX]%x+$") or string.match(w, "^%d%d%d%d%d%d+$")) then
      table.insert(words, w)
    end
  end
  s = table.concat(words, " ")
  for long, short in pairs(M.VENDORS) do
    if util.startsWith(s, long .. " ") or s == long then
      s = short .. string.sub(s, #long + 1)
    end
  end
  return s
end

-- API 56 has no pixelWidth/pixelHeight, so pixel size is the logical size times the
-- integer wl_output scale.
-- Pure: Hyprland's view of each monitor from `hyprctl -j monitors`: mode size in pixels and
-- the transform (1, 3, 5 and 7 turn it a quarter).
function M.parseHyprMonitors(text)
  local ok, data = pcall(function()
    return noctalia.json.decode(text or "")
  end)
  if not ok or type(data) ~= "table" then
    return nil
  end
  local out = {}
  for _, m in ipairs(data) do
    if type(m) == "table" and type(m.name) == "string" then
      out[m.name] = { width = tonumber(m.width) or 0, height = tonumber(m.height) or 0, transform = tonumber(m.transform) or 0 }
    end
  end
  return out
end

-- Noctalia reports a rotated output's size from xdg-output, and on Hyprland that size can
-- fall back to the unrotated mode after new surfaces are made on it (seen live with a
-- transform-1 headless output: 1080x1920, then 1920x1080 after the first wallpaper). The
-- compositor's transform decides: an output whose reported shape disagrees with its mode
-- turned by the transform gets width and height swapped.
function M.orient(list, hypr, onSwap)
  if type(hypr) ~= "table" then
    return list
  end
  for _, o in ipairs(list) do
    local h = hypr[o.name]
    if h and h.width > 0 and h.height > 0 and h.width ~= h.height and o.width ~= o.height then
      local turned = h.transform % 2 == 1
      local wantTall = (turned and h.width > h.height) or (not turned and h.height > h.width)
      if (o.height > o.width) ~= wantTall then
        local w, h0 = o.width, o.height
        o.width, o.height = o.height, o.width
        o.logicalWidth, o.logicalHeight = o.logicalHeight, o.logicalWidth
        if onSwap then
          onSwap(o, w, h0)
        end
      end
    end
  end
  return list
end

function M.normalize(raw)
  local list = {}
  for _, o in ipairs(raw or {}) do
    if type(o) == "table" and util.isValidConnector(o.name) then
      local scale = tonumber(o.scale) or 1
      local w = math.floor((tonumber(o.width) or 0) * scale + 0.5)
      local h = math.floor((tonumber(o.height) or 0) * scale + 0.5)
      table.insert(list, {
        name = o.name,
        description = o.description or "",
        model = M.modelName(o.description, o.name),
        width = w,
        height = h,
        logicalWidth = tonumber(o.width) or 0,
        logicalHeight = tonumber(o.height) or 0,
        scale = scale,
        focused = o.focused == true,
        x = tonumber(o.x) or 0,
        y = tonumber(o.y) or 0,
      })
    end
  end
  table.sort(list, function(a, b)
    if a.x == b.x then
      return a.name < b.name
    end
    return a.x < b.x
  end)
  return list
end

-- Names people read instead of connectors ("DP-5" says nothing about which screen it is,
-- and changes after a replug). From position: a row reads Left / Middle / Right, a column
-- Top / Middle / Bottom; anything else, or four or more, is "Monitor N" left to right.
-- `overrides` (connector -> name) come from the Monitor names setting. Always unique.
local function overlaps(a1, a2, b1, b2)
  return a1 < b2 and b1 < a2
end

function M.parseNames(entries)
  local out = {}
  for _, e in ipairs(entries or {}) do
    local conn, name = string.match(tostring(e), "^%s*([%w_.:-]+)%s*=%s*(.-)%s*$")
    if conn and name ~= "" then
      out[conn] = name
    end
  end
  return out
end

function M.label(list, overrides)
  overrides = overrides or {}
  local n = #list
  local names = {}
  local row, column = n >= 2, n >= 2
  for i = 1, n do
    for j = i + 1, n do
      local a, b = list[i], list[j]
      local aw, ah = a.logicalWidth or a.width, a.logicalHeight or a.height
      local bw, bh = b.logicalWidth or b.width, b.logicalHeight or b.height
      if overlaps(a.x, a.x + aw, b.x, b.x + bw) then
        row = false
      end
      if overlaps(a.y, a.y + ah, b.y, b.y + bh) then
        column = false
      end
    end
  end
  local order = {}
  for _, o in ipairs(list) do
    table.insert(order, o)
  end
  table.sort(order, function(a, b)
    if column and not row then
      return a.y < b.y
    end
    if a.x ~= b.x then
      return a.x < b.x
    end
    return a.y < b.y
  end)
  local words = nil
  if n == 1 then
    words = { util.tr("monitor.only") }
  elseif row and n <= 3 then
    words = n == 2 and { util.tr("monitor.left"), util.tr("monitor.right") }
      or { util.tr("monitor.left"), util.tr("monitor.middle"), util.tr("monitor.right") }
  elseif column and n <= 3 then
    words = n == 2 and { util.tr("monitor.top"), util.tr("monitor.bottom") }
      or { util.tr("monitor.top"), util.tr("monitor.middle"), util.tr("monitor.bottom") }
  end
  -- A name two monitors share gets the connector on every one of them, not only the second,
  -- so each "Desk" says which it is (final check, F6).
  local base, count = {}, {}
  for i, o in ipairs(order) do
    base[o.name] = overrides[o.name] or (words and words[i]) or util.tr("monitor.number", { n = i })
    count[base[o.name]] = (count[base[o.name]] or 0) + 1
  end
  for i, o in ipairs(order) do
    local name = base[o.name]
    o.baseLabel = name
    if count[name] > 1 then
      name = name .. " (" .. o.name .. ")"
    end
    o.label = name
    o.order = i
    names[o.name] = name
  end
  return names
end

-- Every monitor a typed name could mean: its connector, its label, or a shared base name.
function M.matches(list, text)
  local function norm(s)
    return (string.gsub(string.lower(s or ""), "%s+", ""))
  end
  local out = {}
  for _, o in ipairs(list) do
    if o.name == text or (o.label and norm(o.label) == norm(text)) or (o.baseLabel and norm(o.baseLabel) == norm(text)) then
      table.insert(out, o.name)
    end
  end
  return out
end

function M.current()
  local list = M.normalize(noctalia.outputs())
  M.label(list, M.parseNames(noctalia.getConfig("monitor_names")))
  return list
end

-- A connector from what a user typed: the connector itself, or a monitor name ("left",
-- "Monitor 2", "monitor2"), case and spaces ignored. nil when nothing matches.
function M.resolve(list, text)
  if type(text) ~= "string" or text == "" then
    return nil
  end
  local function norm(s)
    return (string.gsub(string.lower(s or ""), "%s+", ""))
  end
  for _, o in ipairs(list) do
    if o.name == text then
      return o.name
    end
  end
  for _, o in ipairs(list) do
    if o.label and norm(o.label) == norm(text) then
      return o.name
    end
  end
  -- "focused": the monitor with keyboard focus. A panel cannot tell (Noctalia gives it no
  -- focused output), so the UI sends this word and the core resolves it.
  if norm(text) == "focused" then
    for _, o in ipairs(list) do
      if o.focused then
        return o.name
      end
    end
    return noctalia.focusedOutputName()
  end
  return nil
end

function M.labelOf(list, name)
  local o = M.byName(list, name)
  return (o and o.label) or name
end

function M.byName(list, name)
  for _, o in ipairs(list) do
    if o.name == name then
      return o
    end
  end
  return nil
end

function M.largest(list)
  local best = nil
  for _, o in ipairs(list) do
    if best == nil or o.width * o.height > best.width * best.height then
      best = o
    end
  end
  return best
end

function M.colorSource(list, setting)
  local named = M.resolve(list, setting)
  if named then
    return named
  end
  local big = M.largest(list)
  return big and big.name or nil
end

-- Palette generation follows the last applied wallpaper, so the color source goes last.
function M.applyOrder(names, colorSource)
  local out = {}
  local hasSource = false
  for _, n in ipairs(names) do
    if n == colorSource then
      hasSource = true
    else
      table.insert(out, n)
    end
  end
  if hasSource then
    table.insert(out, colorSource)
  end
  return out
end

function M.names(list)
  local out = {}
  for _, o in ipairs(list) do
    table.insert(out, o.name)
  end
  return out
end

function M.fits(item, output, tolerance)
  if item == nil or output == nil or not item.width or not item.height then
    return false
  end
  return util.ratioMatches(item.width, item.height, output.width, output.height, tolerance or M.RATIO_TOLERANCE)
end

-- 2 = ratio within tolerance and at least the output's resolution, 1 = ratio only,
-- 0 = unknown size or different ratio (still usable with crop fill).
function M.fitScore(item, output)
  if not M.fits(item, output) then
    return 0
  end
  if item.width >= output.width and item.height >= output.height then
    return 2
  end
  return 1
end

-- Unknown size (a file the scan found but nothing has measured yet): could be either
-- orientation, so it ranks after every known fit but before a known wrong orientation.
M.UNKNOWN_FIT = -0.5
-- Square pictures on a clearly wide or tall screen: after every fit, before unknown sizes.
M.SQUARE_FIT = -0.25
-- Width/height ratios between 1/1.4 and 1.4 count as square (1:1 up to about 7:5).
M.SQUARE_RATIO = 1.4

-- fitScore, with -1 for the opposite orientation (portrait on a landscape output), so
-- rotation can leave those for last.
-- "portrait", "landscape" or "square" (within M.SQUARE_RATIO), or nil when the size is
-- unknown. Rotation keeps its candidates bucketed by this.
function M.shapeOf(width, height)
  local w, h = tonumber(width), tonumber(height)
  if w == nil or h == nil or w <= 0 or h <= 0 then
    return nil
  end
  local r = w / h
  if r > 1 / M.SQUARE_RATIO and r < M.SQUARE_RATIO then
    return "square"
  end
  return r < 1 and "portrait" or "landscape"
end

function M.orientedFit(item, output)
  if item ~= nil and output ~= nil and output.width and (tonumber(item.width) == nil or tonumber(item.height) == nil) then
    return M.UNKNOWN_FIT
  end
  local score = M.fitScore(item, output)
  if score > 0 or item == nil or output == nil or not item.width or not item.height or not output.width then
    return score
  end
  -- A square (or near-square) picture fills a 16:9 or 9:16 screen only by losing almost half
  -- of it, so there it ranks after every real fit, though before unmeasured and wrong-way
  -- pictures. On a near-square screen (4:3, 5:4) it is a fit like any other.
  local itemRatio = item.width / item.height
  local outRatio = output.width / output.height
  local squareItem = itemRatio > 1 / M.SQUARE_RATIO and itemRatio < M.SQUARE_RATIO
  local squareOutput = outRatio > 1 / M.SQUARE_RATIO and outRatio < M.SQUARE_RATIO
  if squareItem then
    return squareOutput and 0 or M.SQUARE_FIT
  end
  local itemPortrait = item.height > item.width
  local outPortrait = output.height > output.width
  if itemPortrait ~= outPortrait and not squareOutput then
    return -1
  end
  return 0
end

M.STANDARD_RATIOS = { { 16, 9 }, { 16, 10 }, { 21, 9 }, { 32, 9 }, { 48, 9 }, { 4, 3 }, { 5, 4 }, { 3, 2 }, { 9, 16 }, { 10, 16 }, { 9, 18 } }

-- Wallhaven only knows common ratios; 1366x768 or 3440x1440 map to the closest one.
function M.standardRatio(w, h)
  if not w or not h or h == 0 then
    return nil
  end
  local r = w / h
  local best, bestD = nil, math.huge
  for _, s in ipairs(M.STANDARD_RATIOS) do
    local d = math.abs(r - s[1] / s[2]) / (s[1] / s[2])
    if d < bestD then
      best, bestD = s, d
    end
  end
  if bestD > 0.05 then
    return nil
  end
  return string.format("%dx%d", best[1], best[2])
end

function M.ratioParam(list)
  local seen, out = {}, {}
  for _, o in ipairs(list) do
    local key = M.standardRatio(o.width, o.height)
    if key then
      if not seen[key] then
        seen[key] = true
        table.insert(out, key)
      end
    end
  end
  return table.concat(out, ",")
end

function M.gcd(a, b)
  a, b = math.floor(a or 0), math.floor(b or 0)
  while b ~= 0 do
    a, b = b, a % b
  end
  return a
end

function M.resolutionLabel(o)
  return string.format("%dx%d", o.width, o.height)
end

return M
