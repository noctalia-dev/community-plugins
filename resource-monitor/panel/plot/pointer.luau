--!nonstrict
-- Pointer gestures live in plot coordinates. Navigation receives either
-- an interval to zoom into or a sample to pin.
local pointer = {}
local function timeAt(view, x)
  return view.start + math.clamp(x, 0, 1) * (view["end"] - view.start)
end
function pointer.fraction(view, n)
  if view.knee > 0 then
    return math.log(1 + n / view.knee) / math.log(1 + view.scale / view.knee)
  end
  return n / view.scale
end
function pointer.x(view, stamp)
  if view.start == view["end"] then
    return 1
  end
  return math.clamp((stamp - view.start) / (view["end"] - view.start), 0, 1)
end

-- Prefer a nearby spike under the pointer. Reject points across a sampling gap.
local function hitTest(view, x, y)
  local width, height = table.unpack(view.plotSize)
  local target = timeAt(view, x)
  local best, score = nil, math.huge
  for _, line in ipairs(view.traces) do
    local points = line.points
    local lo, hi = 1, #points
    while lo < hi do
      local mid = math.floor((lo + hi) / 2)
      if points[mid][1] < target then
        lo = mid + 1
      else
        hi = mid
      end
    end
    local inGap = lo > 1
      and view.breaks[lo]
      and target - points[lo - 1][1] > 1.5 * view.interval
      and points[lo][1] - target > 1.5 * view.interval
    if inGap then
      continue
    end
    for i = math.max(1, lo - 3), math.min(#points, lo + 2) do
      local p = points[i]
      local dx = math.abs(pointer.x(view, p[1]) - x) * width
      local across = view.breaks[p[1] < target and i + 1 or i]
      local near = math.abs(p[1] - target) <= 1.5 * view.interval
      if
        p[view.valueIndex] >= 0
        and (near or not across)
        and (dx <= 8 or i == lo or i == lo - 1)
      then
        local function delta(n)
          return math.abs(1 - y - math.min(1, pointer.fraction(view, n))) * height
        end
        local dy = delta(p[view.valueIndex])
        if view.lowIndex then
          dy = math.min(dy, delta(p[view.lowIndex]))
        end
        local distance = dx + math.min(8, dy * 0.55)
        if distance < score then
          best, score =
            { line = line, index = i, stamp = p[1], x = pointer.x(view, p[1]) }, distance
        end
      end
    end
  end
  return best
end

-- Each panel owns its cursor. Notify the renderer only when the marker
-- or drag overlay changes. Vertical motion can move the tooltip alone.
function pointer.new(publish)
  local self = { cursor = { mode = "idle" } }
  local lastMotion = 0
  function self.clear()
    if self.cursor.mode ~= "idle" then
      self.cursor = { mode = "idle" }
      publish(nil)
    end
  end
  local function point(view, x, y, anchor)
    local previous = self.cursor
    local hit = not anchor and hitTest(view, x, y) or nil
    local snapped = hit and hit.x or x
    local index = hit and hit.index or 0
    self.cursor = {
      mode = anchor and "drag" or "hover",
      x = x,
      y = y,
      anchor = anchor,
      hit = hit,
      snapped = snapped,
      index = index,
    }
    -- Save the real position even if several pixels resolve to one reading.
    -- Vertical motion moves the tooltip without redrawing the chart.
    if previous.anchor == anchor and previous.snapped == snapped and previous.index == index then
      return hit and (previous.hit.line ~= hit.line or previous.y ~= y)
    end
    publish(self.cursor)
    return true
  end

  function self.refresh(view)
    local c = self.cursor
    if c.mode == "hover" then
      point(view, c.x, c.y)
    end
  end

  function self.move(view, x, y)
    lastMotion = noctalia.nowMs()
    local c = self.cursor
    if c.x == x and c.y == y then
      return false
    end
    return point(view, x, y, c.anchor)
  end

  function self.down(view, x, y)
    point(view, x, y, x)
  end

  function self.release(view, x, y)
    local anchor = self.cursor.anchor
    if math.abs(x - anchor) > 0.025 and #view.ranges > 1 then
      return { start = timeAt(view, math.min(anchor, x)), stop = timeAt(view, math.max(anchor, x)) }
    end
    return hitTest(view, x, y)
  end

  function self.expired(now)
    -- A jump straight out of the panel can skip its surrounding hover areas.
    return self.cursor.mode == "hover" and now - lastMotion > 6000
  end

  return self
end
return pointer
