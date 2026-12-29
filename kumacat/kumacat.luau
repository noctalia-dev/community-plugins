--!nonstrict
-- KumaCat bar widget: paces 67 animated runners (50 vector-font silhouettes +
-- 17 CBDT/CBLC color-font runners) against CPU, RAM, CPU Temp, or GPU load with idle sleep.

local runnersData = require("./runners_data.luau")
local runnerFont = noctalia.loadFont("fonts/kumacat-v6.ttf")
local colorRunnerFont = noctalia.loadFont("fonts/kumacat-color-v1.ttf")

local RAINBOW_PALETTE = { "#FF5E7E", "#FFAA5A", "#FFEE55", "#55EE88", "#55AAFF", "#AA66FF" }
local ZZZ_FRAMES = runnersData.zzzFrames or {}
local ZWSP = "\u{200B}"

local SLEEP_ZZZ_TICK_MS = 340
local WALK_MAX_MS = 340
local WALK_MIN_MS = 120
local RUN_MAX_MS = 115
local RUN_MIN_MS = 25
local MIN_FRAME_MS = 16
local MAX_FRAME_MS = 500
local SLEEP_GRACE_MS = 12000
local SLEEP_WAKE_HYSTERESIS = 3
local TURBO_ALERT_MS = 30000
local SMOOTH_WINDOW = 5

local VALID_METRICS = { cpu = true, memory = true, temp = true, gpu = true }

local function dataFilePath(name)
  if noctalia.pluginDataDir == nil then
    return nil
  end
  local dir = noctalia.pluginDataDir()
  if type(dir) ~= "string" or dir == "" then
    return nil
  end
  return dir .. "/" .. name
end

-- Stores "selectedValue|baseConfigValue" so a Settings change always overrides an older panel pick.
local function clearPersistedPair(fileName)
  local path = dataFilePath(fileName)
  if path and noctalia.writeFile ~= nil then
    pcall(noctalia.writeFile, path, "")
  end
end

local function loadPersistedPair(fileName, currentConfigVal, isValid)
  local path = dataFilePath(fileName)
  if not path or noctalia.readFile == nil then
    return nil
  end
  local ok, raw = pcall(noctalia.readFile, path)
  if not ok or type(raw) ~= "string" then
    return nil
  end
  local trimmed = raw:gsub("^%s+", ""):gsub("%s+$", "")
  if trimmed == "" then
    return nil
  end
  local savedVal, savedBase = trimmed:match("^([^|]+)|(.*)$")
  if savedVal and savedBase == currentConfigVal and savedVal ~= currentConfigVal and isValid(savedVal) then
    return savedVal
  end
  clearPersistedPair(fileName)
  return nil
end

local function savePersistedPair(fileName, selectedVal, baseConfigVal)
  local path = dataFilePath(fileName)
  if path and noctalia.writeFile ~= nil then
    pcall(noctalia.writeFile, path, selectedVal .. "|" .. (baseConfigVal or ""))
  end
end

local configRunnerStyle = noctalia.getConfig("runner_style") or "classic-cat"
if runnersData.byId[configRunnerStyle] == nil then
  configRunnerStyle = "classic-cat"
end

local runnerStyle = loadPersistedPair("selected_runner.txt", configRunnerStyle, function(v)
  return runnersData.byId[v] ~= nil
end) or configRunnerStyle

local configDriveMetric = noctalia.getConfig("drive_metric") or "cpu"
if not VALID_METRICS[configDriveMetric] then
  configDriveMetric = "cpu"
end

local driveMetric = loadPersistedPair("selected_metric.txt", configDriveMetric, function(v)
  return VALID_METRICS[v] == true
end) or configDriveMetric

