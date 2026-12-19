--!nonstrict
local widgets = require("./widgets.luau")
local tr = noctalia.tr
local text, dim = widgets.text, widgets.dim
local pointer = require("./pointer.luau")
local function overlay(view, cursor)
  local width, height = table.unpack(view.plotSize)
  local hit = cursor.hit
  local contents = {}
  local x, y, w, h
  if hit then
    local bounds = view.ranges[hit.index]
    local label = noctalia.formatTime("{:%H:%M:%S %Z}", math.floor(hit.stamp))
    if bounds[2] > bounds[1] then
      label = noctalia.formatTime("{:%H:%M:%S}", math.floor(bounds[1]))
        .. " – "
        .. noctalia.formatTime("{:%H:%M:%S %Z}", math.floor(bounds[2]))
    end
    local both = view.lowIndex ~= nil
    local n = math.min(#view.traces > 8 and 7 or 8, #view.traces)
    w = both and 247 or 210
    h = 30 + n * 15 + (n < #view.traces and 15 or 0)
    x = hit.x * width
    x = x + w + 14 <= width and x + 12 or math.max(1, x - w - 12)
    y = math.clamp(cursor.y * height - h / 2, 1, math.max(1, height - h - 1))
    local function tooltipRow(a, b)
      return ui.row({ align = "center", height = 14, justify = "space_between" }, { a, b })
    end
    local function values(p)
      local ink = "on_surface"
      local value = view.format(p[view.valueIndex])
      if both then
        return ui.row({ gap = 3 }, {
          widgets.cell(68, text(view.format(p[view.lowIndex]), 11, ink), "end"),
          widgets.cell(68, text(value, 11, ink, "bold"), "end"),
        })
      end
      return text(value, 11, ink, "bold")
    end
    table.insert(
      contents,
      tooltipRow(text(label, 10, dim, "bold"), both and ui.row({ gap = 3 }, {
        widgets.cell(38, text(view.lowLabel, 10, dim), "end"),
        widgets.cell(68, text(view.highLabel, 10, dim), "end"),
      }) or text(view.caption, 10, dim))
    )
    local function row(line)
      local p = line.points[hit.index]
      local label = line.label
      table.insert(
        contents,
        tooltipRow(text(label, 11, line.color, "bold", both and 88 or 112), values(p))
      )
    end
    local selected = table.find(view.traces, hit.line)
    for i = 1, n do
      row(i == n and selected > n and hit.line or view.traces[i])
    end
    if n < #view.traces then
      table.insert(
        contents,
        text(tr("more-lines", { count = tostring(#view.traces - n) }), 10, dim)
      )
    end
  elseif cursor.mode == "idle" then
    local high, stamp, ink = 0, nil, nil
    for _, line in ipairs(view.traces) do
      for _, p in ipairs(line.points) do
        local value = p[view.valueIndex]
        if value > high then
          high, stamp, ink = value, p[1], line.color
        end
      end
    end
    if not stamp then
      return nil
    end
    x = pointer.x(view, stamp) * width
    w, h = 88, 22
    x = x + w + 10 < width and x + 9 or x - w - 9
    y = math.clamp(height * (1 - pointer.fraction(view, high)) - h / 2, 2, height - h - 2)
    local label = view.format(high)
    table.insert(contents, text(label, 11, ink, "bold"))
  else
    return nil
  end
  return ui.column({
    translateX = x,
    translateY = y - height,
    width = w,
    height = h,
    gap = 1,
    paddingH = 8,
    paddingV = hit and 6 or 3,
    radius = 7,
    align = hit and "stretch" or "center",
    justify = "center",
    fill = "surface",
    border = "on_surface/0.16",
    borderWidth = 1,
  }, contents)
end

return overlay
