--!nonstrict
-- Popup panel for dgpu-monitor.
-- Sets panelOpen in noctalia.state so service.luau only inspects hardware sensors
-- and active processes while this panel is visible and the dGPU is active.

local common = require("./lib/common.luau")

-- Clear any stale flag left over from a plugin reload.
noctalia.state.set("panelOpen", false)

local function readSnapshot(raw)
  local s = type(raw) == "table" and raw or {}
  return {
    status = type(s.status) == "string" and s.status or "disabled",
    runtimeStatus = type(s.runtimeStatus) == "string" and s.runtimeStatus or "",
    powerState = type(s.powerState) == "string" and s.powerState or "",
    gpuName = type(s.gpuName) == "string" and s.gpuName or "",
    pciAddr = type(s.pciAddr) == "string" and s.pciAddr or "",
    vendor = type(s.vendor) == "string" and s.vendor or "",
    deviceId = type(s.deviceId) == "string" and s.deviceId or "",
    found = s.found == true,
    hasDriver = s.hasDriver == true,
    driver = type(s.driver) == "string" and s.driver or "",
    passthrough = s.passthrough == true,
    disabledReason = type(s.disabledReason) == "string" and s.disabledReason or "no_gpu",
    hasBattery = s.hasBattery == true,
    onBattery = s.onBattery == true,
    activeSinceMs = tonumber(s.activeSinceMs) or 0,
    batteryActiveSinceMs = tonumber(s.batteryActiveSinceMs) or 0,
    batteryAlertActive = s.batteryAlertActive == true,
  }
end

local function readInspectData(raw)
  if type(raw) == "table" then
    return {
      metrics = raw.metrics,
      processes = type(raw.processes) == "table" and raw.processes or {},
      pollingPaused = raw.pollingPaused == true,
      lastUpdatedMs = tonumber(raw.lastUpdatedMs) or 0,
      manualRefreshing = raw.manualRefreshing == true,
    }
  end
  return {
    metrics = nil,
    processes = {},
    pollingPaused = false,
    lastUpdatedMs = 0,
    manualRefreshing = false,
  }
end

local isOpen = false
local lastRenderMs = 0
local snapshot = readSnapshot(noctalia.state.get("snapshot"))
local inspectData = readInspectData(noctalia.state.get("inspectData"))

local function statusBadge()
  local label = noctalia.tr("badge.igpu")
  local fill = "surface_container_high"
  local fg = "on_surface_variant"

  if snapshot.status == "suspended" then
    if snapshot.runtimeStatus == "suspending" then
      label = noctalia.tr("badge.suspending")
    elseif snapshot.runtimeStatus == "resuming" then
      label = noctalia.tr("badge.resuming")
    else
      label = (snapshot.powerState == "D3cold" or snapshot.powerState == "D3hot")
        and snapshot.powerState
        or noctalia.tr("badge.d3cold")
    end
  elseif snapshot.status == "active" then
    label = (snapshot.powerState == "D0" or snapshot.powerState == "")
      and noctalia.tr("badge.d0_active")
      or noctalia.tr("state.active")
    fill = snapshot.batteryAlertActive and "error/0.2" or "tertiary/0.2"
    fg = snapshot.batteryAlertActive and "error" or "tertiary"
  else
    local reason = snapshot.disabledReason
    if reason == "single_gpu" then
      label = noctalia.tr("badge.single_gpu")
    elseif reason == "passthrough" then
      label = noctalia.tr("badge.passthrough")
    elseif reason == "no_driver" then
      label = noctalia.tr("badge.no_driver")
    elseif reason == "invalid_pci" or reason == "pci_not_found" or reason == "not_display_pci" then
      label = noctalia.tr("badge.pci_error")
      fill = "error/0.2"
      fg = "error"
    end
  end

  return ui.row({
    fill = fill,
    radius = 8,
    paddingH = 8,
    paddingV = 3,
    align = "center",
  }, {
    ui.label({
      text = label,
      fontSize = 11,
      fontWeight = "semibold",
      color = fg,
      maxLines = 1,
    }),
  })
end

