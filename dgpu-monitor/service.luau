--!nonstrict
-- Background zero-wakeup service for dgpu-monitor.
-- update() reads ONLY runtime_status, power_state, uevent DRIVER (periodically),
-- and power_supply status/online from sysfs.
-- Subprocesses and hwmon sensors run solely while the panel is open and the
-- dGPU is already active (or on manual refresh while active).

local common = require("./lib/common.luau")
local inspect = require("./lib/inspect.luau")
local pci = require("./lib/pci.luau")

local IDLE_TICKS_TO_PAUSE = 3
local REDISCOVER_INTERVAL_MS = 30000
local POWER_RESCAN_INTERVAL_MS = 120000

local lastPciSetting = nil
local currentIntervalMs = nil
local gpu = nil
local cachedGpuNames = {} -- pciAddr -> real GPU name (preserved across D3cold)

local status = "disabled" -- "disabled" | "suspended" | "active"
local runtimeStatus = ""
local activeSinceMs = 0
local batteryActiveSinceMs = 0
local notifiedThisEpisode = false
local batteryAlertActive = false
local onBattery = false

local metrics = nil
local processes = {}
local pollingPaused = false
local lastUpdatedMs = 0
local manualRefreshing = false

local idleStreak = 0
local lastPidSig = nil
local lastProcVramMiB = nil
local pausedPidSig = ""
local lastPollMs = 0
local lastDiscoverMs = 0
local lastDriverCheckMs = 0
local lastPowerSupplyScanMs = 0
local lastSnapshot = nil
local lastInspectKey = nil

local panelOpen = noctalia.state.get("panelOpen") == true
local existingSeq = noctalia.state.get("refreshSeq")
local lastRefreshSeq = type(existingSeq) == "number" and existingSeq or 0

local inFlight = false
local reqId = 0

local function displayGpuName()
  if gpu == nil or not gpu.found then
    return ""
  end
  local cached = cachedGpuNames[gpu.pciAddr]
  if type(cached) == "string" and cached ~= "" then
    return cached
  end
  return common.fallbackGpuName(gpu.vendor, gpu.deviceId)
end

local function snapshotEquals(a, b)
  if a == nil or b == nil then
    return false
  end
  for k, v in pairs(b) do
    if a[k] ~= v then
      return false
    end
  end
  return true
end

local function publishSnapshot(rawPowerState)
  local snap = {
    status = status,
    runtimeStatus = runtimeStatus,
    powerState = rawPowerState or "",
    gpuName = displayGpuName(),
    pciAddr = gpu ~= nil and gpu.pciAddr or "",
    vendor = gpu ~= nil and gpu.vendor or "",
    deviceId = gpu ~= nil and gpu.deviceId or "",
    found = gpu ~= nil and gpu.found == true or false,
    hasDriver = gpu ~= nil and gpu.hasDriver == true or false,
    driver = gpu ~= nil and gpu.driver or "",
    passthrough = gpu ~= nil and gpu.passthrough == true or false,
    disabledReason = gpu ~= nil and gpu.disabledReason or "no_gpu",
    hasBattery = gpu ~= nil and gpu.hasBattery == true or false,
    onBattery = onBattery,
    activeSinceMs = activeSinceMs,
    batteryActiveSinceMs = batteryActiveSinceMs,
    batteryAlertActive = batteryAlertActive,
  }
  if not snapshotEquals(lastSnapshot, snap) then
    lastSnapshot = snap
    noctalia.state.set("snapshot", snap)
  end
end

local function publishInspectData(updatedMs, force)
  if updatedMs ~= nil then
    lastUpdatedMs = updatedMs
  end
  local key = `{lastUpdatedMs}|{tostring(pollingPaused)}|{tostring(manualRefreshing)}|{#processes}|{tostring(metrics ~= nil)}`
  if not force and key == lastInspectKey then
    return
  end
  lastInspectKey = key
  noctalia.state.set("inspectData", {
    metrics = metrics,
    processes = processes,
    pollingPaused = pollingPaused,
    lastUpdatedMs = lastUpdatedMs,
    manualRefreshing = manualRefreshing,
  })
end

local function readOnBattery()
  if gpu == nil or not gpu.hasBattery then
    return false
  end
  local hasMains = type(gpu.mainsOnlinePaths) == "table" and #gpu.mainsOnlinePaths > 0
  if hasMains then
    for _, onlinePath in ipairs(gpu.mainsOnlinePaths) do
      if common.readTrimmed(onlinePath) == "1" then
        return false
      end
    end
  end
  local sawUnknown = false
  if type(gpu.batteryStatusPaths) == "table" then
    for _, batPath in ipairs(gpu.batteryStatusPaths) do
      local st = common.readTrimmed(batPath)
      if st == "Discharging" then
        return true
      elseif st == "Unknown" then
        sawUnknown = true
      end
    end
  end
  if sawUnknown and hasMains then
    return true
  end
  return false
