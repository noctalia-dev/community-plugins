--!nonstrict
-- Shared controls and formatting. Values come from the frame being drawn.
local widgets = {
  dim = "on_surface_variant",
  pinColor = noctalia.isDarkMode() and "#ffd38a" or "#954200",
}
function widgets.text(s, size, color, weight, maxWidth)
  return ui.label({
    text = s,
    fontSize = size or 13,
    color = color or "on_surface",
    fontWeight = weight or "normal",
    maxLines = 1,
    maxWidth = maxWidth,
  })
end
function widgets.between(a, b)
  return ui.row({ align = "center", justify = "space_between" }, { a, b })
end
function widgets.duration(seconds)
  seconds = math.max(0, math.round(seconds))
  if seconds < 60 then
    return seconds .. "s"
  end
  if seconds >= 3600 then
    local h, m = math.floor(seconds / 3600), math.floor(seconds % 3600 / 60)
    return h .. "h" .. (m > 0 and " " .. m .. "m" or "")
  end
  local rest = seconds % 60
  return math.floor(seconds / 60) .. "m" .. (rest == 0 and "" or " " .. rest .. "s")
end
function widgets.timeLabel(view, t)
  return noctalia.formatTime(
    view.latest - t > 43200 and "{:%d %b %H:%M:%S %Z}" or "{:%H:%M:%S %Z}",
    math.floor(t)
  )
end
function widgets.cell(w, node, align)
  return ui.row({ width = w, justify = align or "start", align = "center", clip = true }, { node })
end
function widgets.box(w, h, c)
  return ui.box({ width = w, height = h, fill = c, radius = 2 })
end
function widgets.swatch(dashed, ink)
  if dashed then
    return ui.row({ gap = 3 }, { widgets.box(5, 3, ink), widgets.box(5, 3, ink) })
  end
  return widgets.box(13, 3, ink)
end

function widgets.tiny(values, width, height, color, maximum, breaks)
  if not values or #values == 0 then
    return widgets.box(width, height, "on_surface/0")
  end
  if breaks and table.find(breaks, true) then
    local points = {}
    for i, v in ipairs(values) do
      if breaks[i] then
        table.insert(points, -1)
      end
      table.insert(points, v)
    end
    values = points
  end
  local scale = maximum or math.max(1, table.unpack(values))
  -- ui.graph joins every pair of values. Split sparse series into
  -- contiguous runs so an absent reading never becomes an idle sample.
  if table.find(values, -1) then
    local nodes = {}
    local i = 1
    while i <= #values do
      local start = i
      local missing = values[i] < 0
      while i <= #values and (values[i] < 0) == missing do
        i += 1
      end
      local w = math.floor(width * (i - 1) / #values) - math.floor(width * (start - 1) / #values)
      if w > 0 then
        local node
        if missing then
          node = widgets.box(w, height, "on_surface/0")
        elseif w < 4 or i - start == 1 then
          node = ui.box({
            width = w,
            height = 2,
            fill = color,
            translateY = math.floor(
              (height - 2) * (1 - math.min(1, values[start] / math.max(1, scale)))
            ),
          })
        else
          node = widgets.tiny({ table.unpack(values, start, i - 1) }, w, height, color, scale)
        end
        table.insert(nodes, node)
      end
    end
    return ui.row({ width = width, height = height, gap = 0, align = "start", clip = true }, nodes)
  end
  local pts = {}
  for i = 0, 100 do
    local left = math.max(1, math.floor(i * #values / 101) + 1)
    local right = math.max(left, math.floor((i + 1) * #values / 101))
    local value = values[left] or 0
    for j = left + 1, right do
      value = math.max(value, values[j] or 0)
    end
    table.insert(pts, math.min(1, value / math.max(1, scale)))
  end
  for _ = 1, 3 do
    table.insert(pts, 1, pts[1])
  end
  return ui.graph({
    width = width,
    height = height,
    values = pts,
    color = color,
    lineWidth = 1.5,
    fillOpacity = 0.15,
  })
end

return widgets
