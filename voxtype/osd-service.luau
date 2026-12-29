--!nonstrict
-- Singleton: follow Voxtype, never open a microphone or run inference here.
local stream = require("./stream.luau")
local PANEL = "gabedunn/voxtype:osd"
local PANEL_RETRY_MS = 300
local PANEL_ATTEMPTS = 4
local SAMPLE_MS = 45
local STALE_MS = 200
local osdEnabled = noctalia.getConfig("osd_enabled") == true
local showRibbon = noctalia.getConfig("bar_visualizer") == true
local ribbonGainDb = showRibbon and noctalia.getConfig("ribbon_gain_db") or 0
local phase = "idle"
local desiredOpen = false
local wasOpen = false
local mayBeOpen = false
local dismissed = false
local closeRequested = false
local pending = false
local panelAttempts = 0
local panelRetryAt = 0

local function resetPanelRetry()
  panelAttempts, panelRetryAt = 0, 0
end

-- Serialize IPC. A successful panel-open only acknowledges the request; the panel reports when it actually opens.
local function syncPanel(opened, starting)
  local confirmedClosed = opened == false
  if opened == nil then opened = noctalia.state.get("osd_panel_open") == true end
  if opened then
    mayBeOpen = true
    if desiredOpen then
      dismissed = false
      resetPanelRetry()
    end
  elseif wasOpen or (confirmedClosed and not desiredOpen) then
    mayBeOpen = false
    if desiredOpen and not closeRequested and not noctalia.state.get("osd_panel_self_closing") then
      dismissed = true
    end
    closeRequested = false
  end
  wasOpen = opened
  if starting then dismissed = false end
  if not desiredOpen and mayBeOpen and panelRetryAt == 0 then
    panelRetryAt = noctalia.nowMs() + PANEL_RETRY_MS
  end

  if pending or (desiredOpen and (opened or dismissed)) or (not desiredOpen and not mayBeOpen) then return end
  local now = noctalia.nowMs()
  if now < panelRetryAt or panelAttempts > PANEL_ATTEMPTS then return end
  local verb = desiredOpen and "panel-open" or "panel-close"
  if panelAttempts == PANEL_ATTEMPTS then
    panelAttempts += 1
    noctalia.log("voxtype OSD: " .. verb .. " did not take effect after retries")
    return
  end

  local opening = desiredOpen
  panelAttempts += 1
  panelRetryAt = now + PANEL_RETRY_MS
  pending = noctalia.runAsync({ "noctalia", "msg", verb, PANEL }, function(result)
    pending = false
    if not opening then
      if result.exitCode == 0 then mayBeOpen = false else closeRequested = false end
    end
    syncPanel()
  end)
  if pending then
    if opening then mayBeOpen = true else closeRequested = wasOpen end
  end
end

local lastLevelAt = 0
local windowPeak = 0
local ribbon = showRibbon and table.create(7, 0) or nil
local previousLevel = noctalia.state.get("osd_level")
local levelEpoch = type(previousLevel) == "table" and previousLevel.epoch or 0

-- at=0 means no sample; epoch changes whenever consumers must discard their audio history.
local function clearLevel()
  lastLevelAt, windowPeak = 0, 0
  if ribbon then
    for i = 1, #ribbon do ribbon[i] = 0 end
  end
  levelEpoch += 1
  noctalia.state.set("osd_level", { value = 0, at = 0, epoch = levelEpoch })
end

local function setPhase(value)
  if value == phase then return end
  local capturing = stream.isCapturing(value)
  local changedCapture = capturing ~= stream.isCapturing(phase)
  if changedCapture then
    clearLevel()
    if showRibbon then noctalia.setUpdateInterval(capturing and 100 or PANEL_RETRY_MS) end
  end
  phase = value
  local starting = capturing and changedCapture
  if osdEnabled then
    local open = capturing or phase == "transcribing"
    if open ~= desiredOpen or starting then resetPanelRetry() end
    desiredOpen = open
  end
  noctalia.state.set("osd_phase", phase)
  if osdEnabled then syncPanel(nil, starting) end
end

local bridgeConnected = false

local function onAudio(frame)
  if frame.status ~= nil then
    if frame.status == "connected" then
      bridgeConnected = true
    elseif frame.status == "disconnected" then
      bridgeConnected = false
      if lastLevelAt ~= 0 then clearLevel() end
    end
    return
  end
  if not bridgeConnected or not stream.isCapturing(phase) or type(frame.peak) ~= "number" then return end
  local now = noctalia.nowMs()
  if lastLevelAt ~= 0 and (now < lastLevelAt or now - lastLevelAt >= STALE_MS) then clearLevel() end
  windowPeak = math.max(windowPeak, frame.peak)
  if now - lastLevelAt < SAMPLE_MS then return end

  if ribbon then
    local peakDb = windowPeak > 0 and 20 * math.log10(windowPeak) or -math.huge
    local position = math.clamp((peakDb + ribbonGainDb + 52) / 52, 0, 1)
    local smoothed = math.max(position ^ 3, ribbon[#ribbon] * 0.65)
    for i = 1, #ribbon - 1 do ribbon[i] = ribbon[i + 1] end
    ribbon[#ribbon] = smoothed
  end
  -- Match Voxtype's waveform: linear peak amplitude with visual gain 10.
  local level = math.clamp(windowPeak * 10, 0, 1)
  lastLevelAt, windowPeak = now, 0
  noctalia.state.set("osd_level", { value = level, at = now, epoch = levelEpoch, ribbon = ribbon })
end

clearLevel()
noctalia.state.set("osd_phase", phase)

local retryStatus, retryAudio
if osdEnabled then
  noctalia.state.watch("osd_panel_open", syncPanel)
end
if osdEnabled or showRibbon then
  noctalia.setUpdateInterval(PANEL_RETRY_MS)
  if not noctalia.commandExists("voxtype") then
    setPhase("unavailable")
    noctalia.log("voxtype: voxtype is unavailable")
  else
    local lastStatusFailureAt = 0
    retryStatus = stream.status(false, function(status)
      setPhase(status.class)
    end, function(reason)
      setPhase("unavailable")
      local now = noctalia.nowMs()
      if lastStatusFailureAt == 0 or now - lastStatusFailureAt > 10000 then
        noctalia.log("voxtype: status watcher " .. reason .. "; retrying")
      end
      lastStatusFailureAt = now
    end)
    if noctalia.commandExists("voxtype-audio-bridge") then
      retryAudio = stream.follow("voxtype-audio-bridge", onAudio, function()
        bridgeConnected = false
        if lastLevelAt ~= 0 then clearLevel() end
      end)
    else
      noctalia.log("voxtype: install voxtype-audio-bridge for live levels")
    end
  end
else
  noctalia.setUpdateInterval(1000)
end

function update()
  if retryStatus then retryStatus() end
  if retryAudio then retryAudio() end
  if showRibbon and lastLevelAt ~= 0 then
    local age = noctalia.nowMs() - lastLevelAt
    if age < 0 or age >= STALE_MS then clearLevel() end
  end
  if osdEnabled then syncPanel() end
end
