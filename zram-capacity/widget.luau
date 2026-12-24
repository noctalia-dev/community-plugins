--!nonstrict
local memory = require("./memory.luau")
local tr = noctalia.tr
local gib = 1024 ^ 3
local gaugeLength, gaugeThickness = 12, 4
local gaugeTrack = "on_surface/0.3"
local busy = false
local activity, critical

local function number(bytes)
  return bytes and string.format("%.1f", bytes / gib) or "—"
end

local function withUnit(bytes)
  return tr("format.gib", { value = number(bytes) })
end

local function usageTint(percent)
  if critical <= 0 or percent <= activity then return nil end
  if percent >= critical then return "error" end

  local base = noctalia.getColor("on_surface")
  local highlight = noctalia.getColor("error")
  local amount = 0.25 + 0.75 * (percent - activity) / (critical - activity)
  local function channel(index)
    local from = tonumber(base:sub(index, index + 1), 16)
    local to = tonumber(highlight:sub(index, index + 1), 16)
    return math.floor(from + (to - from) * amount + 0.5)
  end
  return string.format("#%02x%02x%02x", channel(2), channel(4), channel(6))
end

local function renderBar(data)
  local fraction = math.max(0, math.min(1, data and data.usageFraction or 0))
  local tint = usageTint(fraction * 100)
  local fill = tint or "on_surface"
  local radius = gaugeThickness / 2
  local vertical = barWidget.isVertical()
  local layout = vertical and ui.column or ui.row
  local gauge
  if vertical then
    gauge = ui.progress({
      width = gaugeLength, height = gaugeThickness, radius = radius,
      progress = fraction, fill = fill, track = gaugeTrack,
    })
  else
    gauge = ui.column({
      width = gaugeThickness, height = gaugeLength, radius = radius,
      fill = gaugeTrack, align = "center", justify = "end",
    }, fraction > 0 and {
      ui.box({ width = gaugeThickness, height = gaugeLength * fraction, radius = radius, fill = fill }),
    } or {})
  end

  local used = data and data.effectiveUsed
  barWidget.render(layout({ gap = 4, align = "center" }, {
    ui.glyph({ name = "memory", color = tint }),
    gauge,
    ui.label({ text = used and (vertical and number(used) or withUnit(used)) or "—", color = tint }),
  }))
end

local function render(data)
  renderBar(data)
  if not data then
    barWidget.setTooltip(tr("status.memory_unavailable"))
    return
  end

  local rows = {
    { tr("metrics.physical"), tr("format.used_total", {
      used = number(data.physical.used),
      total = number(data.physical.total),
    }) },
  }
  if data.resident then
    rows[#rows + 1] = { tr("metrics.zram_ram"), withUnit(data.resident) }
    rows[#rows + 1] = { tr("metrics.saved"), withUnit(data.saved) }
  end
  if data.ratio then
    rows[#rows + 1] = { tr("metrics.ratio"), string.format("%.2f×", data.ratio) }
  end
  if data.projected then
    rows[#rows + 1] = { tr("metrics.estimated_capacity"), withUnit(data.projected) }
    rows[#rows + 1] = { tr("metrics.effective_usage"), string.format("%.0f%%", data.usageFraction * 100) }
  else
    rows[#rows + 1] = { tr("metrics.estimated_capacity"), tr("status." .. data.status) }
  end
  barWidget.setTooltip(rows)
end

local function read(path, callback)
  if not noctalia.readFileAsync(path, callback) then callback(nil) end
end

local function finish(data)
  busy = false
  render(data)
end

local function sampleDevices(ram, devices, index)
  local device = devices and devices[index]
  if not device then
    finish(memory.summarize(ram, devices))
    return
  end
  read("/sys/block/" .. device.name .. "/mm_stat", function(contents)
    device.stats = memory.parseZram(contents)
    if device.stats then
      sampleDevices(ram, devices, index + 1)
    else
      finish(memory.summarize(ram, nil))
    end
  end)
end

function update()
  if busy then return end
  busy = true
  read("/proc/meminfo", function(contents)
    local ram = memory.parseMeminfo(contents)
    if not ram then
      finish(nil)
      return
    end
    read("/proc/swaps", function(swaps)
      sampleDevices(ram, memory.parseSwaps(swaps), 1)
    end)
  end)
end

function onConfigChanged()
  critical = noctalia.getSetting("system.monitor.ram_pct_critical_threshold")
  activity = math.max(0, math.min(critical, noctalia.getSetting("system.monitor.ram_pct_activity_threshold")))
  noctalia.setUpdateInterval(noctalia.getConfig("refresh_seconds") * 1000)
  update()
end

onConfigChanged()
