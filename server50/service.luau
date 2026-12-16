--!nonstrict
-- server-metrics / service.luau
-- Polls the remote host over SSH and publishes one snapshot into noctalia.state
-- for the bar widget (and anything else that wants to read it).

local SNAPSHOT = "server-metrics.snapshot"
local REFRESH = "server-metrics.refresh"

local busy = false
local startedAt = 0
local lastOk = nil
local lastError = nil

-- ── helpers ────────────────────────────────────────────────────────────────

local function cfg(key, fallback)
  local value = noctalia.getConfig(key)
  if value == nil then
    return fallback
  end
  return value
end

local function host()
  local value = tostring(cfg("ssh_host", "myserver"))
  if value == "" then
    return "myserver"
  end
  return value
end

local function script()
  local value = tostring(cfg("remote_script", "/usr/local/bin/server-metrics.sh"))
  if value == "" then
    return "/usr/local/bin/server-metrics.sh"
  end
  return value
end

local function pollMs()
  local seconds = tonumber(cfg("poll_seconds", 10)) or 10
  if seconds < 3 then
    seconds = 3
  end
  return math.floor(seconds * 1000)
end

-- Single-quote for /bin/sh. Hosts and paths come from settings, so never
-- interpolate them raw.
local function shq(value)
  local text = tostring(value)
  return "'" .. text:gsub("'", "'\\''") .. "'"
end

local function publish(snapshot)
  noctalia.state.set(SNAPSHOT, snapshot)
end

local function publishError(message)
  lastError = message
  publish({
    ok = false,
    error = message,
    ts = noctalia.nowMs(),
    last_ok_ts = lastOk,
  })
end

-- ── polling ────────────────────────────────────────────────────────────────

local function poll()
  if busy then
    return
  end
  busy = true
  startedAt = noctalia.nowMs()

  local cmd = table.concat({
    "ssh -o BatchMode=yes -o ConnectTimeout=5 -o ServerAliveInterval=0",
    shq(host()),
    shq(script()),
  }, " ")

  local accepted = noctalia.runAsync(cmd, function(result)
    busy = false

    if result == nil then
      publishError("no result")
      return
    end
    if result.timedOut then
      publishError("timeout")
      return
    end
    if (result.exitCode or 99) ~= 0 then
      local stderr = tostring(result.stderr or ""):gsub("%s+$", "")
      publishError(stderr ~= "" and stderr or ("exit " .. tostring(result.exitCode)))
      return
    end

    local raw = tostring(result.stdout or "")
    local ok, data = pcall(noctalia.json.decode, raw)
    if not ok or type(data) ~= "table" then
      publishError("invalid JSON")
      return
    end

    data.ok = true
    data.error = nil
    data.fetched_at = noctalia.nowMs()
    data.last_ok_ts = data.ts
    lastOk = data.ts
    lastError = nil
    publish(data)
  end)

  if not accepted then
    busy = false
    publishError("could not start ssh")
  end
end

-- ── state in / out ─────────────────────────────────────────────────────────

noctalia.state.watch(REFRESH, function()
  poll()
end)

local function timeoutGuard()
  if busy and noctalia.nowMs() - startedAt > math.max(15000, pollMs() * 2) then
    busy = false
    publishError("timeout")
  end
end

-- ── lifecycle ──────────────────────────────────────────────────────────────

function update()
  timeoutGuard()
  poll()
end

function onConfigChanged()
  poll() -- interval changes are applied by the host on the next tick
end

function onResume()
  poll()
end

function onExit()
  -- Nothing is spawned detached, so there is no orphan to clean up.
end

noctalia.setUpdateInterval(pollMs())
poll()
