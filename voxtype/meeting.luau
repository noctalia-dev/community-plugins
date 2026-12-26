--!nonstrict
-- Follows the state of the meeting Voxtype is recording, if any.
local stream = require("./stream.luau")
local meeting = {}

local ACTIVE = { recording = true, paused = true, finalizing = true }

local function parseUtc(value)
  if type(value) ~= "string" then return nil end
  local year, month, day, hour, min, sec = value:match("^(%d+)-(%d+)-(%d+)T(%d+):(%d+):(%d+)")
  return year and os.time({ year = year, month = month, day = day, hour = hour, min = min, sec = sec })
end

-- Whether to show the meeting instead of dictation. Dictating during a meeting shows
-- the dictation until it is done.
function meeting.shown(current, dictation, showDictation)
  return current ~= nil and (dictation == "idle" or not showDictation)
end

-- Calls onChange({ status, startedAt }) for a meeting in progress and onChange(nil)
-- without one. startedAt is in seconds since the epoch. With onLevels, also hands
-- over the levels of both tracks, about ten times a second.
function meeting.follow(onChange, onLevels)
  local current = nil
  -- Voxtype before 1.3 cannot do this: stop instead of retrying. The first event carries
  -- the whole transcript: it is not needed here, and in a long meeting it exceeds the
  -- longest line Noctalia accepts.
  local command = "voxtype meeting watch --help >/dev/null 2>&1 || exit; voxtype meeting watch --json"
    .. (onLevels and " --levels" or "")
    .. [[ | sed -u 's/"segments":.*"recording_notice":/"recording_notice":/']]
  return stream.follow(command, function(event)
    if event.event == "levels" and onLevels then onLevels(event) end
    if event.event ~= "hello" and event.event ~= "status" then return end
    if event.status == "summarizing" then return end -- about a meeting that already ended
    if ACTIVE[event.status] then
      local startedAt = parseUtc(event.started_at) or (current and current.startedAt) or os.time()
      current = { status = event.status, startedAt = startedAt }
    else
      current = nil
    end
    onChange(current)
  end)
end

return meeting
