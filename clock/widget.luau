--!nonstrict
-- Bar widget: live clock plus alarm and timer indicators.

local Time = require("./lib/time.luau")

local PLUGIN_ID = "faminec/clock"
local PANEL_ID = PLUGIN_ID .. ":panel"
local RINGING_PANEL_ID = PLUGIN_ID .. ":ringing"

local STATE = {
  alarms = "clock.alarms",
  timer = "clock.timer",
  ringing = "clock.ringing",
  nextAlarm = "clock.nextAlarm",
  config = "clock.config",
  requestedTab = "clock.requestedTab",
  lastTab = "clock.lastTab",
}

-- The bar orientation is read once at script load: isVertical() is only valid in the
-- entry render context and reports false inside state.watch callbacks, so re-reading it
-- per render would flip the widget between column and row and make the whole bar jitter.
local isVertical = barWidget.isVertical()

local alarms = {}
local timer = { state = "idle" }
local ringing = nil
local nextAlarm = nil
local config = {}

local function trim(text)
  return (tostring(text or ""):gsub("^%s+", ""):gsub("%s+$", ""))
end

local function readOptions()
  local mode = noctalia.getConfig("format")
  if mode ~= "12h" and mode ~= "24h" then
    mode = "system"
  end
  return {
    mode = mode,
    seconds = noctalia.getConfig("show_seconds") == true,
    showAlarm = noctalia.getConfig("show_alarm") ~= false,
    showTimer = noctalia.getConfig("show_timer") ~= false,
  }
end

local function clockPattern(options)
  local seconds = options.seconds
  if options.mode == "12h" then
    return seconds and "%I:%M:%S %p" or "%I:%M %p"
  end
  if options.mode == "24h" then
    return seconds and "%H:%M:%S" or "%H:%M"
  end
  if seconds then
    return config.is12h and "%I:%M:%S %p" or "%H:%M:%S"
  end
  return noctalia.timeFormat() or "%H:%M"
end

local function alarmText(alarm)
  local text, suffix = Time.formatClock(alarm.hour, alarm.minute, config.is12h)
  if suffix then
    return text .. " " .. suffix
  end
  return text
end

local function tooltipText(options)
  local pattern = clockPattern(options)
  local timeText = noctalia.formatTime(pattern)
  local lines = { timeText }
  if ringing then
    if ringing.kind == "alarm" then
      local label = ringing.label and ringing.label ~= "" and ringing.label or noctalia.tr("alarms.default_label")
      lines[#lines + 1] = noctalia.tr("widget.ringing_alarm", { label = label })
    else
      lines[#lines + 1] = noctalia.tr("widget.ringing_timer")
    end
  elseif nextAlarm then
    local remaining = math.max(0, nextAlarm.atMs - noctalia.nowMs())
    local label = nextAlarm.label and nextAlarm.label ~= "" and nextAlarm.label or noctalia.tr("alarms.default_label")
    lines[#lines + 1] = noctalia.tr("widget.next_alarm", {
      time = alarmText(nextAlarm),
      remaining = Time.formatCompact(remaining),
      label = label,
    })
  end
  if timer.state == "running" then
    local remaining = math.max(0, (timer.endAtMs or 0) - noctalia.nowMs())
    if (timer.count or 0) > 1 then
      lines[#lines + 1] = noctalia.tr("widget.timers_running", {
        count = timer.count,
        time = Time.formatDuration(remaining),
      })
    else
      lines[#lines + 1] = noctalia.tr("widget.timer_running", { time = Time.formatDuration(remaining) })
    end
  end
  return table.concat(lines, "\n")
end

local function renderVertical(options)
  local glyph = "clock"
  local color = "on_surface"
  if ringing then
    glyph = "bell"
    color = "error"
  elseif timer.state == "running" then
    glyph = "hourglass"
    color = "primary"
  elseif nextAlarm and options.showAlarm then
    glyph = "alarm"
    color = "primary"
  end
  barWidget.render(ui.column({
    align = "center",
    justify = "center",
    tooltip = tooltipText(options),
  }, {
    ui.glyph({ name = glyph, size = 16, color = color }),
  }))
end

local function renderHorizontal(options)
  local pattern = clockPattern(options)
  local timeText = noctalia.formatTime(pattern)
  local children = {}

  if ringing then
    children[#children + 1] = ui.glyph({ name = "bell", size = 13, color = "error" })
  elseif nextAlarm and options.showAlarm then
    children[#children + 1] = ui.glyph({ name = "alarm", size = 12, color = "on_surface_variant" })
  end

  children[#children + 1] = ui.label({
    text = timeText,
    fontSize = 13,
    fontWeight = "medium",
    color = ringing and "error" or "on_surface",
  })

  if timer.state == "running" and options.showTimer then
    local remaining = math.max(0, (timer.endAtMs or 0) - noctalia.nowMs())
    children[#children + 1] = ui.glyph({ name = "hourglass", size = 11, color = "primary" })
    children[#children + 1] = ui.label({
      text = (timer.count or 0) > 1 and (tostring(timer.count) .. "× " .. Time.formatCompact(remaining)) or Time.formatCompact(remaining),
      fontSize = 11,
      color = "primary",
    })
  end

  barWidget.render(ui.row({
    gap = 6,
    align = "center",
    tooltip = tooltipText(options),
  }, children))
end

local function render()
  local options = readOptions()
  -- Inside state.watch callbacks isVertical() reports false, so the cached value wins
  -- unless the live context explicitly says the bar is horizontal.
  if isVertical or barWidget.isVertical() then
    renderVertical(options)
  else
    renderHorizontal(options)
  end
end

local function refresh()
  alarms = noctalia.state.get(STATE.alarms) or {}
  timer = noctalia.state.get(STATE.timer) or { state = "idle" }
  ringing = noctalia.state.get(STATE.ringing)
  nextAlarm = noctalia.state.get(STATE.nextAlarm)
  config = noctalia.state.get(STATE.config) or {}
  render()
end

function update()
  render()
end

function onClick()
  if ringing then
    noctalia.togglePanel(RINGING_PANEL_ID)
    return
  end
  local tab = noctalia.state.get(STATE.lastTab) or "alarm"
  noctalia.state.set(STATE.requestedTab, tab)
  noctalia.togglePanel(PANEL_ID)
end

function onRightClick()
  if ringing then
    noctalia.togglePanel(RINGING_PANEL_ID)
    return
  end
  noctalia.state.set(STATE.requestedTab, "timer")
  noctalia.togglePanel(PANEL_ID)
end

function onIpc(event, payload)
  local name = tostring(event or ""):lower()
  if name == "open" then
    onClick()
  elseif name == "timer" then
    noctalia.state.set(STATE.requestedTab, "timer")
    noctalia.togglePanel(PANEL_ID)
  end
end

config = noctalia.state.get(STATE.config) or {}
timer = noctalia.state.get(STATE.timer) or { state = "idle" }
ringing = noctalia.state.get(STATE.ringing)
nextAlarm = noctalia.state.get(STATE.nextAlarm)
alarms = noctalia.state.get(STATE.alarms) or {}

noctalia.state.watch(STATE.alarms, function(value)
  alarms = value or {}
  render()
end)
noctalia.state.watch(STATE.timer, function(value)
  timer = value or { state = "idle" }
  render()
end)
noctalia.state.watch(STATE.ringing, function(value)
  ringing = value
  render()
end)
noctalia.state.watch(STATE.nextAlarm, function(value)
  nextAlarm = value
  render()
end)
noctalia.state.watch(STATE.config, function(value)
  config = value or {}
  render()
end)

render()
