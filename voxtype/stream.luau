--!nonstrict
local stream = {}

function stream.follow(command, onValue, onFailure)
  -- Prefix child output to reserve the exit marker, and cap lines below the host's stream buffer limit.
  local loop = 'P=$PPID; while kill -0 "$P" 2>/dev/null; do '
    .. command .. [[ | while IFS= read -r line || [ -n "$line" ]; do
      if [ "${#line}" -le 8192 ]; then printf 'data:%s\n' "$line"; fi
    done; printf 'voxtype-child-exited\n'; sleep 2; done]]
  local function onLine(line)
    if line == "voxtype-child-exited" then
      onFailure("exited")
    elseif line:sub(1, 5) == "data:" then
      local ok, value = pcall(noctalia.json.decode, line:sub(6))
      if ok and type(value) == "table" then onValue(value) end
    end
  end

  local retryAt = 0
  local function retry()
    if retryAt == nil then return end
    local now = noctalia.nowMs()
    if now < retryAt then return end
    if noctalia.runStream(loop, onLine) then
      retryAt = nil
    else
      retryAt = now + 2000
      onFailure("rejected")
    end
  end
  retry()
  return retry
end

local classes = { idle = true, recording = true, streaming = true, transcribing = true, stopped = true }

function stream.isCapturing(phase)
  return phase == "recording" or phase == "streaming"
end

function stream.status(extended, onStatus, onFailure)
  local command = "voxtype status --follow --format json"
  if extended then command ..= " --extended" end
  return stream.follow(command, function(status)
    if classes[status.class] then onStatus(status) end
  end, onFailure)
end

return stream
