--!nonstrict
local stream = {}

-- Runs one command at a time and hands over each JSON object it prints. runStream
-- has no exit callback or restart policy, so the managed shell waits and starts a
-- failed command again, and ends once its host is gone.
function stream.follow(command, onValue)
  return noctalia.runStream('P=$PPID; while kill -0 "$P" 2>/dev/null; do '
    .. command .. "; sleep 2; done", function(line)
    local ok, value = pcall(noctalia.json.decode, line)
    if ok and type(value) == "table" then onValue(value) end
  end)
end

return stream
