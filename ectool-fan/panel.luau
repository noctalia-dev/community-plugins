--!nonstrict

local SNAPSHOT = "fan.snapshot"
local COMMAND = "fan.command"

local snap = noctalia.state.get(SNAPSHOT)
  or { rpm = 0, temp = 0, available = false, writable = false, mode = "auto", duty = 100 }
local reqId = 0
local draftDuty = nil -- slider value while dragging, applied on release
local draftTarget = nil -- text typed into the target field, applied on Enter or Cool down
local targetEpoch = 0 -- bumped to re-seed the (uncontrolled) target field

local TARGET_MIN, TARGET_MAX = 40, 90

local function dispatch(action, value)
  reqId += 1
  noctalia.state.set(COMMAND, {
    action = action,
    value = value,
    requestId = tostring(os.time()) .. "-" .. tostring(reqId),
  })
end

local function modeButton(mode, label, handler)
  local active = snap.mode == mode
  return ui.button({
    text = label,
    variant = active and "primary" or "default",
    enabled = snap.writable,
    onClick = handler,
    flexGrow = 1,
  })
end

-- The slider always sits at the last fixed duty (dimmed in Auto), so the value
-- render() gives it never jumps when the mode changes.
local function shownDuty()
  return draftDuty or snap.duty or 100
end

local function statusText()
  if not snap.writable then
    return noctalia.tr("panel.not_writable")
  elseif snap.mode == "cooldown" then
    return noctalia.tr("panel.cooldown_status", { threshold = snap.target or 60 })
  elseif snap.mode == "manual" and snap.duty == 0 then
    return noctalia.tr("panel.fan_off_warning")
  end
  return ""
end

local function render()
  local duty = shownDuty()
  local isAuto = snap.mode == "auto" and draftDuty == nil
  local status = statusText()
  panel.render(ui.column({ gap = 10, padding = 12 }, {
    ui.row({ gap = 6, align = "center" }, {
      ui.glyph({ name = "car-fan", color = "primary" }),
      ui.label({ text = noctalia.tr("panel.title"), fontWeight = "bold", flexGrow = 1 }),
      ui.label({
        text = (snap.available and ((snap.rpm or 0) .. " RPM") or "—") .. " · " .. (snap.temp or 0) .. " °C",
        fontSize = 12,
        color = "on_surface_variant",
      }),
    }),
    ui.row({ gap = 6 }, {
      modeButton("auto", noctalia.tr("panel.auto"), "onAuto"),
      modeButton("max", noctalia.tr("panel.max"), "onMax"),
    }),
    -- Cool down sits beside its target so the label never has to share a third of the row.
    ui.row({ gap = 6, align = "center" }, {
      modeButton("cooldown", noctalia.tr("panel.cooldown"), "onCooldown"),
      ui.button({ glyph = "minus", variant = "default", controlSize = "sm", tooltip = "−1 °C", onClick = "onTargetDown" }),
      -- ui.input only seeds its text once, so the key changes whenever the target
      -- does (−/+ or a submitted value) to show the new value.
      ui.input({
        key = "target-" .. tostring(snap.target or 60) .. "-" .. targetEpoch,
        value = tostring(snap.target or 60),
        width = 48,
        controlSize = "sm",
        onChange = "onTargetEdit",
        onSubmit = "onTargetSubmit",
      }),
      ui.label({ text = "°C", fontSize = 12, color = "on_surface_variant" }),
      ui.button({ glyph = "plus", variant = "default", controlSize = "sm", tooltip = "+1 °C", onClick = "onTargetUp" }),
    }),
    ui.row({ gap = 8, align = "center" }, {
      ui.label({ text = noctalia.tr("panel.duty"), fontSize = 12, color = "on_surface_variant" }),
      ui.slider({
        min = 0,
        max = 100,
        step = 5,
        value = duty,
        enabled = snap.writable,
        opacity = isAuto and 0.5 or 1,
        flexGrow = 1,
        onChange = "onDutyChange",
        onDragEnd = "onDutyCommit",
      }),
      ui.label({ text = isAuto and noctalia.tr("mode.auto") or (duty .. "%"), fontSize = 12, width = 40 }),
    }),
    ui.label({
      text = status,
      visible = status ~= "",
      maxLines = 2,
      fontSize = 12,
      color = (snap.mode == "manual" and snap.duty == 0) and "error" or "on_surface_variant",
    }),
    ui.button({
      text = noctalia.tr("panel.run_setup"),
      glyph = "terminal-2",
      variant = "primary",
      visible = not snap.writable,
      onClick = "onRunSetup",
    }),
  }))
end

function onOpen(_context)
  snap = noctalia.state.get(SNAPSHOT) or snap
  draftDuty = nil
  if not snap.writable then
    dispatch("probe") -- setup may have been run since the service started
  end
  render()
end

function onRunSetup() dispatch("setup") end

noctalia.state.watch(SNAPSHOT, function(value)
  if type(value) == "table" then
    snap = value
    render()
  end
end)

function onAuto() draftDuty = nil; dispatch("auto") end
function onMax() draftDuty = nil; dispatch("max") end
-- Applies the typed target if it is a number (clamped to the allowed range);
-- anything else is discarded and the field goes back to the current target.
local function commitTarget()
  local text = draftTarget
  draftTarget = nil
  if text == nil then
    return
  end
  local t = tonumber(noctalia.string.trim(text))
  if t then
    t = math.clamp(math.floor(t + 0.5), TARGET_MIN, TARGET_MAX)
    if t ~= snap.target then
      dispatch("target", t)
    end
  end
  targetEpoch += 1
  render()
end

function onCooldown()
  draftDuty = nil
  commitTarget()
  dispatch("cooldown")
end
function onTargetDown() draftTarget = nil; dispatch("target", (snap.target or 60) - 1) end
function onTargetUp() draftTarget = nil; dispatch("target", (snap.target or 60) + 1) end
function onTargetEdit(text) draftTarget = text end
function onTargetSubmit(text)
  draftTarget = text
  commitTarget()
end

-- The slider also reports changes when render() moves it to the snapshot's
-- value; only a value that differs from that is a user drag.
function onDutyChange(value)
  local v = math.floor((tonumber(value) or 0) + 0.5)
  if draftDuty == nil and v == shownDuty() then
    return
  end
  draftDuty = v
  render()
end

function onDutyCommit()
  if draftDuty then
    dispatch("duty", draftDuty)
    draftDuty = nil
  end
end