local catSize = noctalia.getConfig("cat_size") or 24
local speedMultiplier = math.clamp(tonumber(noctalia.getConfig("speed_multiplier")) or 1.0, 0.5, 2.0)
local maxFps = noctalia.getConfig("max_fps") or "60"
local showMetricPercent = noctalia.getConfig("show_metric_percent") or false
local sleepEnabled = noctalia.getConfig("sleep_enabled") ~= false
local sleepIndicator = noctalia.getConfig("sleep_indicator") or "zzz"
local sleepThreshold = noctalia.getConfig("sleep_threshold") or 5
local turboThreshold = noctalia.getConfig("turbo_threshold") or 75
local enableOverheatAlert = noctalia.getConfig("enable_overheat_alert") ~= false
local pollIntervalMs = math.max(1000, (noctalia.getConfig("poll_interval") or 2) * 1000)
local colorMode = noctalia.getConfig("cat_color_mode") or "theme"
local customColor = noctalia.getConfig("cat_color") or "#E8A24C"

local frameIndex = 1
local activeTickMs = WALK_MAX_MS
local lastTickClock = os.clock()
local rainbowIndex = 1

local idleElapsedMs = 0
local isSleeping = false
local sleepZIndex = 1
local turboElapsedMs = 0
local turboNotified = false

local sampleElapsed = 0
local metricSamples = {}
local cpuPercent = 0
local ramPercent = 0
local ramUsedGiB = 0
local ramTotalGiB = 0
local gpuPercent = nil
local cpuTempC = nil
local gpuTempC = nil

local panelOpen = false
local gpuMonitoringDesired = false
local gpuMonitoringAccepted = false

local function activeRunner()
  return runnersData.byId[runnerStyle] or runnersData.list[1]
end

local function syncGpuMonitoring()
  gpuMonitoringDesired = driveMetric == "gpu"
  if noctalia.setGpuMonitoring ~= nil then
    local ok, accepted = pcall(noctalia.setGpuMonitoring, gpuMonitoringDesired)
    gpuMonitoringAccepted = ok and accepted == true
  end
end

local function effectiveMinFrameMs()
  if maxFps == "10" then
    return 100
  elseif maxFps == "20" then
    return 50
  elseif maxFps == "30" then
    return 33
  elseif maxFps == "40" then
    return 25
  end
  return MIN_FRAME_MS
end

local function setTickInterval(targetMs)
  local clamped = math.max(effectiveMinFrameMs(), math.floor(targetMs + 0.5))
  if clamped ~= activeTickMs then
    activeTickMs = clamped
    noctalia.setUpdateInterval(clamped)
  end
end

local function resetSmoothing()
  metricSamples = {}
end

local function rawMetricValue()
  if driveMetric == "memory" then
    return ramPercent
  elseif driveMetric == "temp" then
    if cpuTempC ~= nil then
      return math.clamp((cpuTempC - 35) * 1.6, 0, 100)
    end
    return cpuPercent
  elseif driveMetric == "gpu" then
    return gpuPercent ~= nil and gpuPercent or 0
  end
  return cpuPercent
end

local function pushMetricSample(val)
  table.insert(metricSamples, val)
  while #metricSamples > SMOOTH_WINDOW do
    table.remove(metricSamples, 1)
  end
end

local function smoothedMetricValue()
  if #metricSamples == 0 then
    return rawMetricValue()
  end
  local sum = 0
  for _, s in ipairs(metricSamples) do
    sum += s
  end
  return sum / #metricSamples
end

local function sampleTelemetry()
  if gpuMonitoringDesired and not gpuMonitoringAccepted then
    syncGpuMonitoring()
  end

  local stats = noctalia.systemStats()
  if stats == nil then
    return
  end

  if stats.cpu then
    if stats.cpu.usagePercent ~= nil then
      cpuPercent = math.clamp(stats.cpu.usagePercent, 0, 100)
    end
    cpuTempC = stats.cpu.tempC
  end

  if stats.ram then
    ramPercent = math.clamp(stats.ram.usagePercent or 0, 0, 100)
    ramUsedGiB = (stats.ram.usedMb or 0) / 1024
    ramTotalGiB = (stats.ram.totalMb or 0) / 1024
  end

  if stats.gpu then
    if stats.gpu.usagePercent ~= nil then
      gpuPercent = math.clamp(stats.gpu.usagePercent, 0, 100)
    else
      gpuPercent = nil
    end
    gpuTempC = stats.gpu.tempC
  else
    gpuPercent = nil
    gpuTempC = nil
  end
