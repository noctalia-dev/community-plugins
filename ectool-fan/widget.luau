--!nonstrict

local SNAPSHOT = "fan.snapshot"
local PANEL_ID = "samxu29/ectool-fan:panel"

local snap = noctalia.state.get(SNAPSHOT) or { rpm = 0, temp = 0, available = false, mode = "auto", duty = 100 }
local isVertical = false

-- Cool (low fan speed / at the cooldown target) to hot (full speed / far above it).
local COOL = { 0x89, 0xb4, 0xfa }
local HOT = { 0xf3, 0x8b, 0xa8 }

local function gradient(t)
  t = math.clamp(t, 0, 1)
  local c = {}
  for i = 1, 3 do
    c[i] = math.floor(COOL[i] + (HOT[i] - COOL[i]) * t + 0.5)
  end
  return string.format("#%02x%02x%02x", c[1], c[2], c[3])
end

-- How far along the cool-to-hot scale the fan is, 0..1:
--   max       always hot
--   cooldown  current temperature between the start temperature (hot) and the target (cool)
--   manual    the fixed duty
--   auto      RPM against the fan's RPM at 100% duty (the EC does not report its duty)
local function heat()
  local mode = snap.mode
  if mode == "max" then
    return 1
  elseif mode == "cooldown" then
    local target, start, temp = snap.target or 60, snap.startTemp or 0, snap.temp or 0
    if start <= target then
      return (temp > target) and 1 or 0
    end
    return (temp - target) / (start - target)
  elseif mode == "manual" then
    return (snap.duty or 0) / 100
  end
  local maxRpm = snap.maxRpm or 0
  return (maxRpm > 0) and ((snap.rpm or 0) / maxRpm) or 0
end

local function accent()
  if noctalia.getConfig("colorize_by_status") == false or (snap.mode == "auto" and not snap.available) then
    return "on_surface"
  end
  return gradient(heat())
end

local function modeText()
  if snap.mode == "manual" then
    return noctalia.tr("mode.manual", { duty = snap.duty or 0 })
  elseif snap.mode == "cooldown" then
    return noctalia.tr("mode.cooldown", { target = snap.target or 60 })
  end
  return noctalia.tr("mode." .. (snap.mode or "auto"))
end

local function rpmText()
  return snap.available and ((snap.rpm or 0) .. " RPM") or "—"
end

local function render()
  local color = accent()
  local children = { ui.glyph({ name = "car-fan", color = color }) }
  if not isVertical then
    table.insert(children, ui.label({ text = rpmText(), fontWeight = "bold", color = color }))
  end
  local container = isVertical and ui.column or ui.row
  barWidget.render(container({ gap = 6, align = "center" }, children))
  barWidget.setTooltip({
    { key = noctalia.tr("tooltip.speed"), value = rpmText() },
    { key = noctalia.tr("tooltip.mode"), value = modeText() },
    { key = noctalia.tr("tooltip.temperature"), value = (snap.temp or 0) .. " °C" },
  })
end

noctalia.state.watch(SNAPSHOT, function(value)
  if type(value) == "table" then
    snap = value
    render()
  end
end)

function update()
  isVertical = barWidget.isVertical()
  render()
end

function onConfigChanged()
  render()
end

function onClick()
  if noctalia.getConfig("allow_popup") ~= false then
    noctalia.togglePanel(PANEL_ID)
  end
end

noctalia.setUpdateInterval(30000)
render()
