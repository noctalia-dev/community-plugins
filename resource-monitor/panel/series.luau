--!nonstrict
local widgets = require("./widgets.luau")
local status = require("./status.luau")
local tr = noctalia.tr
local series = {}
function series.name(view, id)
  local key, drive = widgets.parts(id)
  local label = status.label("tab", key)
  if drive ~= "" and key ~= "down" and key ~= "up" then
    label ..= " · " .. widgets.driveName(view, drive)
  end
  return label
end

local function shortName(view, id)
  local metric, drive = widgets.parts(id)
  if drive ~= "" and (metric == "read" or metric == "write") then
    return tr(metric == "read" and "short-read" or "short-write")
      .. " · "
      .. widgets.driveName(view, drive)
  end
  return series.name(view, id)
end

local function units(key, scale)
  local memory = key == "ram" or key == "swap" or key == "vram"
  local rate = key == "read" or key == "write" or key == "down" or key == "up"
  local unit, div = "%", 1
  if memory then
    unit, div = "MiB", 1048576
    if scale >= 1073741824 then
      unit, div = "GiB", 1073741824
    end
  elseif rate then
    unit = "B/s"
    for _, prefix in ipairs({ "k", "M", "G", "T" }) do
      if scale >= div * 1000 then
        div *= 1000
        unit = prefix .. "B/s"
      end
    end
  elseif key == "latency" then
    unit = "ms"
  end

  return unit, div
end

-- Keep the compact wire arrays shared. Each point contains a timestamp,
-- a peak and a mean, with negative values for missing samples.
function series.model(view)
  local traces = {}
  for i, line in ipairs(view.traces) do
    traces[i] =
      { id = line.id, label = shortName(view, line.id), color = line.color, points = line.points }
  end
  local unit, div = units(view.metric, view.scale)
  local metric = view.metric
  return {
    traces = traces,
    ranges = view.ranges,
    breaks = view.breaks,
    interval = view.interval,
    start = view.start,
    ["end"] = view["end"],
    latest = view.latest,
    plotSize = view.plotSize,
    pinned = view.pinned,
    time = view.time,
    clipped = view.clipped,
    ticks = view.ticks,
    scale = view.scale,
    knee = view.knee,
    unit = unit,
    divisor = div,
    valueIndex = view.display == "avg" and 3 or 2,
    lowIndex = view.display == "both" and 3 or nil,
    lowLabel = tr("avg"),
    highLabel = tr("peak"),
    caption = view.grouped and tr(view.display) or "",
    format = function(value)
      return widgets.number(metric, value)
    end,
  }
end
return series