local function headerSection()
  local title = snapshot.gpuName
  if title == "" then
    title = common.fallbackGpuName(snapshot.vendor, snapshot.deviceId)
  end
  if title == "" then
    title = noctalia.tr("title")
  end

  local subtitle = noctalia.tr("panel.no_pci")
  if snapshot.pciAddr ~= "" and snapshot.driver ~= "" then
    subtitle = `{snapshot.pciAddr} · {snapshot.driver}`
  elseif snapshot.pciAddr ~= "" then
    subtitle = snapshot.pciAddr
  end

  local canRefresh = not inspectData.manualRefreshing and snapshot.status ~= "suspended"

  local statusRow = {
    statusBadge(),
  }
  if snapshot.hasBattery then
    table.insert(statusRow, ui.row({ gap = 4, align = "center" }, {
      ui.glyph({
        name = snapshot.onBattery and "battery" or "plug",
        size = 13,
        color = "on_surface_variant",
      }),
      ui.label({
        text = snapshot.onBattery and noctalia.tr("state.battery") or noctalia.tr("state.ac"),
        fontSize = 11,
        color = "on_surface_variant",
      }),
    }))
  end
  table.insert(statusRow, ui.spacer({ flexGrow = 1 }))
  if snapshot.status == "active" and snapshot.activeSinceMs > 0 then
    table.insert(statusRow, ui.label({
      text = common.formatDuration(math.max(0, noctalia.nowMs() - snapshot.activeSinceMs)),
      fontSize = 11,
      color = snapshot.batteryAlertActive and "error" or "on_surface_variant",
    }))
  end

  return ui.column({ gap = 8 }, {
    ui.row({ align = "center", gap = 6 }, {
      ui.column({ gap = 2, flexGrow = 1 }, {
        ui.label({
          text = title,
          fontSize = 15,
          fontWeight = "bold",
          maxLines = 1,
        }),
        ui.label({
          text = subtitle,
          fontSize = 11,
          color = "on_surface_variant",
          maxLines = 1,
        }),
      }),
      ui.button({
        glyph = "refresh",
        variant = "ghost",
        controlSize = "sm",
        enabled = canRefresh,
        tooltip = noctalia.tr("panel.refresh"),
        onClick = function()
          if inspectData.manualRefreshing or snapshot.status == "suspended" then
            return
          end
          local seq = tonumber(noctalia.state.get("refreshSeq")) or 0
          noctalia.state.set("refreshSeq", seq + 1)
        end,
      }),
      ui.button({
        glyph = "settings",
        variant = "ghost",
        controlSize = "sm",
        tooltip = noctalia.tr("panel.settings"),
        onClick = function()
          noctalia.openSettings()
        end,
      }),
      ui.button({
        glyph = "x",
        variant = "ghost",
        controlSize = "sm",
        onClick = function()
          panel.close()
        end,
      }),
    }),
    ui.row({ align = "center", gap = 8 }, statusRow),
  })
end

local function infoCard(glyph, title, body)
  return ui.column({
    gap = 8,
    padding = 14,
    fill = "surface_container",
    radius = 10,
    align = "center",
  }, {
    ui.glyph({ name = glyph, size = 26, color = "on_surface_variant" }),
    ui.label({
      text = title,
      fontSize = 13,
      fontWeight = "semibold",
      textAlign = "center",
    }),
    ui.label({
      text = body,
      fontSize = 12,
      color = "on_surface_variant",
      textAlign = "center",
      maxLines = 4,
    }),
  })
end

local function disabledInfoCard()
  local reason = snapshot.disabledReason
  local pci = snapshot.pciAddr ~= "" and snapshot.pciAddr or "—"
  local drv = snapshot.driver ~= "" and snapshot.driver or "—"

  if reason == "single_gpu" then
    return infoCard("cpu-off", noctalia.tr("panel.single_gpu_title"), noctalia.tr("panel.single_gpu_body", { pci = pci }))
  elseif reason == "passthrough" then
    return infoCard(
      "cpu-off",
      noctalia.tr("panel.passthrough_title"),
      noctalia.tr("panel.passthrough_body", { pci = pci, driver = drv })
    )
  elseif reason == "no_driver" then
    return infoCard("cpu-off", noctalia.tr("panel.no_driver_title"), noctalia.tr("panel.no_driver_body", { pci = pci }))
  elseif reason == "invalid_pci" then
    return infoCard(
      "alert-triangle",
      noctalia.tr("panel.invalid_pci_title"),
      noctalia.tr("panel.invalid_pci_body", { pci = pci })
    )
  elseif reason == "pci_not_found" then
    return infoCard(
      "alert-triangle",
      noctalia.tr("panel.pci_not_found_title"),
      noctalia.tr("panel.pci_not_found_body", { pci = pci })
    )
  elseif reason == "not_display_pci" then
    return infoCard(
      "alert-triangle",
      noctalia.tr("panel.not_display_pci_title"),
      noctalia.tr("panel.not_display_pci_body", { pci = pci })
    )
  end

  return infoCard("cpu-off", noctalia.tr("panel.disabled_title"), noctalia.tr("panel.disabled_body"))
