--!nonstrict
-- Pure layout math for virtualized lists and grids.
local M = {}

function M.columns(width, cardWidth, gap, setting)
  local fixed = math.floor(tonumber(setting) or 0)
  if fixed > 0 then
    return fixed
  end
  return math.max(1, math.floor((width + gap) / (cardWidth + gap)))
end

-- Card width that fills the row exactly once the column count is known.
function M.fitCardWidth(width, columns, gap)
  return math.floor((width - gap * (columns - 1)) / columns)
end

function M.rowCount(total, columns)
  if total <= 0 then
    return 0
  end
  return math.floor((total + columns - 1) / columns)
end

-- Rows [first, last] (1-based) that must be rendered for a scroll offset: the visible rows
-- plus `buffer` rows above and below. Returns 1, 0 for an empty list.
function M.window(offset, viewport, rowHeight, rows, buffer)
  if rows <= 0 or rowHeight <= 0 then
    return 1, 0
  end
  buffer = buffer or 1
  offset = math.max(0, tonumber(offset) or 0)
  local first = math.floor(offset / rowHeight) + 1
  local last = math.floor((offset + math.max(viewport, 1) - 1) / rowHeight) + 1
  first = math.max(1, first - buffer)
  last = math.min(rows, last + buffer)
  if first > last then
    first = last
  end
  return first, last
end

-- Row ranges to build: the scroll window, plus the selected row (with `buffer` rows around
-- it) when it lies outside, so a keyboard move can reveal it without the plugin guessing
-- the scroll offset. Ranges are sorted and merged when they touch.
function M.ranges(first, last, selectedRow, rows, buffer)
  if rows <= 0 then
    return {}
  end
  buffer = buffer or 1
  local list = { { first, last } }
  if selectedRow ~= nil and selectedRow >= 1 and selectedRow <= rows then
    table.insert(list, { math.max(1, selectedRow - buffer), math.min(rows, selectedRow + buffer) })
  end
  table.sort(list, function(a, b)
    return a[1] < b[1]
  end)
  local out = {}
  for _, r in ipairs(list) do
    local prev = out[#out]
    if prev ~= nil and r[1] <= prev[2] + 1 then
      prev[2] = math.max(prev[2], r[2])
    else
      table.insert(out, { r[1], r[2] })
    end
  end
  return out
end

-- Item index range (1-based, inclusive) covered by rows [first, last].
function M.itemRange(first, last, columns, total)
  local a = (first - 1) * columns + 1
  local b = math.min(total, last * columns)
  return a, b
end

-- Spacer heights around the rendered rows. `gap` sits between rows only.
function M.spacers(first, last, rows, rowHeight)
  local above = (first - 1) * rowHeight
  local below = math.max(0, rows - last) * rowHeight
  return above, below
end

-- Moves a 1-based selection inside a grid. dir: left/right/up/down/pageup/pagedown/home/end.
function M.move(index, dir, columns, total, pageRows)
  if total <= 0 then
    return 1
  end
  index = math.max(1, math.min(total, index or 1))
  local step = {
    left = -1, right = 1, up = -columns, down = columns,
    pageup = -columns * (pageRows or 3), pagedown = columns * (pageRows or 3),
  }
  if dir == "home" then
    return 1
  elseif dir == "end" then
    return total
  end
  local n = index + (step[dir] or 0)
  return math.max(1, math.min(total, n))
end

-- Horizontal strip: items [first, last] visible for a scroll position measured in items.
function M.stripWindow(position, visible, total, buffer)
  if total <= 0 then
    return 1, 0
  end
  buffer = buffer or 2
  local first = math.max(1, math.floor(position) + 1 - buffer)
  local last = math.min(total, math.floor(position) + visible + buffer)
  return first, last
end

-- Coverflow transform for a card `d` slots away from the selection (d may be fractional
-- while sliding). Returns translateX (px), scale, rotation (deg) and opacity.
function M.coverflow(d, spacing, opts)
  opts = opts or {}
  local ad = math.abs(d)
  local sign = d < 0 and -1 or 1
  local tx
  if ad <= 1 then
    tx = d * spacing
  else
    tx = sign * (spacing + (ad - 1) * spacing * (opts.tail or 0.55))
  end
  local scale = math.max(opts.minScale or 0.45, 1 - ad * (opts.scaleStep or 0.18))
  local rotation = -sign * math.min(ad, 1) * (opts.maxRotation or 12)
  local opacity = math.max(0, 1 - math.max(0, ad - 0.5) * (opts.fade or 0.3))
  if ad > (opts.maxVisible or 3.5) then
    opacity = 0
  end
  return tx, scale, rotation, opacity
end

-- Critically damped approach of `current` to `target`; returns new value and whether it
-- settled. speed is a multiplier from settings; 0 snaps immediately.
function M.ease(current, target, deltaMs, speed)
  if speed == nil or speed <= 0 then
    return target, true
  end
  local k = 1 - math.exp(-(tonumber(deltaMs) or 16) / (110 / speed))
  local v = current + (target - current) * k
  if math.abs(target - v) < 0.002 then
    return target, true
  end
  return v, false
end

return M
