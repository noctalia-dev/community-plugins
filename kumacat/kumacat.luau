--!nonstrict
-- KumaCat bar widget: paces 53 animated runners (45 vector-font silhouettes +
-- 8 color sprite packs) against CPU, RAM, CPU Temp, or GPU load with idle sleep.

local runnersData = require("./runners_data.luau")
local runnerFont = noctalia.loadFont("fonts/kumacat-v3.ttf")

local RAINBOW_PALETTE = { "#FF5E7E", "#FFAA5A", "#FFEE55", "#55EE88", "#55AAFF", "#AA66FF" }
local SLEEP_Z_FRAMES = { "z", "zZ", "zZz" }

local TICK_MS = 60
local WALK_MAX_MS = 340
local WALK_MIN_MS = 140
local RUN_MAX_MS = 130
local RUN_MIN_MS = 45
local SLEEP_GRACE_MS = 12000
local TURBO_ALERT_MS = 30000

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
  local savedVal, savedBase = trimmed:match("^([^|]+)|(.*)$")
  if savedVal and savedBase == currentConfigVal and isValid(savedVal) then
    return savedVal
  end
  return nil
end

local function savePersistedPair(fileName, selectedVal, baseConfigVal)
  local path = dataFilePath(fileName)
  if path and noctalia.writeFile ~= nil then
    pcall(noctalia.writeFile, path, selectedVal .. "|" .. (baseConfigVal or ""))
  end
end

local function clearPersistedPair(fileName)
  local path = dataFilePath(fileName)
  if path and noctalia.writeFile ~= nil then
    pcall(noctalia.writeFile, path, "")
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
local frameElapsed = 0
local activeTickMs = TICK_MS
local rainbowIndex = 1

local idleElapsedMs = 0
local isSleeping = false
local sleepZIndex = 1
local turboElapsedMs = 0
local turboNotified = false

local sampleElapsed = pollIntervalMs
local cpuPercent = 0
local ramPercent = 0
local ramUsedGiB = 0
local ramTotalGiB = 0
local gpuPercent = 0
local cpuTempC = nil
local gpuTempC = nil

local function activeRunner()
  return runnersData.byId[runnerStyle] or runnersData.list[1]
end

local function syncGpuMonitoring()
  if noctalia.setGpuMonitoring ~= nil then
    noctalia.setGpuMonitoring(driveMetric == "gpu")
  end
end

local function setTickInterval(targetMs)
  if targetMs ~= activeTickMs then
    activeTickMs = targetMs
    noctalia.setUpdateInterval(targetMs)
  end
end

local function sampleTelemetry()
  local stats = noctalia.systemStats()
  if stats == nil then
    return
  end

  if stats.cpu and stats.cpu.usagePercent ~= nil then
    cpuPercent = math.clamp(stats.cpu.usagePercent, 0, 100)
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
    end
    gpuTempC = stats.gpu.tempC
  end
end

local function activeValue()
  if driveMetric == "memory" then
    return ramPercent
  elseif driveMetric == "temp" then
    if cpuTempC ~= nil then
      return math.clamp((cpuTempC - 30) * 1.5, 0, 100)
    end
    return cpuPercent
  elseif driveMetric == "gpu" then
    return gpuPercent
  end
  return cpuPercent
end

local function paceFor(metricVal)
  local effectiveTurbo = math.max(turboThreshold, sleepThreshold + 1)
  local mult = math.max(0.5, speedMultiplier)

  if sleepEnabled and isSleeping then
    return "sleep", WALK_MAX_MS
  elseif metricVal < effectiveTurbo then
    local low = sleepEnabled and sleepThreshold or 0
    local range = math.max(effectiveTurbo - low, 1)
    local t = math.clamp((metricVal - low) / range, 0, 1)
    local base = WALK_MAX_MS - t * (WALK_MAX_MS - WALK_MIN_MS)
    return "walk", math.max(35, base / mult)
  else
    local range = math.max(100 - effectiveTurbo, 1)
    local t = math.clamp((metricVal - effectiveTurbo) / range, 0, 1)
    local base = RUN_MAX_MS - t * (RUN_MAX_MS - RUN_MIN_MS)
    return "sprint", math.max(30, base / mult)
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
  if runner.kind == "sprite" then
    return nil, runner.frames[idx], runner.aspect or 1
  end
  return runner.frames[idx], nil, 1