end

local function batteryWarningBanner()
  local elapsed = snapshot.batteryActiveSinceMs > 0 and math.max(0, noctalia.nowMs() - snapshot.batteryActiveSinceMs) or 0
  return ui.row({
    gap = 8,
    padding = 10,
    fill = "error/0.15",
    border = "error/0.4",
    borderWidth = 1,
    radius = 8,
    align = "center",
  }, {
    ui.glyph({ name = "alert-triangle", size = 18, color = "error" }),
    ui.label({
      text = noctalia.tr("panel.battery_warning", { duration = common.formatDuration(elapsed) }),
      fontSize = 12,
      color = "error",
      flexGrow = 1,
      maxLines = 3,
    }),
  })
end

local function metricCard(key, glyph, label, valueText)
  return ui.column({
    key = key,
    flexGrow = 1,
    gap = 4,
    padding = 10,
    fill = "surface_container",
    radius = 8,
  }, {
    ui.row({ gap = 5, align = "center" }, {
      ui.glyph({ name = glyph, size = 14, color = "on_surface_variant" }),
      ui.label({ text = label, fontSize = 11, color = "on_surface_variant", maxLines = 1 }),
    }),
    ui.label({
      text = valueText,
      fontSize = 14,
      fontWeight = "semibold",
      maxLines = 1,
    }),
  })
end

local function metricsSection()
  local m = type(inspectData.metrics) == "table" and inspectData.metrics or {}
  local tempText = type(m.tempC) == "number" and `{common.formatNumber(m.tempC, 0)} °C` or "—"
  local powerText = type(m.powerW) == "number" and `{common.formatNumber(m.powerW, 1)} W` or "—"

  local vramText = "—"
  if type(m.vramUsedMiB) == "number" and type(m.vramTotalMiB) == "number" then
    vramText = `{common.formatNumber(m.vramUsedMiB, 0)} / {common.formatNumber(m.vramTotalMiB, 0)} MiB`
  elseif type(m.vramUsedMiB) == "number" then
    vramText = `{common.formatNumber(m.vramUsedMiB, 0)} MiB`
  end

  local utilText = type(m.utilPct) == "number" and `{common.formatNumber(m.utilPct, 0)} %` or "—"

  local rows = {
    ui.row({ gap = 6 }, {
      metricCard("metric-temp", "temperature", noctalia.tr("metrics.temp"), tempText),
      metricCard("metric-power", "bolt", noctalia.tr("metrics.power"), powerText),
    }),
    ui.row({ gap = 6 }, {
      metricCard("metric-vram", "database", noctalia.tr("metrics.vram"), vramText),
      metricCard("metric-util", "gauge", noctalia.tr("metrics.util"), utilText),
    }),
  }

  if snapshot.status == "active" and inspectData.pollingPaused then
    local ageMs = inspectData.lastUpdatedMs > 0 and math.max(0, noctalia.nowMs() - inspectData.lastUpdatedMs) or 0
    table.insert(rows, ui.row({
      gap = 6,
      padding = 8,
      fill = "surface_container",
      radius = 8,
      align = "center",
    }, {
      ui.glyph({ name = "player-pause", size = 14, color = "on_surface_variant" }),
      ui.label({
        text = noctalia.tr("panel.polling_paused", { age = common.formatDuration(ageMs) }),
        fontSize = 11,
        color = "on_surface_variant",
        flexGrow = 1,
        maxLines = 3,
      }),
    }))
  end

  return ui.column({ gap = 6 }, rows)
end

local function processRow(proc)
  local vram = type(proc.vramMiB) == "number" and `{common.formatNumber(proc.vramMiB, 0)} MiB` or "—"
  return ui.row({
    key = `proc-{proc.pid}`,
    gap = 8,
    paddingH = 8,
    paddingV = 5,
    fill = "surface_container",
    radius = 6,
    align = "center",
  }, {
    ui.label({
      text = type(proc.name) == "string" and proc.name ~= "" and proc.name or tostring(proc.pid),
      fontSize = 12,
      fontWeight = "medium",
      flexGrow = 1,
      maxLines = 1,
    }),
    ui.label({
      text = tostring(proc.pid),
      fontSize = 11,
      color = "on_surface_variant",
      width = 58,
      textAlign = "end",
      maxLines = 1,
    }),
    ui.label({
      text = vram,
      fontSize = 11,
      color = "on_surface_variant",
      width = 68,
      textAlign = "end",
      maxLines = 1,
    }),
  })
