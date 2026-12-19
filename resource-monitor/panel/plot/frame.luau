--!nonstrict
local widgets = require("./widgets.luau")
local overlay = require("./tooltip.luau")
local text, dim = widgets.text, widgets.dim
local tr = noctalia.tr
local function axisLabels(view)
  local labels = {}
  local unit, div = view.unit, view.divisor
  for i = #view.ticks, 1, -1 do
    local val = view.ticks[i] / div
    local decimals = val >= 100 and 0 or val >= 10 and 1 or val >= 1 and 2 or 3
    if view.knee > 0 and val >= 1 then
      decimals = math.min(1, decimals)
    end
    local s = string.format("%." .. decimals .. "f", val)
    if decimals > 0 then
      s = s:gsub("0+$", ""):gsub("%.$", "")
    end
    if val > 0 and s == "0" then
      s = string.format("%.2g", val)
    end
    if i == #view.ticks then
      s ..= (unit == "%" and "" or " ") .. unit
    end
    table.insert(labels, widgets.cell(76, text(s, 10, dim), "end"))
  end
  return ui.column({ height = view.plotSize[2] + 12, justify = "space_between" }, labels)
end

local function timeline(view)
  local nodes = {}
  local span = view["end"] - view.start
  for i = 0, 4 do
    local stamp = view.start + span * i / 4
    local label =
      noctalia.formatTime(span < 3600 and "{:%H:%M:%S}" or "{:%H:%M}", math.floor(stamp))
    if i == 0 then
      label = noctalia.formatTime("{:%H:%M:%S %Z}", math.floor(stamp))
    elseif i == 4 then
      label = view.pinned and widgets.timeLabel(view, stamp) or tr("now")
    elseif span < 12 then
      label = ""
    end
    table.insert(
      nodes,
      widgets.cell(
        view.plotSize[1] / ((i == 0 or i == 4) and 8 or 4),
        text(label, 10, dim),
        i == 0 and "start" or i == 4 and "end" or "center"
      )
    )
  end
  return ui.row(
    { width = view.plotSize[1], onHover = "outsidePlot", tooltip = tr("inspect") },
    nodes
  )
end

return function(view, cursor, header, surface, notice, empty)
  local width, height = table.unpack(view.plotSize)
  local plot
  if empty then
    plot = ui.row(
      { width = width, height = height, align = "center", justify = "center" },
      { text(empty, 13, dim) }
    )
  else
    plot = surface(width, height, overlay(view, cursor))
  end
  local footer = timeline(view)
  local hint
  if cursor.anchor then
    hint = tr("zoom")
      .. "  "
      .. widgets.duration(math.abs(cursor.x - cursor.anchor) * (view["end"] - view.start))
  elseif notice then
    hint = notice
  elseif view.clipped then
    hint = tr("clipped")
  elseif view.pinned then
    hint = tr("pin") .. "  " .. widgets.timeLabel(view, view.time)
  elseif view.start == view["end"] then
    hint = tr("first-point")
  end
  if hint then
    footer = ui.row({ width = width, justify = "space_between" }, {
      text(widgets.timeLabel(view, view.start), 10, dim),
      text(hint, 11, widgets.pinColor, "bold"),
      text(view.pinned and widgets.timeLabel(view, view["end"]) or tr("now"), 10, dim),
    })
  end
  return ui.column({
    paddingH = 12,
    onHover = "outsidePlot",
    paddingV = 6,
    radius = 12,
    align = "stretch",
    gap = 2,
    fill = "on_surface/0.045",
  }, {
    header,
    ui.row({ gap = 10, align = "center" }, { axisLabels(view), plot }),
    ui.row({ gap = 10 }, { widgets.box(76, 1, "on_surface/0"), footer }),
  })
end
