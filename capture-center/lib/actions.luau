--!nonstrict
-- Device actions shared by the panel, the shortcut tile, and the service's IPC.
--
-- Every command runs as an argv array (no shell), and every target is a PipeWire object
-- id taken from the published snapshot. The service's `pw-dump --monitor` sees the result
-- and republishes the snapshot, so callers never patch state themselves.

local M = {}

local TIMEOUT_MS = 5000

local function run(argv, onDone)
  local started = noctalia.runAsync(argv, function(result)
    if result.exitCode ~= 0 then
      local detail = noctalia.string.trim(result.stderr ~= "" and result.stderr or result.stdout)
      noctalia.log(`capture-center: {table.concat(argv, " ")} failed ({result.exitCode}): {detail}`)
      noctalia.notifyError(noctalia.tr("errors.action_failed"), detail ~= "" and detail or nil)
    end
    if onDone then
      onDone(result.exitCode == 0)
    end
  end, TIMEOUT_MS)
  if not started and onDone then
    onDone(false) -- lets callers such as the volume slider leave their busy state
  end
end

local function nodeId(id)
  local n = tonumber(id)
  assert(n ~= nil and n >= 0 and n == math.floor(n), "capture-center: invalid PipeWire id")
  return tostring(n)
end

-- Mute or unmute a source node (the default microphone when id is nil).
function M.setMute(id, muted, onDone)
  local target = if id ~= nil then nodeId(id) else "@DEFAULT_AUDIO_SOURCE@"
  run({ "wpctl", "set-mute", target, muted and "1" or "0" }, onDone)
end

-- Volume in percent on the cubic scale wpctl and mixers use; capped at 100%.
function M.setVolume(id, percent, onDone)
  local target = if id ~= nil then nodeId(id) else "@DEFAULT_AUDIO_SOURCE@"
  local pct = math.clamp(math.floor((tonumber(percent) or 0) + 0.5), 0, 100)
  run({ "wpctl", "set-volume", target, `{pct}%` }, onDone)
end

function M.setDefaultSource(id, onDone)
  run({ "wpctl", "set-default", nodeId(id) }, onDone)
end

-- Ends a screen share by destroying the screencast stream node the app reads from.
-- The portal backend sees its stream go away and closes the session, which the app
-- reports as "sharing stopped".
function M.stopSharing(app)
  local script = (noctalia.pluginDir() or ".") .. "/capture_center.py"
  for _, stream in app.streams or {} do
    run({ "python3", "-I", script, "stop-sharing", nodeId(stream.id), nodeId(stream.serial) })
  end
end

return M
