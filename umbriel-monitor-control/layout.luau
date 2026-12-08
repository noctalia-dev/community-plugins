--!nonstrict
-- Arrangement map geometry for the Monitor Control panel, kept free of host
-- globals so it can be unit-tested outside Noctalia (see tests/run.lua).
--
-- Umbriel positions are top-left logical coordinates and y grows downward, so an
-- output sitting above another has the smaller y. A mode's logical size is its
-- pixel size divided by the output scale, which is the space `position` lives in.

local M = {}

-- A 90/270 transform swaps the extents, flipped or not - that swap is part of
-- the space `position` lives in.
function M.swapsExtents(transform)
  local value = transform or "normal"
  return value == "90" or value == "270"
    or value == "flipped-90" or value == "flipped-270"
end

-- Logical width, height and the current mode of an output (mode / scale), or
-- nil when the output has no usable mode. A 90/270 transform swaps the extents,
-- which is the space `position` lives in.
function M.logicalSize(output)
  local scale = tonumber(output.scale) or 1
  if scale <= 0 then
    scale = 1
  end
  local modes = output.modes or {}
  local current = nil
  for _, mode in ipairs(modes) do
    if mode.current == true then
      current = mode
      break
    end
  end
  current = current or modes[1]
  if current == nil or type(current.width) ~= "number" or type(current.height) ~= "number" then
    return nil
  end
  local w, h = current.width, current.height
  if M.swapsExtents(output.transform) then
    w, h = h, w
  end
  return w / scale, h / scale, current
end

local function round(value)
  return math.floor(value + 0.5)
end

-- Enabled outputs as rectangles in logical space: name, x, y, w, h plus the
-- mode's own width, height and refresh for labelling. Disabled outputs take no
-- room in the arrangement, so they are not drawn.
function M.rects(outputs)
  local rects = {}
  for _, output in ipairs(outputs or {}) do
    if output.enabled == true and type(output.name) == "string" then
      local w, h, mode = M.logicalSize(output)
      if w ~= nil then
        local position = output.position or {}
        table.insert(rects, {
          name = output.name,
          x = round(tonumber(position.x) or 0),
          y = round(tonumber(position.y) or 0),
          w = round(w),
          h = round(h),
          mode_width = mode.width,
          mode_height = mode.height,
          refresh_mhz = mode.refresh_mhz,
        })
      end
    end
  end
  return rects
end

-- Bounding box of the arrangement, or nil when there is nothing to draw.
function M.bounds(rects)
  if #rects == 0 then
    return nil
  end
  local minX, minY, maxX, maxY = math.huge, math.huge, -math.huge, -math.huge
  for _, rect in ipairs(rects) do
    minX = math.min(minX, rect.x)
    minY = math.min(minY, rect.y)
    maxX = math.max(maxX, rect.x + rect.w)
    maxY = math.max(maxY, rect.y + rect.h)
  end
  return minX, minY, maxX, maxY
end

-- Scales the whole arrangement into width x height keeping its aspect ratio,
-- then centres it. Returns scale and the canvas-space origin of logical (0, 0).
-- inset (canvas pixels, default 0) keeps that much empty margin on every side,
-- so there is room to drop a monitor beyond the current outer edges.
function M.fit(rects, width, height, inset)
  local minX, minY, maxX, maxY = M.bounds(rects)
  if minX == nil then
    return nil
  end
  inset = math.max(tonumber(inset) or 0, 0)
  local innerW = math.max(width - 2 * inset, 1)
  local innerH = math.max(height - 2 * inset, 1)
  local spanX = math.max(maxX - minX, 1)
  local spanY = math.max(maxY - minY, 1)
  local scale = math.min(innerW / spanX, innerH / spanY)
  local offsetX = (width - spanX * scale) / 2 - minX * scale
  local offsetY = (height - spanY * scale) / 2 - minY * scale
  return scale, offsetX, offsetY
end

-- One rectangle in canvas pixels: integers, and at least MIN_PX on each side so
-- a small monitor still shows a readable box.
M.MIN_PX = 3

