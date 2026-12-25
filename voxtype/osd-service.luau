--!nonstrict
-- Singleton: follow Voxtype, never open a microphone or run inference here.
local stream = require("./stream.luau")
local PANEL = "gabedunn/voxtype:osd"
local PANEL_RETRY_MS = 300
local PANEL_ATTEMPTS = 4
local enabled = noctalia.getConfig("osd_enabled") == true
local phase = "idle"
local desiredOpen = false
local wasOpen = false
local mayBeOpen = false
local pending = false
local panelAttempts = 0
local panelRetryAt = 0

local function resetPanelRetry()
  panelAttempts, panelRetryAt = 0, 0
end

-- Serialize IPC. A successful panel-open only acknowledges the request; the panel reports when it actually opens.
local function syncPanel()
  local opened = noctalia.state.get("osd_panel_open") == true
  if opened then mayBeOpen = true end
  if desiredOpen and (opened or wasOpen) then resetPanelRetry() end
  wasOpen = opened

  if pending or (desiredOpen and opened) or (not desiredOpen and not mayBeOpen) then return end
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
    if not opening and result.exitCode == 0 then mayBeOpen = false end
    syncPanel()
  end)
  if opening and pending then mayBeOpen = true end
end

local lastLevelAt = 0
local previousLevel = noctalia.state.get("osd_level")
local levelEpoch = type(previousLevel) == "table" and previousLevel.epoch or 0

-- at=0 means no sample; epoch changes whenever consumers must discard their audio history.
local function clearLevel()
  lastLevelAt = 0
  levelEpoch += 1
  noctalia.state.set("osd_level", { value = 0, at = 0, epoch = levelEpoch })
end

local function isCapturing(value)
  return value == "recording" or value == "streaming"
end

local function setPhase(value)
  if value == phase then return end
  local capturing = isCapturing(value)
  local changedCapture = capturing ~= isCapturing(phase)
  if changedCapture then clearLevel() end
  phase = value
  noctalia.state.set("osd_phase", phase)
  local open = capturing or phase == "transcribing"
  if open ~= desiredOpen or (capturing and changedCapture) then resetPanelRetry() end
  desiredOpen = open
  syncPanel()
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
  if not bridgeConnected or not isCapturing(phase) or type(frame.peak) ~= "number" then return end
  local now = noctalia.nowMs()
  if now >= lastLevelAt and now - lastLevelAt < 45 then return end
  lastLevelAt = now
  -- Match Voxtype's waveform: linear peak amplitude with visual gain 10.
  local level = math.clamp(frame.peak * 10, 0, 1)
  noctalia.state.set("osd_level", { value = level, at = now, epoch = levelEpoch })
end

clearLevel()
noctalia.state.set("osd_phase", phase)

local retryStatus, retryAudio
if enabled then
  noctalia.setUpdateInterval(PANEL_RETRY_MS)
  noctalia.state.watch("osd_panel_open", syncPanel)
  if not noctalia.commandExists("voxtype") then
    setPhase("unavailable")
    noctalia.log("voxtype OSD: voxtype is unavailable")
  else
    local lastStatusFailureAt = 0
    retryStatus = stream.status(false, function(status)
      setPhase(status.class)
    end, function(reason)
      setPhase("unavailable")
      local now = noctalia.nowMs()
      if lastStatusFailureAt == 0 or now - lastStatusFailureAt > 10000 then
        noctalia.log("voxtype OSD: status watcher " .. reason .. "; retrying")
      end
      lastStatusFailureAt = now
    end)
    if noctalia.commandExists("voxtype-audio-bridge") then
      retryAudio = stream.follow("voxtype-audio-bridge", onAudio, function()
        bridgeConnected = false
        if lastLevelAt ~= 0 then clearLevel() end
      end)
    else
      noctalia.log("voxtype OSD: install voxtype-audio-bridge for live sound bars")
    end
  end
end

function update()
  if retryStatus then retryStatus() end
  if retryAudio then retryAudio() end
  if enabled then syncPanel() end
end