end

local lastPublishedKey = nil
local function publishState(pace, glyph, imagePath, imageAspect, color, currentVal, sleepText)
  local runner = activeRunner()
  local visualKey = imagePath or glyph or ""
  local key = `{runner.id}|{visualKey}|{math.floor(currentVal)}|{color}|{pace}|{sleepText or ""}|{math.floor(cpuPercent)}|{math.floor(ramPercent)}|{math.floor(gpuPercent)}`
  if key == lastPublishedKey then
    return
  end
  lastPublishedKey = key
  noctalia.state.set("kumacat", {
    runnerStyle = runner.id,
    runnerName = runner.name,
    glyph = glyph,
    imagePath = imagePath,
    imageAspect = imageAspect,
    pace = pace,
    sleepText = sleepText,
    color = color,
    driveMetric = driveMetric,
    metricValue = math.floor(currentVal),
    cpuPercent = math.floor(cpuPercent),
    cpuTemp = cpuTempC,
    ramPercent = math.floor(ramPercent),
    ramUsedGiB = ramUsedGiB,
    ramTotalGiB = ramTotalGiB,
    gpuPercent = math.floor(gpuPercent),
    gpuTemp = gpuTempC,
  })
end

local function render(pace)
  local currentVal = activeValue()
  local glyph, imagePath, imageAspect = currentVisual(pace)
  local color = resolveColor()
  local sleepText = (pace == "sleep" and sleepIndicator == "zzz") and SLEEP_Z_FRAMES[sleepZIndex] or nil

  publishState(pace, glyph, imagePath, imageAspect, color, currentVal, sleepText)

  local runnerNode
  if imagePath then
    runnerNode = ui.image({
      path = imagePath,
      width = math.max(12, math.floor(catSize * imageAspect + 0.5)),
      height = catSize,
      fit = "contain",
    })
  else
    runnerNode = ui.label({
      text = glyph,
      fontFamily = runnerFont,
      baseline = "inkCentered",
      fontSize = catSize,
      color = color,
    })
  end

  local children = { runnerNode }
  if sleepText ~= nil then
    table.insert(
      children,
      ui.label({
        text = sleepText,
        fontSize = 10,
        color = "on_surface_variant",
      })
    )
  end
  if showMetricPercent then
    local suffix = driveMetric == "temp" and cpuTempC ~= nil and `{math.floor(cpuTempC)}°C` or `{math.floor(currentVal)}%`
    table.insert(
      children,
      ui.label({
        text = suffix,
        fontSize = 11,
        color = color,
      })
    )
  end

  local container = barWidget.isVertical() and ui.column or ui.row
  barWidget.render(container({ gap = 4, align = "center" }, children))

  local runner = activeRunner()
  local paceLabel = pace == "sleep" and "Sleeping (0 FPS)" or (pace == "walk" and "Walking" or "Sprinting")
  local tipLines = {
    `{runner.name} · {paceLabel}`,
    `CPU: {math.floor(cpuPercent)}%` .. (cpuTempC and ` ({math.floor(cpuTempC)}°C)` or ""),
    `RAM: {string.format("%.1f", ramUsedGiB)} / {string.format("%.1f", ramTotalGiB)} GiB`,
  }
  if gpuPercent > 0 or gpuTempC ~= nil then
    table.insert(tipLines, `GPU: {math.floor(gpuPercent)}%` .. (gpuTempC and ` ({math.floor(gpuTempC)}°C)` or ""))
  end
  barWidget.setTooltip(table.concat(tipLines, "\n"))
end

noctalia.state.watch("kumacat_selected_runner", function(newId)
  if type(newId) == "string" and runnersData.byId[newId] ~= nil and newId ~= runnerStyle then
    runnerStyle = newId
    savePersistedPair("selected_runner.txt", newId, configRunnerStyle)
    frameIndex = 1
    frameElapsed = 0
    local pace = paceFor(activeValue())
    render(pace)
  end
end)