function M.place(rect, scale, offsetX, offsetY)
  return {
    name = rect.name,
    x = math.floor(rect.x * scale + offsetX + 0.5),
    y = math.floor(rect.y * scale + offsetY + 0.5),
    w = math.max(math.floor(rect.w * scale + 0.5), M.MIN_PX),
    h = math.max(math.floor(rect.h * scale + 0.5), M.MIN_PX),
    rect = rect,
  }
end

-- The drawable map: rectangles in canvas pixels grouped into horizontal bands,
-- so a flex row/column layout can place every monitor without absolute
-- positioning. Rectangles that overlap vertically share a band (side-by-side
-- monitors), stacked ones get a band each. Bands and their items come back
-- sorted top-to-bottom, left-to-right.
-- frame (optional): { scale, offsetX, offsetY } to draw with instead of fitting
-- rects - the panel keeps one frame while it is open so nothing rescales
-- under the pointer.
function M.map(rects, width, height, inset, frame)
  local scale, offsetX, offsetY
  if frame ~= nil then
    scale, offsetX, offsetY = frame.scale, frame.offsetX, frame.offsetY
  else
    scale, offsetX, offsetY = M.fit(rects, width, height, inset)
  end
  if scale == nil then
    return { bands = {}, items = {}, width = width, height = height, scale = 1, offsetX = 0, offsetY = 0 }
  end

  local items = {}
  for _, rect in ipairs(rects) do
    table.insert(items, M.place(rect, scale, offsetX, offsetY))
  end
  table.sort(items, function(a, b)
    if a.y ~= b.y then
      return a.y < b.y
    end
    return a.x < b.x
  end)

  local bands = {}
  for _, item in ipairs(items) do
    local band = bands[#bands]
    if band ~= nil and item.y < band.bottom then
      band.bottom = math.max(band.bottom, item.y + item.h)
      table.insert(band.items, item)
    else
      table.insert(bands, { top = item.y, bottom = item.y + item.h, items = { item } })
    end
  end
  for _, band in ipairs(bands) do
    table.sort(band.items, function(a, b)
      return a.x < b.x
    end)
  end

  return {
    bands = bands,
    items = items,
    width = width,
    height = height,
    scale = scale,
    offsetX = offsetX,
    offsetY = offsetY,
  }
end

-- ── drag and snap ────────────────────────────────────────────────────────────

local function overlaps(a, b)
  return a.x < b.x + b.w and b.x < a.x + a.w
    and a.y < b.y + b.h and b.y < a.y + a.h
end

-- Every place a dragged monitor can snap to: flush against each side of each
-- other enabled monitor, lined up with that neighbour's start, centre or end
-- along the shared edge. target: { x, y, w, h } of the monitor being dragged
-- (its current spot is always kept as a "stay" slot, so a short drag that ends
-- where it started changes nothing); others: { x, y, w, h } of the rest.
-- Slots that would overlap another monitor are dropped, duplicates merged.
-- Each slot says which way its alternatives differ: "h" for a left/right slot
-- (the options differ in y, so the panel marks it with a horizontal line
-- through its centre), "v" for an above/below one (they differ in x).
-- Whole logical pixels, as the config wants them.
function M.slots(target, others)
  local w, h = target.w, target.h
  local list, seen = {}, {}
  local function add(x, y, axis, stay)
    x, y = round(x), round(y)
    local key = x .. "," .. y
    if seen[key] then
      return
    end
    local slot = { x = x, y = y, w = w, h = h, axis = axis, stay = stay == true }
    if not slot.stay then
      for _, other in ipairs(others or {}) do
        if overlaps(slot, other) then
          return
        end
      end
    end
    seen[key] = true
    table.insert(list, slot)
  end

  add(target.x or 0, target.y or 0, "h", true)
  for _, other in ipairs(others or {}) do
    local alongY = { other.y, other.y + (other.h - h) / 2, other.y + other.h - h }
    for _, y in ipairs(alongY) do
      add(other.x - w, y, "h")
      add(other.x + other.w, y, "h")
    end
    local alongX = { other.x, other.x + (other.w - w) / 2, other.x + other.w - w }
    for _, x in ipairs(alongX) do
      add(x, other.y - h, "v")
      add(x, other.y + other.h, "v")
    end
  end
  return list
end

-- The canvas frame for the whole map: every monitor plus every slot any of
-- them could snap to, so a drop target is never off the edge of the map.
-- Returns { scale, offsetX, offsetY } or nil when there is nothing to draw.
function M.frame(rects, width, height, inset)
  local boxes = {}
  for _, rect in ipairs(rects) do
    table.insert(boxes, rect)
    local others = {}
    for _, other in ipairs(rects) do
      if other.name ~= rect.name then
        table.insert(others, other)
      end
    end
    for _, slot in ipairs(M.slots(rect, others)) do
      table.insert(boxes, slot)
    end
  end
  local scale, offsetX, offsetY = M.fit(boxes, width, height, inset)
  if scale == nil then
    return nil
  end
  return { scale = scale, offsetX = offsetX, offsetY = offsetY }
end

-- Whether every rect still lies inside a frame drawn on a width x height
-- canvas (the panel refits only when a move pushed something off the map).
function M.frameHolds(frame, rects, width, height)
  if frame == nil then
    return false
  end
  for _, rect in ipairs(rects) do
    local x0 = rect.x * frame.scale + frame.offsetX
    local y0 = rect.y * frame.scale + frame.offsetY
    local x1 = (rect.x + rect.w) * frame.scale + frame.offsetX
    local y1 = (rect.y + rect.h) * frame.scale + frame.offsetY
    if x0 < -0.5 or y0 < -0.5 or x1 > width + 0.5 or y1 > height + 0.5 then
      return false
    end
  end
  return true
end

-- A position coordinate typed into the panel: an integer, optionally signed,
-- in logical pixels. Returns the number, or nil plus why it was rejected, so
-- the caller can keep a bad value out of the config.
M.COORDINATE_LIMIT = 100000

function M.coordinate(text)
  if type(text) == "number" then
    if text ~= math.floor(text) then
      return nil, "not a whole number"
    end
    if math.abs(text) > M.COORDINATE_LIMIT then
      return nil, "out of range"
    end
    return text
  end
  if type(text) ~= "string" then
    return nil, "not a number"
  end
  local trimmed = text:match("^%s*(.-)%s*$")
  if trimmed == "" then
    return nil, "empty"
  end
  local sign, digits = trimmed:match("^([%+%-]?)(%d+)$")
  if digits == nil then
    return nil, "not a whole number"
  end
  local value = tonumber(digits)
  if sign == "-" then
    value = -value
  end
  if math.abs(value) > M.COORDINATE_LIMIT then
    return nil, "out of range"
  end
  return value
end

-- The text a coordinate field is seeded with. Zero is spelled "0" whatever the
-- host's number model does with negative zero (Lua 5.1 keeps -0.0, so tostring
-- would print "-0").
function M.coordinateText(value)
  local number = M.coordinate(value)
  if number == nil or number == 0 then
    return "0"
  end
  return tostring(number)
end

-- Drawing plan: the map as rows of offsets, so a flex layout can reproduce
-- absolute positions. Every offset is the empty space that precedes a row
-- (offsetY) or an item inside its row (offsetX), and a caller must emit it as a
-- NON-flexible spacer - a growing spacer swallows the free space and pushes
-- every monitor to the far edge.
function M.plan(map)
  local rows, cursorY = {}, 0
  for _, band in ipairs(map.bands) do
    local row = { height = band.bottom - band.top, offsetY = band.top - cursorY, items = {} }
    local cursorX = 0
    for _, item in ipairs(band.items) do
      table.insert(row.items, {
        name = item.name,
        x = item.x,
        y = item.y,
        w = item.w,
        h = item.h,
        offsetX = item.x - cursorX,
        offsetY = item.y - band.top,
      })
      cursorX = item.x + item.w
    end
    table.insert(rows, row)
    cursorY = band.bottom
  end
  return { rows = rows, width = map.width, height = map.height }
end

return M