end

local function readConfig()
  local pollMs = common.clampInt(noctalia.getConfig("pollIntervalMs"), 1000, 30000, 3000)
  local panelPollMs = common.clampInt(noctalia.getConfig("panelPollIntervalMs"), 1000, 10000, 2000)
  local alertMins = common.clampInt(noctalia.getConfig("batteryAlertMinutes"), 0, 60, 5)
  local rawPci = noctalia.getConfig("pciAddress")
  local pciAddr = type(rawPci) == "string" and common.trim(rawPci) or ""
  return pollMs, panelPollMs, alertMins, pciAddr
end

local function applyInterval(pollMs, panelPollMs)
  local target
  if panelOpen then
    target = pollingPaused and math.max(pollMs, panelPollMs, 5000) or panelPollMs
  else
    target = pollMs
  end
  if currentIntervalMs ~= target then
    currentIntervalMs = target
    noctalia.setUpdateInterval(target)
  end
end

local function resetInspectState()
  metrics = nil
  processes = {}
  pollingPaused = false
  manualRefreshing = false
  idleStreak = 0
  lastPidSig = nil
  lastProcVramMiB = nil
  pausedPidSig = ""
  inFlight = false
  reqId += 1
end

local function discoverGpu(pciAddr)
  local now = noctalia.nowMs()
  lastPciSetting = pciAddr
  lastDiscoverMs = now
  lastDriverCheckMs = now
  lastPowerSupplyScanMs = now
  inspect.clearCmdCache()
  gpu = pci.discover(pciAddr)
  status = "disabled"
  activeSinceMs = 0
  batteryActiveSinceMs = 0
  notifiedThisEpisode = false
  batteryAlertActive = false
  runtimeStatus = ""
  resetInspectState()
  publishInspectData(0, false)
end

local function clearActiveData()
  activeSinceMs = 0
  batteryActiveSinceMs = 0
  notifiedThisEpisode = false
  batteryAlertActive = false
  resetInspectState()
  publishInspectData(0, true)
end

