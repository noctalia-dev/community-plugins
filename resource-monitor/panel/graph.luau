--!nonstrict
local widgets = require("./widgets.luau")
local nav = require("./navigation.luau")
local status = require("./status.luau")
local tr = noctalia.tr
local text, dim, number = widgets.text, widgets.dim, widgets.number
local pointer = require("./pointer.luau")
local legend = require("./legend.luau")
local overlay = require("./tooltip.luau")

local function choices(view, kind, options)
  local controls = {}
  for _, value in ipairs(options) do
    local selected = view[kind] == value
    table.insert(
      controls,
      ui.row({
        paddingH = 7,
        height = 22,
        align = "center",
        radius = 6,
        fill = selected and "primary/0.22" or "on_surface/0",
        tooltip = tr(value == "peak" and "display-peak-tip" or value .. "-tip"),
        onClick = function()
          nav.option(kind, value)
        end,
      }, {
        text(tr(value), 11, selected and "primary" or dim, selected and "bold" or "normal"),
      })
    )
  end
  return ui.row({ padding = 2, radius = 8, fill = "on_surface/0.05" }, controls)
end

local function header(view)
  local controls = {}
  if view.averagesOnly then
    table.insert(controls, text(tr("coarse"), 11, dim))
  elseif view.grouped then
    table.insert(controls, choices(view, "display", { "avg", "peak", "both" }))
  end
  table.insert(controls, choices(view, "axis", { "auto", "fixed", "log" }))
  if view.peak then
    table.insert(
      controls,
      ui.row({
        gap = 4,
        radius = 7,
        paddingH = 7,
        height = 26,
        align = "center",
        fill = "on_surface/0.07",
        tooltip = tr("peak-tip") .. " " .. number(view.metric, view.peak),
        onClick = nav.peak,
      }, {
        ui.glyph({ name = "pin", size = 13, color = widgets.pinColor }),
        text(tr("pin-peak"), 11, widgets.pinColor, "bold"),
      })
    )
  end
  local key = view.focus or view.metric
  local id = view.app ~= "" and ("app:" .. key) or key
  local stats = tr("avg") .. " " .. number(view.metric, view.means[id])
  if view.peak then
    stats ..= "    " .. tr("peak") .. " " .. number(view.metric, view.peak)
  end
  return widgets.between(
    ui.column({ gap = 1 }, { legend.build(view), text(stats, 11, dim, "medium", 260) }),
    ui.row({ gap = 7, align = "center" }, controls)
  )
end

local function axisLabels(view, key)
  local labels = {}
  local memory = key == "ram" or key == "swap" or key == "vram"
  local rate = key == "read" or key == "write" or key == "down" or key == "up"
  local unit, div = "%", 1
  if memory then
    unit, div = "MiB", 1048576
    if view.scale >= 1073741824 then
      unit, div = "GiB", 1073741824
    end
  elseif rate then
    unit = "B/s"
    for _, prefix in ipairs({ "k", "M", "G", "T" }) do
      if view.scale >= div * 1000 then
        div *= 1000
        unit = prefix .. "B/s"
      end
    end
  elseif key == "latency" then
    unit = "ms"
  end
  for i = #view.ticks, 1, -1 do
    local val = view.ticks[i] / div
    local decimals = val >= 100 and 0 or val >= 10 and 1 or val >= 1 and 2 or 3
    if view.axis == "log" and val >= 1 then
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

local function history(view, key, color)
  local width, height = table.unpack(view.plotSize)
  if status.missingGraphics(view, key) then
    return ui.column({
      height = height + 28,
      align = "center",
      justify = "center",
      gap = 12,
      radius = 12,
      fill = "on_surface/0.045",
    }, {
      ui.glyph({ name = "device-gamepad-2", size = 27, color = color }),
      text(status.gpuReason(view, key), 14, dim),
    })
  end
  local chart = ui.pixelStream({
    key = "chart",
    path = nav.root .. "/plot",
    width = width,
    height = height,
    radius = 6,
    fit = "stretch",
  })
  -- Noctalia hit-tests the topmost child, including plain labels. Keep a
  -- transparent pointer surface above both the chart and its moving tooltip.
  local input = ui.pixelStream({
    key = "chart-input",
    path = nav.root .. "/input",
    width = width,
    height = height,
    translateY = -height,
    fit = "stretch",
    onPointerMove = "plotMove",
    onPointerDown = "plotDown",
    onPointerUp = "plotUp",
    onPointerCancel = "plotCancel",
  })
  local plot = ui.column(
    { width = width, height = height },
    { ui.column({ width = width, height = height }, { chart, overlay(view) }), input }
  )
  if not view.hasData then
    plot = ui.row(
      { width = width, height = height, align = "center", justify = "center" },
      { text(tr(key == "latency" and "latency-idle" or "status.no-data"), 13, dim) }
    )
  end
  local footer = timeline(view)
  local hint
  if pointer.cursor.anchor then
    hint = tr("zoom")
      .. "  "
      .. widgets.duration(
        math.abs(pointer.cursor.x - pointer.cursor.anchor) * (view["end"] - view.start)
      )
  elseif nav.noticeUntil > noctalia.nowMs() then
    hint = tr("no-samples")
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
    header(view),
    ui.row({ gap = 10, align = "center" }, { axisLabels(view, key), plot }),
    ui.row({ gap = 10 }, { widgets.box(76, 1, "on_surface/0"), footer }),
  })
end
return history