end

local function processesSection()
  local procs = type(inspectData.processes) == "table" and inspectData.processes or {}
  local m = type(inspectData.metrics) == "table" and inspectData.metrics or {}
  local items = {
    ui.row({ align = "center", gap = 6 }, {
      ui.label({
        text = noctalia.tr("panel.processes"),
        fontSize = 12,
        fontWeight = "semibold",
        color = "on_surface_variant",
        flexGrow = 1,
      }),
      ui.label({
        text = tostring(#procs),
        fontSize = 11,
        color = "on_surface_variant",
      }),
    }),
  }

  if #procs == 0 then
    local isLoading = inspectData.lastUpdatedMs == 0 or (inspectData.manualRefreshing and inspectData.metrics == nil)
    local emptyText
    if isLoading then
      emptyText = noctalia.tr("panel.loading")
    elseif m.procToolAvailable == false then
      emptyText = noctalia.tr("panel.missing_proc_tool")
    else
      local noProcKey = snapshot.runtimeStatus == "unsupported"
        and "panel.no_processes_unsupported"
        or "panel.no_processes"
      emptyText = noctalia.tr(noProcKey)
    end
    table.insert(items, ui.column({
      padding = 10,
      fill = "surface_container",
      radius = 8,
    }, {
      ui.label({
        text = emptyText,
        fontSize = 12,
        color = "on_surface_variant",
        textAlign = "center",
        maxLines = 3,
      }),
    }))
  else
    table.insert(items, ui.row({ gap = 8, paddingH = 8 }, {
      ui.label({ text = noctalia.tr("panel.col_name"), fontSize = 10, color = "on_surface_variant", flexGrow = 1 }),
      ui.label({ text = noctalia.tr("panel.col_pid"), fontSize = 10, color = "on_surface_variant", width = 58, textAlign = "end" }),
      ui.label({ text = noctalia.tr("panel.col_vram"), fontSize = 10, color = "on_surface_variant", width = 68, textAlign = "end" }),
    }))
    for _, proc in ipairs(procs) do
      table.insert(items, processRow(proc))
    end
  end

  return ui.column({ gap = 5 }, items)
end

local function render()
  local body = {}
  if snapshot.status == "suspended" then
    if snapshot.runtimeStatus == "suspending" then
      table.insert(body, infoCard(
        "moon",
        noctalia.tr("panel.suspending_title"),
        noctalia.tr("panel.suspending_body")
      ))
    elseif snapshot.runtimeStatus == "resuming" then
      table.insert(body, infoCard(
        "moon",
        noctalia.tr("panel.resuming_title"),
        noctalia.tr("panel.resuming_body")
      ))
    else
      local pState = (snapshot.powerState == "D3cold" or snapshot.powerState == "D3hot")
        and snapshot.powerState
        or "D3cold"
      table.insert(body, infoCard(
        "moon",
        noctalia.tr("panel.suspended_title", { state = pState }),
        noctalia.tr("panel.suspended_body")
      ))
    end
  elseif snapshot.status == "disabled" then
    table.insert(body, disabledInfoCard())
  else
    if snapshot.batteryAlertActive then
      table.insert(body, batteryWarningBanner())
    end
    table.insert(body, metricsSection())
    table.insert(body, ui.separator({}))
    table.insert(body, processesSection())
  end

  lastRenderMs = noctalia.nowMs()
  panel.render(ui.column({ flexGrow = 1, gap = 10, padding = 12 }, {
    headerSection(),
    ui.separator({}),
    ui.scroll({ flexGrow = 1, gap = 10 }, body),
  }))
end

noctalia.state.watch("snapshot", function(value)
  snapshot = readSnapshot(value)
  if isOpen then
    render()
  end
end)

noctalia.state.watch("inspectData", function(value)
  inspectData = readInspectData(value)
  if isOpen then
    render()
  end
end)

-- Refresh elapsed timer label while panel stays open on an active dGPU.
noctalia.setUpdateInterval(5000)

function update()
  if isOpen and snapshot.status == "active" and (inspectData.pollingPaused or (noctalia.nowMs() - lastRenderMs) >= 4500) then
    render()
  end
end

function onOpen(_context)
  isOpen = true
  snapshot = readSnapshot(noctalia.state.get("snapshot"))
  inspectData = readInspectData(noctalia.state.get("inspectData"))
  noctalia.state.set("panelOpen", true)
  render()
end

function onClose()
  isOpen = false
  noctalia.state.set("panelOpen", false)
end