--!nonstrict

local SNAPSHOT = "battery.snapshot"
local COMMAND = "battery.command"
-- Same gap the service keeps when it lowers the start threshold.
local START_GAP = 5

local snap = noctalia.state.get(SNAPSHOT) or {
  percent = 0,
  status = "Unknown",
  watt = 0,
  eta = "",
  profile = "balanced",
  threshold = 80,
  hasThreshold = false,
  startThreshold = nil,
  hasProfile = false,
  fullChargeActive = false,
  restoreLimit = nil,
}

-- Live slider value while dragging; committed to the service on drag end.
local thresholdDraft = nil
local reqId = 0

local STATUS_KEY = {
  Charging = "status.charging",
  Discharging = "status.discharging",
  Full = "status.full",
  ["Not charging"] = "status.not_charging",
  Unknown = "status.unknown",
}

local function dispatch(action, value)
  reqId += 1
  noctalia.state.set(COMMAND, {
    action = action,
    value = value,
    requestId = tostring(os.time()) .. "-" .. tostring(reqId),
  })
end

local function batteryGlyph()
  local s = snap.status
  if s == "Charging" then
    return "battery-charging"
  elseif s == "Full" then
    return "battery-charging-2"
  end
  local p = snap.percent or 0
  if p >= 86 then
    return "battery-4"
  elseif p >= 56 then
    return "battery-3"
  elseif p >= 31 then
    return "battery-2"
  elseif p >= 11 then
    return "battery-1"
  end
  return "battery"
end

local function subLine()
  if snap.status == "Charging" and snap.eta ~= "" then
    return noctalia.tr("panel.time_to_full", { time = snap.eta })
  elseif snap.status == "Discharging" and snap.eta ~= "" then
    return noctalia.tr("panel.remaining", { time = snap.eta })
  end
  return string.format("%.1f W", snap.watt or 0)
end

local function profileButton(profile, glyph, handler)
  return ui.button({
    glyph = glyph,
    variant = (snap.profile == profile) and "primary" or "ghost",
    onClick = handler,
  })
end

-- Start threshold that applies with the given end threshold: the service lowers
-- the start when the end goes below it.
local function startFor(threshold)
  local start = snap.startThreshold
  if start and threshold < start then
    return math.max(0, threshold - START_GAP)
  end
  return start
end

-- Same look as the cards of Noctalia's control center.
local CARD_FILL = "surface_container"
local CARD_BORDER = "outline_variant"
local CARD_RADIUS = 12
local CARD_PADDING = 10

local function sectionTitle(key)
  return ui.label({ text = noctalia.tr(key), fontSize = 14, fontWeight = "bold", flexGrow = 1 })
end

local function sectionCard(children)
  return ui.column({
    gap = 6,
    padding = CARD_PADDING,
    fill = CARD_FILL,
    border = CARD_BORDER,
    borderWidth = 1,
    radius = CARD_RADIUS,
  }, children)
end

local function render()
  local status = STATUS_KEY[snap.status] or "status.unknown"
  -- During a full charge the real limit is 100%: show the user's own value, which comes back afterwards.
  local threshold = thresholdDraft or (snap.fullChargeActive and snap.restoreLimit) or snap.threshold or 80

  local sections = {
    ui.row({
      gap = 10,
      align = "center",
      padding = CARD_PADDING,
      fill = CARD_FILL,
      border = CARD_BORDER,
      borderWidth = 1,
      radius = CARD_RADIUS,
    }, {
      ui.column({ align = "center", gap = 2 }, {
        ui.glyph({ name = batteryGlyph(), size = 22, color = "primary" }),
        ui.label({ text = (snap.percent or 0) .. "%", fontWeight = "bold" }),
      }),
      ui.separator({ orientation = "vertical" }),
      ui.column({ gap = 2, flexGrow = 1 }, {
        ui.label({ text = noctalia.tr(status), fontWeight = "bold" }),
        ui.label({ text = subLine(), fontSize = 12, color = "on_surface_variant" }),
      }),
    }),
  }

  if snap.hasProfile then
    table.insert(sections, sectionCard({
      sectionTitle("panel.power_profile"),
      ui.row({ gap = 8, justify = "center" }, {
        profileButton("power-saver", "leaf", "onProfilePowerSaver"),
        profileButton("balanced", "scale", "onProfileBalanced"),
        profileButton("performance", "gauge", "onProfilePerformance"),
      }),
    }))
  end

  if snap.hasThreshold then
    local header = { sectionTitle("panel.charge_threshold") }
    if snap.fullChargeActive then
      table.insert(header, ui.label({
        text = noctalia.tr("panel.charge_threshold_paused"),
        fontSize = 11,
        color = "primary",
      }))
      table.insert(header, ui.button({
        glyph = "close",
        width = 22,
        height = 22,
        glyphSize = 12,
        variant = "ghost",
        controlSize = "sm",
        tooltip = noctalia.tr("panel.full_charge_cancel", { limit = tostring(snap.restoreLimit) }),
        onClick = "onCancelFullCharge",
      }))
    end
    local rows = {
      ui.row({ gap = 4, align = "center" }, header),
      ui.row({ gap = 10, align = "center" }, {
        ui.glyph({ name = "shield-heart", color = "on_surface_variant" }),
        ui.slider({
          min = 50,
          max = 100,
          step = 5,
          value = math.max(50, math.min(100, threshold)),
          flexGrow = 1,
          onChange = "onThresholdChange",
          onDragEnd = "onThresholdCommit",
        }),
        ui.label({ text = threshold .. "%", fontWeight = "bold" }),
      }),
    }
    local start = startFor(threshold)
    -- A start of 0, or at or above the end, means the firmware does not hold charging back.
    if not snap.fullChargeActive and start and start > 0 and start < threshold then
      table.insert(rows, ui.label({
        text = noctalia.tr("panel.charge_start", { start = tostring(start) }),
        fontSize = 12,
        color = "on_surface_variant",
      }))
    end
    table.insert(sections, sectionCard(rows))
  end

  panel.render(ui.column({ gap = 10 }, sections))
end

function onOpen(_context)
  snap = noctalia.state.get(SNAPSHOT) or snap
  thresholdDraft = nil
  render()
end

noctalia.state.watch(SNAPSHOT, function(value)
  if type(value) == "table" then
    snap = value
    render()
  end
end)

function onProfilePowerSaver()
  dispatch("set_profile", "power-saver")
end

function onProfileBalanced()
  dispatch("set_profile", "balanced")
end

function onProfilePerformance()
  dispatch("set_profile", "performance")
end

function onCancelFullCharge()
  dispatch("cancel_full_charge", 0)
end

function onThresholdChange(value)
  thresholdDraft = tonumber(value)
  render()
end

function onThresholdCommit()
  if thresholdDraft then
    dispatch("set_threshold", thresholdDraft)
    thresholdDraft = nil
  end
end