noctalia.state.watch("kumacat_selected_metric", function(newMetric)
  if type(newMetric) == "string" and VALID_METRICS[newMetric] and newMetric ~= driveMetric then
    driveMetric = newMetric
    savePersistedPair("selected_metric.txt", newMetric, configDriveMetric)
    idleElapsedMs = 0
    isSleeping = false
    syncGpuMonitoring()
    local pace = paceFor(activeValue())
    setTickInterval(pace == "sleep" and pollIntervalMs or TICK_MS)
    render(pace)
  end
end)

syncGpuMonitoring()
noctalia.setUpdateInterval(TICK_MS)

function update()
  local dt = activeTickMs
  sampleElapsed += dt
  if sampleElapsed >= pollIntervalMs then
    sampleElapsed = 0
    sampleTelemetry()
  end

  local val = activeValue()

  if sleepEnabled and val <= sleepThreshold then
    idleElapsedMs += dt
    if idleElapsedMs >= SLEEP_GRACE_MS then
      isSleeping = true
    end
  else
    idleElapsedMs = 0
    isSleeping = false
  end

  local effectiveTurbo = math.max(turboThreshold, sleepThreshold + 1)
  if enableOverheatAlert and val >= effectiveTurbo then
    turboElapsedMs += dt
    if turboElapsedMs >= TURBO_ALERT_MS and not turboNotified then
      turboNotified = true
      if noctalia.notify ~= nil then
        noctalia.notify(
          "KumaCat: Sustained Turbo Load",
          `High load ({math.floor(val)}%) detected for 30s.`
        )
      end
    end
  else
    turboElapsedMs = 0
    turboNotified = false
  end

  local pace, duration = paceFor(val)

  if pace == "sleep" then
    frameElapsed = 0
    frameIndex = 1
    if activeTickMs == pollIntervalMs then
      sleepZIndex = (sleepZIndex % #SLEEP_Z_FRAMES) + 1
    else
      sleepZIndex = 1
    end
    setTickInterval(pollIntervalMs)
  else
    sleepZIndex = 1
    setTickInterval(TICK_MS)
    frameElapsed += dt
    if frameElapsed >= duration then
      frameElapsed = 0
      local runner = activeRunner()
      frameIndex = (frameIndex % #runner.frames) + 1
      if colorMode == "rainbow" and (frameIndex % 2 == 1) then
        rainbowIndex = (rainbowIndex % #RAINBOW_PALETTE) + 1
      end
    end
  end

  render(pace)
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

  local newCfgMetric = noctalia.getConfig("drive_metric") or "cpu"
  if not VALID_METRICS[newCfgMetric] then
    newCfgMetric = "cpu"
  end
  if newCfgMetric ~= configDriveMetric then
    configDriveMetric = newCfgMetric
    driveMetric = newCfgMetric
    clearPersistedPair("selected_metric.txt")
  end

  catSize = noctalia.getConfig("cat_size") or 24
  speedMultiplier = math.clamp(tonumber(noctalia.getConfig("speed_multiplier")) or 1.0, 0.5, 2.0)
  showMetricPercent = noctalia.getConfig("show_metric_percent") or false
  sleepEnabled = noctalia.getConfig("sleep_enabled") ~= false
  sleepIndicator = noctalia.getConfig("sleep_indicator") or "zzz"
  sleepThreshold = noctalia.getConfig("sleep_threshold") or 5
  turboThreshold = noctalia.getConfig("turbo_threshold") or 75
  enableOverheatAlert = noctalia.getConfig("enable_overheat_alert") ~= false
  pollIntervalMs = math.max(1000, (noctalia.getConfig("poll_interval") or 2) * 1000)
  colorMode = noctalia.getConfig("cat_color_mode") or "theme"
  customColor = noctalia.getConfig("cat_color") or "#E8A24C"

  if not sleepEnabled then
    isSleeping = false
    idleElapsedMs = 0
  end

  frameIndex = 1
  syncGpuMonitoring()

  local pace = paceFor(activeValue())
  setTickInterval(pace == "sleep" and pollIntervalMs or TICK_MS)
  render(pace)
end
