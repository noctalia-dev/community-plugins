--!nonstrict
-- Shared controls and formatting. Values come from the frame being drawn.
local widgets = {
  dim = "on_surface_variant",
  pinColor = noctalia.isDarkMode() and "#ffd38a" or "#954200",
}
local tr = noctalia.tr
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
function widgets.driveName(view, name)
  if name == "" then
    return tr("total")
  end
  return view.devices and view.devices[name] and view.devices[name].label or name
end
function widgets.number(key, v, process)
  if type(v) ~= "number" or v < 0 then
    return "—"
  end
  if key == "latency" then
    return string.format(v < 1 and "%.2f ms" or "%.1f ms", v)
  end
  if key:find("Pressure") then
    return string.format(v > 0 and v < 1 and "%.2f%%" or "%.1f%%", v)
  end
  if key == "cpu" then
    return string.format(process and v < 10 and "%.2f%%" or "%.1f%%", v)
  end
  if key == "gpu" or key == "encode" or key == "decode" or key == "video" then
    return string.format(v > 0 and v < 1 and "%.1f%%" or "%.0f%%", v)
  end
  if key == "ram" or key == "vram" or key == "swap" then
    if v >= 1073741824 then
      return string.format("%.1f GiB", v / 1073741824)
    end
    return string.format("%.0f MiB", v / 1048576)
  end
  if v >= 1e9 then
    return string.format("%.1f GB/s", v / 1e9)
  end
  if v >= 1e6 then
    return string.format("%.1f MB/s", v / 1e6)
  end
  if v >= 1000 then
    return string.format("%.0f kB/s", v / 1000)
  end
  return string.format("%.0f B/s", v)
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
function widgets.button(title, active, callback, tip, glyph)
  return ui.button({
    text = title,
    key = glyph and "icon-" .. glyph or nil,
    glyph = glyph,
    controlSize = "sm",
    variant = active and "primary" or "ghost",
    tooltip = tip,
    onClick = callback,
  })
end
function widgets.meter(v, w, color)
  return ui.progress({
    width = w,
    height = 5,
    radius = 3,
    progress = math.clamp(v, 0, 1),
    fill = color,
    track = "on_surface/0.1",
  })
end
function widgets.warn(v, color)
  return v and v >= 90 and "error"
    or v and v >= 75 and (noctalia.isDarkMode() and "#ffb65c" or "#9c5700")
    or color
end
function widgets.pct(view, key, v)
  if not v then
    return 0
  end
  if key == "cpu" or key == "gpu" or key == "encode" or key == "decode" or key == "video" then
    return v
  end
  local total = view.usage[key .. "Total"]
  return total and total > 0 and 100 * v / total or 0
end
function widgets.swatch(id, ink)
  local key = widgets.parts(id)
  if key == "up" or key == "write" then
    return ui.row({ gap = 3 }, { widgets.box(5, 3, ink), widgets.box(5, 3, ink) })
  end
  return widgets.box(13, 3, ink)
end

function widgets.bytes(value)
  if not value or value < 0 then
    return "—"
  end
  for _, unit in ipairs({ "B", "KiB", "MiB", "GiB", "TiB" }) do
    if value < 1024 or unit == "TiB" then
      return string.format((value >= 100 or unit == "B") and "%.0f %s" or "%.1f %s", value, unit)
    end
    value /= 1024
  end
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

function widgets.parts(id)
  return id:match("^([^:]+)"), id:match(":(.+)$") or ""
end
function widgets.id(key, name)
  return name ~= "" and key .. ":" .. name or key
end
function widgets.color(key, base)
  if key == "latency" then
    return noctalia.isDarkMode() and "#6fd1f3" or "#176582"
  end
  if key:find("Pressure") then
    return noctalia.isDarkMode() and "#c4a0fc" or "#704393"
  end
  if key == "up" then
    return noctalia.isDarkMode() and "#78c4ff" or "#255d96"
  end
  if key == "down" then
    return noctalia.isDarkMode() and "#9ece6a" or "#47722e"
  end
  return base
end
return widgets
