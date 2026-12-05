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

-- A vertical bar is only as wide as its thickness, so the RPM shrinks to "2.5k".
local function compactRpmText()
  if not snap.available then
    return "—"
  end
  local rpm = snap.rpm or 0
  if rpm < 1000 then
    return tostring(rpm)
  end
  return string.format("%.1fk", rpm / 1000)
end

local lastSignature = nil

-- Rebuilds only when something visible changed: the service publishes every poll,
-- but RPM, colour and tooltip often stay the same between polls.
local function render(force)
  local color = accent()
  local showRpm = noctalia.getConfig("show_rpm") ~= false
  local text = (not showRpm and "") or (isVertical and compactRpmText()) or rpmText()
  local rows = {
    { key = noctalia.tr("tooltip.speed"), value = rpmText() },
    { key = noctalia.tr("tooltip.mode"), value = modeText() },
    { key = noctalia.tr("tooltip.temperature"), value = snap.tempOk and ((snap.temp or 0) .. " °C") or "—" },
  }
  local signature = table.concat({
    tostring(isVertical), color, text, rows[1].value, rows[2].value, rows[3].value,
  }, "|")
  if not force and signature == lastSignature then
    return
  end
  lastSignature = signature

  -- No fixed sizes: the bar sets the cross-axis, the content sets the length.
  if not showRpm then
    barWidget.render(ui.glyph({ name = "car-fan", color = color }))
  elseif isVertical then
    barWidget.render(ui.column({ gap = 2, align = "center" }, {
      ui.glyph({ name = "car-fan", color = color }),
      ui.label({ text = text, fontSize = 10, fontWeight = "bold", color = color }),
    }))
  else
    barWidget.render(ui.row({ gap = 6, align = "center" }, {
      ui.glyph({ name = "car-fan", color = color }),
      ui.label({ text = text, fontWeight = "bold", color = color }),
    }))
  end
  barWidget.setTooltip(rows)
end

noctalia.state.watch(SNAPSHOT, function(value)
  if type(value) == "table" then
    snap = value
    render()
  end
end)

-- The tick only notices the bar changing orientation; snapshots render from the watcher.
function update()
  local vertical = barWidget.isVertical()
  if vertical ~= isVertical then
    isVertical = vertical
    render()
  end
end

function onConfigChanged()
  render(true)
end

function onClick()
  if noctalia.getConfig("allow_popup") ~= false then
    noctalia.togglePanel(PANEL_ID)
  end
end

noctalia.setUpdateInterval(1000)
isVertical = barWidget.isVertical()
render(true)
