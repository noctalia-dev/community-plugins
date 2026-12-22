--!nonstrict
-- Compact bar widget showing hybrid dGPU power state (D3cold / D0 / iGPU).
-- Never reads hardware sensors or spawns subprocesses; renders strictly from
-- the atomic snapshot published by service.luau.

local common = require("./lib/common.luau")

local function readSnapshot(raw)
  local s = type(raw) == "table" and raw or {}
  return {
    status = type(s.status) == "string" and s.status or "disabled",
    runtimeStatus = type(s.runtimeStatus) == "string" and s.runtimeStatus or "",
    powerState = type(s.powerState) == "string" and s.powerState or "",
    gpuName = type(s.gpuName) == "string" and s.gpuName or "",
    pciAddr = type(s.pciAddr) == "string" and s.pciAddr or "",
    driver = type(s.driver) == "string" and s.driver or "",
    disabledReason = type(s.disabledReason) == "string" and s.disabledReason or "no_gpu",
    hasBattery = s.hasBattery == true,
    onBattery = s.onBattery == true,
    activeSinceMs = tonumber(s.activeSinceMs) or 0,
    batteryAlertActive = s.batteryAlertActive == true,
  }
end

local snapshot = readSnapshot(noctalia.state.get("snapshot"))

local function render()
  local showText = noctalia.getConfig("showTextInBar")
  if showText == nil then
    showText = true
  end

  local glyph = "cpu-off"
  local color = "on_surface_variant"
  local text = ""
  local statusText = noctalia.tr("state.igpu_only")
  local elapsedMs = 0

  if snapshot.status == "suspended" then
    glyph = "moon"
    color = "on_surface_variant"
    if snapshot.runtimeStatus == "suspending" then
      text = "…"
      statusText = noctalia.tr("state.suspending")
    elseif snapshot.runtimeStatus == "resuming" then
      text = "…"
      statusText = noctalia.tr("state.resuming")
    else
      text = "D3"
      statusText = (snapshot.powerState == "D3cold" or snapshot.powerState == "D3hot")
        and snapshot.powerState
        or "D3cold"
    end
  elseif snapshot.status == "active" then
    if snapshot.activeSinceMs > 0 then
      elapsedMs = math.max(0, noctalia.nowMs() - snapshot.activeSinceMs)
    end
    glyph = snapshot.batteryAlertActive and "alert-triangle" or "cpu"
    color = snapshot.batteryAlertActive and "error" or "tertiary"
    text = common.formatCompactDuration(elapsedMs)
    statusText = snapshot.powerState:match("^D%d") ~= nil
      and `{snapshot.powerState} ({noctalia.tr("state.active_short")})`
      or noctalia.tr("state.active")
  else
    local reason = snapshot.disabledReason
    color = "on_surface_variant"
    if reason == "single_gpu" then
      glyph = "cpu-off"
      text = "1 GPU"
      statusText = noctalia.tr("state.single_gpu")
    elseif reason == "passthrough" then
      glyph = "cpu-off"
      text = "VFIO"
      statusText = noctalia.tr("state.passthrough")
    elseif reason == "no_driver" then
      glyph = "cpu-off"
      text = "—"
      statusText = noctalia.tr("state.no_driver")
    elseif reason == "invalid_pci" or reason == "pci_not_found" or reason == "not_display_pci" then
      glyph = "alert-triangle"
      color = "error"
      text = "!"
      statusText = noctalia.tr("state.pci_error")
    else
      glyph = "cpu-off"
      text = "iGPU"
      statusText = noctalia.tr("state.igpu_only")
    end
  end

  barWidget.setGlyph(glyph)
  barWidget.setGlyphColor(color)
  barWidget.setColor(color)
  barWidget.setText(showText and text or "")

  local rows = {
    { key = noctalia.tr("tooltip.status"), value = statusText },
  }
  if snapshot.gpuName ~= "" then
    table.insert(rows, { key = noctalia.tr("tooltip.gpu"), value = snapshot.gpuName })
  end
  if snapshot.pciAddr ~= "" then
    table.insert(rows, { key = noctalia.tr("tooltip.pci"), value = snapshot.pciAddr })
  end
  if snapshot.driver ~= "" then
    table.insert(rows, { key = noctalia.tr("tooltip.driver"), value = snapshot.driver })
  end
  if snapshot.status == "active" and snapshot.activeSinceMs > 0 then
    table.insert(rows, { key = noctalia.tr("tooltip.active_for"), value = common.formatDuration(elapsedMs) })
  end
  if snapshot.hasBattery then
    table.insert(rows, {
      key = noctalia.tr("tooltip.power_source"),
      value = snapshot.onBattery and noctalia.tr("state.battery") or noctalia.tr("state.ac"),
    })
  end

  barWidget.setTooltip(rows)
end

noctalia.state.watch("snapshot", function(value)
  snapshot = readSnapshot(value)
  render()
end)

-- Lightweight UI-only tick to keep the active duration text current in the bar.
noctalia.setUpdateInterval(10000)

function update()
  if snapshot.status == "active" then
    render()
  end
end

function onConfigChanged()
  render()
end

function onClick()
  noctalia.togglePanel(common.PANEL_ID)
end

render()