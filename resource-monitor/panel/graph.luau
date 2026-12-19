--!nonstrict
local widgets = require("./widgets.luau")
local nav = require("./navigation.luau")
local status = require("./status.luau")
local tr = noctalia.tr
local text, dim, number = widgets.text, widgets.dim, widgets.number
local frame = require("./plot/frame.luau")
local legend = require("./legend.luau")
local stream = require("./plot/stream.luau")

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
    ui.column({ gap = 1 }, { legend(view), text(stats, 11, dim, "medium", 260) }),
    ui.row({ gap = 7, align = "center" }, controls)
  )
end

local function history(view, key, color)
  local height = view.plotSize[2]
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

  local notice = nav.noticeUntil > noctalia.nowMs() and tr("no-samples")
  local empty = not view.hasData and tr(key == "latency" and "latency-idle" or "status.no-data")
  return frame(nav.plot, nav.pointer.cursor, header(view), function(width, height, overlay)
    return stream.surface(nav.root, width, height, overlay)
  end, notice, empty)
end
return history