local function runInspect(forceFull, isManual)
  if gpu == nil or not gpu.enabled then
    return
  end
  if not panelOpen or status ~= "active" then
    return
  end

  if inFlight then
    if not isManual then
      return
    end
    reqId += 1
    inFlight = false
  end

  local rawRuntime = common.readTrimmed(gpu.runtimeStatusPath):lower()
  local rawPowerState = common.readTrimmed(gpu.powerStatePath)
  if not pci.isCardAwake(rawRuntime, rawPowerState) then
    manualRefreshing = false
    publishInspectData(nil, false)
    return
  end

  if forceFull then
    idleStreak = 0
    if pollingPaused then
      pollingPaused = false
      local pollMs, panelPollMs = readConfig()
      applyInterval(pollMs, panelPollMs)
    end
  end

  if isManual then
    inspect.clearCmdCache()
    gpu.nameResolveAttempted = false
  end

  local canPauseByRuntime = rawRuntime ~= "unsupported"
  local shouldAttemptPause = not forceFull and canPauseByRuntime and idleStreak >= IDLE_TICKS_TO_PAUSE

  inFlight = true
  manualRefreshing = isManual == true
  reqId += 1
  local myReqId = reqId
  local targetAddr = gpu.pciAddr
  local needGpuName = cachedGpuNames[targetAddr] == nil and not gpu.nameResolveAttempted
  if manualRefreshing then
    publishInspectData(nil, false)
  end

  local function isStale()
    return myReqId ~= reqId or not panelOpen or status ~= "active" or gpu == nil or gpu.pciAddr ~= targetAddr
  end

  local started = inspect.inspect(
    gpu,
    true,
    {
      pauseSensors = shouldAttemptPause,
      pausedPidSig = pausedPidSig,
      needGpuName = needGpuName,
    },
    isStale,
    function(newMetrics, newProcs, newGpuName, wasPaused, meta)
      if isStale() then
        if myReqId == reqId then
          inFlight = false
          manualRefreshing = false
          publishInspectData(nil, false)
        end
        return
      end

      local wasManual = manualRefreshing
      inFlight = false
      manualRefreshing = false

      local mInfo = type(meta) == "table" and meta or {}
      if mInfo.aborted == true then
        if wasManual then
          publishInspectData(nil, false)
        end
        return
      end

      local pidSig = type(mInfo.pidSig) == "string" and mInfo.pidSig or ""
      local hasActiveGpuApps = mInfo.hasActiveGpuApps == true
      local hasDriTool = mInfo.hasDriTool == true
      local driOk = mInfo.driOk == true
      local metricsOk = mInfo.metricsOk ~= false
      local totalProcVramMiB = tonumber(mInfo.totalProcVramMiB) or 0
      local paused = wasPaused == true

      if paused then
        local alreadyPaused = pollingPaused and pidSig == pausedPidSig
        pollingPaused = true
        pausedPidSig = pidSig
        local pollMs, panelPollMs = readConfig()
        applyInterval(pollMs, panelPollMs)
        if metrics == nil and type(newMetrics) == "table" then
          metrics = newMetrics
        end
        publishInspectData(nil, not alreadyPaused)
        return
      end

      local wasPausedBefore = pollingPaused
      pollingPaused = false
      if wasPausedBefore then
        local pollMs, panelPollMs = readConfig()
        applyInterval(pollMs, panelPollMs)
      end
      if needGpuName then
        gpu.nameResolveAttempted = true
      end
      if type(newGpuName) == "string" and newGpuName ~= "" then
        cachedGpuNames[targetAddr] = newGpuName
        publishSnapshot(lastSnapshot and lastSnapshot.powerState or "")
      end
      if type(newMetrics) == "table" then
        if metricsOk or metrics == nil then
          metrics = newMetrics
        else
          metrics.procToolAvailable = newMetrics.procToolAvailable
        end
      end
      if driOk or not hasDriTool or (type(newProcs) == "table" and #newProcs > 0) then
        if type(newProcs) == "table" then
          processes = newProcs
        else
          processes = {}
        end
      end

      local utilIdle = metrics ~= nil and type(metrics.utilPct) == "number" and metrics.utilPct == 0
      if not canPauseByRuntime or not driOk or not metricsOk then
        idleStreak = 0
        pausedPidSig = ""
      elseif
        hasDriTool
        and driOk
        and #processes == 0
        and not hasActiveGpuApps
        and (metrics == nil or type(metrics.utilPct) ~= "number" or metrics.utilPct == 0)
      then
        idleStreak = IDLE_TICKS_TO_PAUSE
        pausedPidSig = ""
      elseif
        hasDriTool
        and driOk
        and utilIdle
        and not hasActiveGpuApps
        and pidSig == lastPidSig
        and totalProcVramMiB == lastProcVramMiB
      then
        idleStreak += 1
        if idleStreak >= IDLE_TICKS_TO_PAUSE then
          pausedPidSig = pidSig
        end
      else
        idleStreak = 0
        pausedPidSig = pidSig
      end

      if driOk then
        lastPidSig = pidSig
        lastProcVramMiB = totalProcVramMiB
      end

      publishInspectData(noctalia.nowMs(), true)
    end
  )

  if not started then
    inFlight = false
    manualRefreshing = false
    publishInspectData(nil, false)
  end
end

local function resolveStatus(rawRuntime, rawPowerState)
  if pci.isCardAwake(rawRuntime, rawPowerState) then
    return "active"
  end
  if rawRuntime == "suspended" or rawRuntime == "suspending" or rawRuntime == "resuming" then
    return "suspended"
  end
  if rawPowerState == "D3cold" or rawPowerState == "D3hot" then
    return "suspended"
  end
  return "suspended"
end

local function poll(allowInspect, forceFull, isManual)
  local pollMs, panelPollMs, alertMins, pciAddr = readConfig()
  applyInterval(pollMs, panelPollMs)

  local now = noctalia.nowMs()
  if lastPollMs > 0 and now < lastPollMs then
    lastDiscoverMs = now
    lastDriverCheckMs = now
    lastPowerSupplyScanMs = now
    if activeSinceMs > now then
      activeSinceMs = now
    end
    if batteryActiveSinceMs > now then
      batteryActiveSinceMs = now
    end
  end
  local wokeFromSleep = lastPollMs > 0 and (now - lastPollMs) > math.max(pollMs * 4, 60000)
  lastPollMs = now

  if pciAddr ~= lastPciSetting or gpu == nil then
    discoverGpu(pciAddr)
  elseif not gpu.enabled and (forceFull or (gpu.disabledReason ~= "invalid_pci" and (now - lastDiscoverMs) >= REDISCOVER_INTERVAL_MS)) then
    discoverGpu(pciAddr)
  elseif gpu.enabled and (now - lastDriverCheckMs) >= REDISCOVER_INTERVAL_MS then
    lastDriverCheckMs = now
    local currentDriver = pci.readBoundDriver(gpu.sysPath)
    if currentDriver ~= (gpu.driver or "") then
      discoverGpu(pciAddr)
    end
  end

  if gpu ~= nil and not gpu.hasBattery and (now - lastPowerSupplyScanMs) >= POWER_RESCAN_INTERVAL_MS then
    lastPowerSupplyScanMs = now
    local powerInfo = pci.findPowerSupplies()
    gpu.batteryStatusPaths = powerInfo.batteryStatusPaths
    gpu.mainsOnlinePaths = powerInfo.mainsOnlinePaths
    gpu.hasBattery = powerInfo.hasBattery
  end

  -- Battery status read is pure sysfs and never wakes the dGPU.
  onBattery = readOnBattery()

  if not gpu.enabled then
    if status ~= "disabled" then
      status = "disabled"
      runtimeStatus = ""
      clearActiveData()
    end
    publishSnapshot("")
    return
  end

  -- Zero-wakeup rule: only runtime_status and power_state are read in the background.
  local rawRuntime = common.readTrimmed(gpu.runtimeStatusPath):lower()
  local rawPowerState = common.readTrimmed(gpu.powerStatePath)

  if rawRuntime == "" and rawPowerState == "" and not noctalia.fileExists(gpu.runtimeStatusPath) then
    discoverGpu(pciAddr)
    if not gpu.enabled then
      status = "disabled"
      runtimeStatus = ""
      publishSnapshot("")
      return
    end
    rawRuntime = common.readTrimmed(gpu.runtimeStatusPath):lower()
    rawPowerState = common.readTrimmed(gpu.powerStatePath)
  end

  runtimeStatus = rawRuntime
  local awake = pci.isCardAwake(rawRuntime, rawPowerState)
  local nextStatus = resolveStatus(rawRuntime, rawPowerState)
  local prevStatus = status
  status = nextStatus

  local clearedThisTick = false
  if wokeFromSleep then
    activeSinceMs = status == "active" and now or 0
    batteryActiveSinceMs = (status == "active" and onBattery) and now or 0
    notifiedThisEpisode = false
    batteryAlertActive = false
    resetInspectState()
    publishInspectData(0, true)
    clearedThisTick = true
  end

  if status == "active" then
    if prevStatus ~= "active" or activeSinceMs == 0 then
      activeSinceMs = now
      idleStreak = 0
      lastPidSig = nil
      lastProcVramMiB = nil
      pausedPidSig = ""
      pollingPaused = false
    end

    if onBattery then
      if batteryActiveSinceMs == 0 then
        batteryActiveSinceMs = now
        notifiedThisEpisode = false
      end
      local batElapsedMs = now - batteryActiveSinceMs
      local shouldAlert = alertMins > 0 and batElapsedMs >= (alertMins * 60000)
      batteryAlertActive = shouldAlert
      if shouldAlert and not notifiedThisEpisode then
        notifiedThisEpisode = true
        local name = displayGpuName()
        if name == "" then
          name = "dGPU"
        end
        noctalia.notify(
          noctalia.tr("notify.battery_title"),
          noctalia.tr("notify.battery_body", {
            gpu = name,
            duration = common.formatDuration(batElapsedMs),
          })
        )
      end
    else
      batteryActiveSinceMs = 0
      notifiedThisEpisode = false
      batteryAlertActive = false
    end

    publishSnapshot(rawPowerState)

    if allowInspect and panelOpen and awake then
      runInspect(forceFull == true, isManual == true)
    end
  else
    if not clearedThisTick and (prevStatus == "active" or activeSinceMs ~= 0 or batteryActiveSinceMs ~= 0 or metrics ~= nil or #processes > 0 or inFlight or pollingPaused or manualRefreshing) then
      clearActiveData()
    end
    publishSnapshot(rawPowerState)
  end
end

function update()
  poll(true, false)
end

function onConfigChanged()
  local _, _, _, pciAddr = readConfig()
  if pciAddr ~= lastPciSetting and panelOpen then
    poll(true, true)
  else
    poll(false, false)
  end
end

noctalia.state.watch("panelOpen", function(value)
  local isOpen = value == true
  if isOpen == panelOpen then
    return
  end
  panelOpen = isOpen

  local pollMs, panelPollMs = readConfig()
  applyInterval(pollMs, panelPollMs)

  if panelOpen then
    -- Re-read sysfs right away and run one full pass only if already active.
    idleStreak = 0
    pollingPaused = false
    poll(true, true, false)
  else
    -- Invalidate any pending inspection immediately when panel closes.
    reqId += 1
    inFlight = false
    manualRefreshing = false
    publishInspectData(nil, false)
  end
end)

noctalia.state.watch("refreshSeq", function(value)
  if type(value) ~= "number" or value <= lastRefreshSeq then
    return
  end
  lastRefreshSeq = value
  poll(true, true, true)
end)

-- Initial discovery and status read (never spawns subprocesses if suspended or closed).
poll(false, false)