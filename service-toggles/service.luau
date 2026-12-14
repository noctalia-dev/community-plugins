--!nonstrict
-- Runs the actions written by the panel exactly once, then publishes "result".
local common = require("./common.luau")
local VERBS = { start = true, stop = true, restart = true }
local current = noctalia.state.get("command")
local lastSeq = if type(current) == "table" and type(current.seq) == "number" then current.seq else 0

noctalia.state.watch("command", function(cmd)
  if type(cmd) ~= "table" or type(cmd.seq) ~= "number" or cmd.seq <= lastSeq then
    return
  end
  lastSeq = cmd.seq
  if not VERBS[cmd.verb] or (cmd.scope ~= "user" and cmd.scope ~= "system") then
    return
  end
  if type(cmd.unit) ~= "string" or cmd.unit == "" then
    return
  end
  local function done(ok)
    noctalia.state.set("result", { unit = cmd.unit, scope = cmd.scope, ok = ok, seq = noctalia.nowMs() })
  end
  local ok = noctalia.runAsync(common.actionArgv(cmd.scope, cmd.verb, cmd.unit), function(r)
    if r.exitCode ~= 0 then
      noctalia.notifyError(noctalia.tr("notify.failed", { verb = cmd.verb, unit = cmd.unit }), noctalia.string.trim(r.stderr))
    end
    done(r.exitCode == 0)
    -- long timeout: polkit waits here for fingerprint / password
  end, 60000)
  if not ok then
    noctalia.notifyError(noctalia.tr("notify.launch-failed"))
    done(false)
  end
end)
