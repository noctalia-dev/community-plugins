--!nonstrict
-- Headless service: owns the Python bridge and republishes its snapshots.

local common = require("./lib/common.luau")
local tr = noctalia.tr

local STALE_SECONDS = 20

local bridge = noctalia.pluginDir() .. "/bridge/main.py"
local dataDir = noctalia.pluginDataDir()

local lastLine = 0
local running = false
local lastStatus = nil
-- Each start() bumps the generation; lines from a replaced bridge are ignored.
local generation = 0
local exitedAt = 0
local lastOutput = ""

local function now()
  return tonumber(noctalia.formatTime("%s")) or 0
end

local function quote(value)
  return "'" .. value:gsub("'", "'\\''") .. "'"
end

local function publish(snapshot)
  noctalia.state.set(common.STATE_KEY, snapshot)
end

local function onStatusChange(snapshot)
  local status = snapshot.status
  if status == lastStatus then
    return
  end
  -- StreamKit tokens cannot be refreshed; offer a one-click re-authorization
  -- instead of silently going dark.
  if status == "auth_required" and snapshot.message == "expired" then
    noctalia.notify(tr("title"), tr("auth.expired"), {
      actions = { { id = "authorize", label = tr("auth.button") } },
      onAction = "onNotificationAction",
    })
  end
  lastStatus = status
end

local function onExit(code)
  running = false
  exitedAt = now()
  -- Keep showing the error (with its restart button) until a retry succeeds.
  local snapshot = common.emptySnapshot("error")
  snapshot.message = lastOutput ~= "" and lastOutput or `bridge exited with code {code}`
  noctalia.log(`discord: bridge exited with code {code}`)
  publish(snapshot)
  onStatusChange(snapshot)
end

local function onLine(line)
  lastLine = now()
  local event = noctalia.json.decode(line)
  if type(event) ~= "table" then
    -- Anything that isn't JSON is the bridge's stderr: log it, and keep the
    -- last line as the error message in case the bridge exits.
    if line ~= "" then
      lastOutput = line
      noctalia.log("discord: " .. line)
    end
    return
  end
  if event.type == "exit" then
    onExit(event.code)
  elseif event.type == "snapshot" then
    event.type = nil
    publish(event)
    onStatusChange(event)
  end
end

local function start()
  if not noctalia.commandExists("python3") then
    publish(common.emptySnapshot("error"))
    noctalia.log("discord: python3 not found on PATH")
    return
  end
  if dataDir == nil then
    publish(common.emptySnapshot("error"))
    noctalia.log("discord: no plugin data directory")
    return
  end
  generation += 1
  local current = generation
  lastOutput = ""
  -- A fresh bridge takes over the instance lock and stops any stale one.
  -- stderr is merged into the stream, and the shell reports the exit code
  -- because runStream has no exit callback.
  local command = "python3 -B " .. quote(bridge) .. " daemon " .. quote(dataDir)
    .. " 2>&1; echo '{\"type\":\"exit\",\"code\":'$?'}'"
  running = noctalia.runStream(command, function(line)
    if current == generation then
      onLine(line)
    end
  end)
  lastLine = now()
  if not running then
    exitedAt = now()
    publish(common.emptySnapshot("error"))
  end
end

function onNotificationAction(id)
  if id == "authorize" then
    common.send("authorize")
  end
end

function onIpc(event, payload)
  if event == "dump" then
    local snapshot = common.snapshot()
    noctalia.log("discord: " .. (noctalia.json.encode({
      status = snapshot.status,
      message = snapshot.message,
      call = snapshot.call,
      participants = #(snapshot.participants or {}),
      voice = snapshot.voice,
      connection = snapshot.connection,
    }) or "?"))
  elseif event == "restart" then
    start()
  else
    -- Everything else is forwarded verbatim, e.g.
    --   noctalia msg plugin mouizahmed/discord-voice-controls:bridge all toggle_mute
    local args = nil
    if type(payload) == "string" and payload ~= "" then
      local decoded = noctalia.json.decode(payload)
      args = type(decoded) == "table" and decoded or { value = tonumber(payload) or payload }
    end
    common.send(event, args)
  end
end

function onResume()
  common.send("refresh")
end

function update()
  if running and now() - lastLine > STALE_SECONDS then
    noctalia.log("discord: bridge silent, restarting")
    start()
  elseif not running and now() - exitedAt >= STALE_SECONDS then
    start()
  end
end

local lastRestartRequest = noctalia.state.get(common.RESTART_KEY)
noctalia.state.watch(common.RESTART_KEY, function(value)
  if value ~= nil and value ~= lastRestartRequest then
    lastRestartRequest = value
    start()
  end
end)

publish(common.emptySnapshot("starting"))
noctalia.setUpdateInterval(5000)
start()
