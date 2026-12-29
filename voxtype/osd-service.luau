--!nonstrict
-- Singleton: follow Voxtype, never open a microphone or run inference here.
local level = require("./level.luau")
local stream = require("./stream.luau")
local meetings = require("./meeting.luau")
local PANEL = "gabedunn/voxtype:osd"
local enabled = noctalia.getConfig("osd_enabled") == true
local showFor = noctalia.getConfig("osd_show_for") or "both"
local showDictation = showFor ~= "meetings"
local showMeetings = showFor ~= "dictation"
local DICTATION_CLASSES = { idle = true, recording = true, streaming = true, transcribing = true, stopped = true }
local MEETING_PHASES = { recording = "meeting", paused = "meeting_paused", finalizing = "transcribing" }
local dictation = "idle"
local meeting = nil
local phase = "idle"
local desiredOpen = false
local appliedOpen = false
local pending = false
local lastLevelAt = 0

-- One per microphone or track: each has its own noise and loudness.
local meters = {}
local function meter(name, peak)
  meters[name] = meters[name] or level.new()
  return meters[name](peak)
end

-- Serialize IPC so a very short recording cannot leave a late panel-open behind.
local function syncPanel()
  if pending or desiredOpen == appliedOpen then return end
  pending = true
  local opening = desiredOpen
  local accepted = noctalia.runAsync({ "noctalia", "msg", opening and "panel-open" or "panel-close", PANEL }, function(result)
    pending = false
    if result.exitCode == 0 then
      appliedOpen = opening
      syncPanel()
    end
  end)
  if not accepted then pending = false end
end

local function refresh()
  local value = showDictation and dictation or "idle"
  if meetings.shown(meeting, dictation, showDictation) then value = MEETING_PHASES[meeting.status] end
  if value ~= phase then meters = {} end
  phase = value
  noctalia.state.set("osd_phase", phase)
  desiredOpen = phase ~= "idle" and phase ~= "stopped"
  syncPanel()
end

local function publishLevel(value)
  local now = noctalia.nowMs()
  if now - lastLevelAt < 45 then return end
  lastLevelAt = now
  noctalia.state.set("osd_level", { value = value, at = now })
end

-- The peak of a meeting track covers 100 ms, and the meter expects one every 10 ms.
local function trackLevel(name, dbfs)
  local peak = 10 ^ ((tonumber(dbfs) or -100) / 20)
  local value = 0
  for _ = 1, 10 do value = meter(name, peak) end
  return value
end

noctalia.state.set("osd_phase", "idle")
noctalia.state.set("osd_level", 0)

if enabled then
  if not noctalia.commandExists("voxtype") then
    noctalia.log("voxtype OSD: voxtype is unavailable")
  else
    stream.follow("voxtype status --follow --format json", function(status)
      if not DICTATION_CLASSES[status.class] then return end
      dictation = status.class
      if dictation == "stopped" then meeting = nil end
      refresh()
    end)
    if showMeetings then
      meetings.follow(function(current)
        meeting = current
        refresh()
      end, function(levels)
        if phase ~= "meeting" then return end
        publishLevel(math.max(trackLevel("mic", levels.mic_peak), trackLevel("loopback", levels.loopback_peak)))
      end)
    end
    if showDictation and not noctalia.commandExists("voxtype-audio-bridge") then
      noctalia.log("voxtype OSD: install voxtype-audio-bridge for live sound bars")
    elseif showDictation then
      stream.follow("voxtype-audio-bridge", function(frame)
        if frame.status == "disconnected" then
          noctalia.state.set("osd_level", 0)
          return
        end
        if phase ~= "recording" and phase ~= "streaming" then return end
        publishLevel(meter("dictation", tonumber(frame.peak) or 0))
      end)
    end
  end
end

-- The panel closes itself. A panel-close from here could land after a reloaded service
-- has opened it again, and leave a meeting without its overlay.
function onExit(_signal, _reason)
  noctalia.state.set("osd_phase", "idle")
end