end

local function paceFor(metricVal)
  local effectiveTurbo = math.max(turboThreshold, sleepThreshold + 1)
  local mult = math.max(0.5, speedMultiplier)
  local minMs = effectiveMinFrameMs()
  local frameScale = math.clamp(math.sqrt(8 / math.max(#activeRunner().frames, 1)), 0.48, 1.0)

  if sleepEnabled and isSleeping then
    local sleepMs = (sleepIndicator == "zzz" and #ZZZ_FRAMES > 0) and SLEEP_ZZZ_TICK_MS or pollIntervalMs
    if panelOpen and sleepMs > 1000 then
      sleepMs = 1000
    end
    return "sleep", sleepMs
  elseif metricVal < effectiveTurbo then
    local low = sleepEnabled and sleepThreshold or 0
    local range = math.max(effectiveTurbo - low, 1)
    local t = math.clamp((metricVal - low) / range, 0, 1)
    local base = (WALK_MAX_MS - t * (WALK_MAX_MS - WALK_MIN_MS)) * frameScale
    return "walk", math.clamp(math.floor(base / mult + 0.5), minMs, MAX_FRAME_MS)
  else
    local range = math.max(100 - effectiveTurbo, 1)
    local t = math.clamp((metricVal - effectiveTurbo) / range, 0, 1)
    local base = (RUN_MAX_MS - t * (RUN_MAX_MS - RUN_MIN_MS)) * frameScale
    return "sprint", math.clamp(math.floor(base / mult + 0.5), minMs, MAX_FRAME_MS)
  end
end

local function resolveColor()
  if colorMode == "primary" then
    return "primary"
  elseif colorMode == "white" then
    return "#FFFFFF"
  elseif colorMode == "error" then
    return "error"
  elseif colorMode == "rainbow" then
    return RAINBOW_PALETTE[rainbowIndex]
  elseif colorMode == "custom" and customColor and customColor ~= "" then
    return customColor
  end
  return "secondary"
end

local function currentVisual(pace)
  local runner = activeRunner()
  local idx = pace == "sleep" and 1 or (((frameIndex - 1) % #runner.frames) + 1)
  return runner.frames[idx], runner.kind == "color", runner.aspect or 1
end

local lastPublishedKey = nil
local function publishState(pace, frameMs, isColor, imageAspect, color, currentVal, force)
  local runner = activeRunner()
  local cpuTempKey = cpuTempC ~= nil and tostring(math.floor(cpuTempC)) or ""
  local gpuPctKey = gpuPercent ~= nil and tostring(math.floor(gpuPercent)) or ""
  local gpuTempKey = gpuTempC ~= nil and tostring(math.floor(gpuTempC)) or ""
  local ramUsedKey = string.format("%.1f", ramUsedGiB)
  local resolvedFrameMs = math.max(MIN_FRAME_MS, math.floor(frameMs + 0.5))

  local key = `{runner.id}|{isColor and "c" or "m"}|{math.floor(currentVal)}|{colorMode}|{color}|{pace}|{resolvedFrameMs}|{sleepIndicator}|{driveMetric}|{math.floor(cpuPercent)}|{cpuTempKey}|{math.floor(ramPercent)}|{ramUsedKey}|{gpuPctKey}|{gpuTempKey}`
  if not force and key == lastPublishedKey then
    return
  end
  lastPublishedKey = key
  noctalia.state.set("kumacat", {
    runnerStyle = runner.id,
    runnerName = runner.name,
    isColor = isColor,
    imageAspect = imageAspect,
    pace = pace,
    frameMs = resolvedFrameMs,
    sleepIndicator = sleepIndicator,
    color = color,
    colorMode = colorMode,
    driveMetric = driveMetric,
    metricValue = math.floor(currentVal),
    cpuPercent = math.floor(cpuPercent),
    cpuTemp = cpuTempC,
    ramPercent = math.floor(ramPercent),
    ramUsedGiB = ramUsedGiB,
    ramTotalGiB = ramTotalGiB,
    gpuPercent = gpuPercent ~= nil and math.floor(gpuPercent) or nil,
    gpuTemp = gpuTempC,
  })
end

local lastBarRenderKey = nil
local lastTooltipText = nil

local function render(pace, frameMs, forcePublish)
  local currentVal = rawMetricValue()
  local glyph, isColor, imageAspect = currentVisual(pace)
  local color = resolveColor()
  local sleepGlyph = (pace == "sleep" and sleepIndicator == "zzz" and #ZZZ_FRAMES > 0) and ZZZ_FRAMES[sleepZIndex] or nil

  publishState(pace, frameMs, isColor, imageAspect, color, currentVal, forcePublish)

  local vertical = barWidget.isVertical()
  local badgeText = ""
  if showMetricPercent then
    if driveMetric == "temp" and cpuTempC ~= nil then
      badgeText = `{math.floor(cpuTempC)}°C`
    elseif driveMetric == "gpu" and gpuPercent == nil then
      badgeText = "--"
    else
      badgeText = `{math.floor(currentVal)}%`
    end
  end

  local runnerColor = isColor and "#FFFFFF" or color
  local badgeKeyColor = showMetricPercent and color or runnerColor
  local barKey = `{vertical and "v" or "h"}|{catSize}|{glyph or ""}|{isColor and "c" or "m"}|{sleepGlyph or ""}|{runnerColor}|{badgeKeyColor}|{colorMode}|{badgeText}`
  if barKey ~= lastBarRenderKey then
    lastBarRenderKey = barKey

    local effectiveSize = catSize
    if vertical then
      local maxVerticalW = math.max(24, math.floor(catSize * 1.4 + 0.5))
      if (catSize * imageAspect) > maxVerticalW then
        effectiveSize = math.max(12, math.floor(maxVerticalW / imageAspect + 0.5))
      end
    end

    -- Append U+200B so Noctalia treats the label as TextFixedHeight rather than single-PUA inkCentered.
    -- Pass constant "#FFFFFF" for CBDT/CBLC color glyphs so CairoTextRenderer caches do not churn on rainbow/theme ticks.
    local runnerNode = ui.label({
      text = glyph .. ZWSP,
      fontFamily = isColor and colorRunnerFont or runnerFont,
      baseline = "textFixedHeight",
      fontSize = effectiveSize,
      color = runnerColor,
    })

    local runnerGroupNode = runnerNode
    if sleepGlyph ~= nil then
      local zNode = ui.label({
        text = sleepGlyph .. ZWSP,
        fontFamily = runnerFont,
        baseline = "textFixedHeight",
        fontSize = math.max(14, math.floor(effectiveSize * 0.88 + 0.5)),
        color = "on_surface_variant",
      })
      if vertical then
        runnerGroupNode = ui.column({ gap = 1, align = "center" }, { zNode, runnerNode })
      else
        runnerGroupNode = ui.row({ gap = 1, align = "center" }, { runnerNode, zNode })
      end
    end

    local children = { runnerGroupNode }
    if showMetricPercent then
      local badgeLabel = ui.label({
        text = badgeText,
        fontSize = 11,
        textAlign = "center",
        color = colorMode == "rainbow" and "on_surface" or color,
      })
      if vertical then
        table.insert(children, badgeLabel)
      else
        table.insert(children, ui.row({ minWidth = 28, align = "center", justify = "center" }, { badgeLabel }))
      end
    end

    local container = vertical and ui.column or ui.row
    barWidget.render(container({ gap = 4, align = "center" }, children))
  end

  local runner = activeRunner()
  local paceWord = runnersData.paceLabel(runner, pace)
  local paceLabel = pace == "sleep"
      and (sleepIndicator == "zzz" and `{paceWord} (~3 FPS)` or `{paceWord} (0 FPS)`)
    or paceWord
  local tipLines = {
    `{runner.name} · {paceLabel}`,
    `CPU: {math.floor(cpuPercent)}%` .. (cpuTempC and ` ({math.floor(cpuTempC)}°C)` or ""),
    `RAM: {string.format("%.1f", ramUsedGiB)} / {string.format("%.1f", ramTotalGiB)} GiB`,
  }
  if gpuPercent ~= nil or gpuTempC ~= nil then
    local gpuPctText = gpuPercent ~= nil and `{math.floor(gpuPercent)}%` or "--"
    table.insert(tipLines, `GPU: {gpuPctText}` .. (gpuTempC and ` ({math.floor(gpuTempC)}°C)` or ""))
  elseif driveMetric == "gpu" then
    table.insert(tipLines, "GPU: unavailable")
  end
  local tipText = table.concat(tipLines, "\n")
  if tipText ~= lastTooltipText then
    lastTooltipText = tipText
    barWidget.setTooltip(tipText)
  end
end

local function resetMetricTimers()
  idleElapsedMs = 0
  isSleeping = false
  sleepZIndex = 1
  turboElapsedMs = 0
  turboNotified = false
  resetSmoothing()
end

noctalia.state.watch("kumacat_selected_runner", function(newId)
  if type(newId) == "string" and runnersData.byId[newId] ~= nil and newId ~= runnerStyle then
    runnerStyle = newId
    if newId == configRunnerStyle then
      clearPersistedPair("selected_runner.txt")
    else
      savePersistedPair("selected_runner.txt", newId, configRunnerStyle)
    end
    frameIndex = 1
    local pace, frameMs = paceFor(smoothedMetricValue())
    setTickInterval(frameMs)
    render(pace, frameMs, true)
  end
end)

noctalia.state.watch("kumacat_selected_metric", function(newMetric)
  if type(newMetric) == "string" and VALID_METRICS[newMetric] and newMetric ~= driveMetric then
    driveMetric = newMetric
    if newMetric == configDriveMetric then
      clearPersistedPair("selected_metric.txt")
    else
      savePersistedPair("selected_metric.txt", newMetric, configDriveMetric)
    end
    resetMetricTimers()
    syncGpuMonitoring()
    sampleTelemetry()
    pushMetricSample(rawMetricValue())
    local pace, frameMs = paceFor(smoothedMetricValue())
    setTickInterval(frameMs)
    render(pace, frameMs, true)
  end
end)

noctalia.state.watch("kumacat_panel_open", function(isOpen)
  local nowOpen = isOpen == true
  if nowOpen == panelOpen then
    return
  end
  panelOpen = nowOpen
  if panelOpen then
    sampleTelemetry()
    if #metricSamples == 0 then
      pushMetricSample(rawMetricValue())
    end
  end
  local pace, frameMs = paceFor(smoothedMetricValue())
  setTickInterval(frameMs)
  render(pace, frameMs, panelOpen)
end)

function update()
  local now = os.clock()
  local dtMs = math.clamp(math.floor((now - lastTickClock) * 1000 + 0.5), 1, 60000)
  lastTickClock = now

  sampleElapsed += dtMs
  local effectivePollMs = (panelOpen and pollIntervalMs > 1000) and 1000 or pollIntervalMs
  if sampleElapsed >= effectivePollMs then
    sampleElapsed = sampleElapsed % effectivePollMs
    sampleTelemetry()
    pushMetricSample(rawMetricValue())
  end

  local val = smoothedMetricValue()

  if not sleepEnabled then
    idleElapsedMs = 0
    isSleeping = false
  elseif isSleeping then
    local wakeThreshold = sleepThreshold + SLEEP_WAKE_HYSTERESIS
    if val > wakeThreshold then
      idleElapsedMs = 0
      isSleeping = false
    end
  else
    if val <= sleepThreshold then
      idleElapsedMs += dtMs
      if idleElapsedMs >= SLEEP_GRACE_MS then
        isSleeping = true
      end
    else
      idleElapsedMs = 0
    end
  end

  local effectiveTurbo = math.max(turboThreshold, sleepThreshold + 1)
  if enableOverheatAlert and val >= effectiveTurbo then
    turboElapsedMs += dtMs
    if turboElapsedMs >= TURBO_ALERT_MS and not turboNotified then
      turboNotified = true
      if noctalia.notify ~= nil then
        local body
        if driveMetric == "temp" and cpuTempC ~= nil then
          body = `High CPU temperature ({math.floor(cpuTempC)}°C) detected for 30s.`
        else
          body = `High load ({math.floor(val)}%) detected for 30s.`
        end
        noctalia.notify("KumaCat: Sustained Turbo Load", body)
      end
    end
  else
    turboElapsedMs = 0
    turboNotified = false
  end

  local pace, frameMs = paceFor(val)

  if pace == "sleep" then
    frameIndex = 1
    if sleepIndicator == "zzz" and #ZZZ_FRAMES > 0 then
      sleepZIndex = (sleepZIndex % #ZZZ_FRAMES) + 1
    else
      sleepZIndex = 1
    end
  else
    sleepZIndex = 1
    local runner = activeRunner()
    frameIndex = (frameIndex % #runner.frames) + 1
    if colorMode == "rainbow" and (frameIndex % 2 == 1) then
      rainbowIndex = (rainbowIndex % #RAINBOW_PALETTE) + 1
    end
  end

  setTickInterval(frameMs)
  render(pace, frameMs, false)
end

function onClick()
  noctalia.togglePanel("mhdomer/kumacat:panel")
end

function onConfigChanged()
  local newCfgRunner = noctalia.getConfig("runner_style") or "classic-cat"
  if runnersData.byId[newCfgRunner] == nil then
    newCfgRunner = "classic-cat"
  end
  if newCfgRunner ~= configRunnerStyle then
    configRunnerStyle = newCfgRunner
    runnerStyle = newCfgRunner
    clearPersistedPair("selected_runner.txt")
  end

  local metricChanged = false
  local newCfgMetric = noctalia.getConfig("drive_metric") or "cpu"
  if not VALID_METRICS[newCfgMetric] then
    newCfgMetric = "cpu"
  end
  if newCfgMetric ~= configDriveMetric then
    configDriveMetric = newCfgMetric
    driveMetric = newCfgMetric
    clearPersistedPair("selected_metric.txt")
    metricChanged = true
  end

  catSize = noctalia.getConfig("cat_size") or 24
  speedMultiplier = math.clamp(tonumber(noctalia.getConfig("speed_multiplier")) or 1.0, 0.5, 2.0)
  maxFps = noctalia.getConfig("max_fps") or "60"
  showMetricPercent = noctalia.getConfig("show_metric_percent") or false
  sleepEnabled = noctalia.getConfig("sleep_enabled") ~= false
  sleepIndicator = noctalia.getConfig("sleep_indicator") or "zzz"
  sleepThreshold = noctalia.getConfig("sleep_threshold") or 5
  turboThreshold = noctalia.getConfig("turbo_threshold") or 75
  enableOverheatAlert = noctalia.getConfig("enable_overheat_alert") ~= false
  pollIntervalMs = math.max(1000, (noctalia.getConfig("poll_interval") or 2) * 1000)
  colorMode = noctalia.getConfig("cat_color_mode") or "theme"
  customColor = noctalia.getConfig("cat_color") or "#E8A24C"

  if metricChanged then
    resetMetricTimers()
  elseif not sleepEnabled then
    isSleeping = false
    idleElapsedMs = 0
  end

  frameIndex = 1
  syncGpuMonitoring()
  sampleTelemetry()
  if metricChanged or #metricSamples == 0 then
    pushMetricSample(rawMetricValue())
  end

  local pace, frameMs = paceFor(smoothedMetricValue())
  setTickInterval(frameMs)
  render(pace, frameMs, true)
end

-- Prime telemetry and publish initial state before first scheduled tick.
syncGpuMonitoring()
sampleTelemetry()
pushMetricSample(rawMetricValue())
local initPace, initMs = paceFor(smoothedMetricValue())
noctalia.setUpdateInterval(initMs)
activeTickMs = initMs
lastTickClock = os.clock()
render(initPace, initMs, true)
