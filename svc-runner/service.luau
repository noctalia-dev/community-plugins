--!nonstrict
-- Service entry: the only part of the plugin that runs `svc`.
--
-- State comes from `svc ls --json`, run once on load, when the panel opens,
-- after each action, and whenever svc-runner's on-change hook fires. The hook
-- is a small script this entry writes to svc-runner's on-change.d folder: the
-- systemd unit of every service runs it on start and stop, and it forwards
-- the event here with `noctalia msg`. So nothing polls while services are
-- quiet; the only repeated check is a short re-read while a service is still
-- starting or stopping.
--
-- Shared state (noctalia.state):
--   svc_runner.state   { available, error, services, busy, updatedAt }
--   svc_runner.logs    { name, text, error, loading }
--   svc_runner.action  { items = { { op, name, ..., nonce } } }  written by the panel;
--                      each item is handled once, in nonce order

local STATE_KEY = "svc_runner.state"
local LOGS_KEY = "svc_runner.logs"
local ACTION_KEY = "svc_runner.action"

local HOOK_NAME = "noctalia"
local HOOK_SCRIPT = [[#!/bin/sh
# Written by the Noctalia plugin hb-hello/svc-runner, which deletes it when the
# plugin is disabled or uninstalled. svc-runner runs it as `HOOK EVENT NAME`
# whenever a service changes; it tells the plugin to refresh.
exec noctalia msg plugin hb-hello/svc-runner:service all refresh \
  "$1 $2 ${SERVICE_RESULT:-} ${EXIT_STATUS:-}" >/dev/null 2>&1
]]

local CMD_TIMEOUT = 15000
local START_TIMEOUT = 60000 -- the most runAsync allows; `pre` commands can take longer
local LOG_LINES = "150"

local state = {
  available = noctalia.commandExists("svc"),
  error = nil,
  services = {},
  busy = {}, -- name -> "start" | "stop" | "restart" | "add" | "remove"
  updatedAt = 0,
}
local logs = { name = "", text = "", error = nil, loading = false }

local refreshing = false
local refreshAgain = false
local recheckAt = nil -- nowMs at which to re-read while a service is in transition
local recheckDelay = 700

local function trim(s)
  return noctalia.string.trim(tostring(s or ""))
end

local function publish()
  state.updatedAt = noctalia.nowMs()
  noctalia.state.set(STATE_KEY, state)
end

local function publishLogs()
  noctalia.state.set(LOGS_KEY, logs)
end

-- svc prefixes its errors with "svc: "; the toast title already says which plugin.
local function errorText(result)
  local text = trim(result and result.stderr)
  if text == "" then text = trim(result and result.stdout) end
  text = text:gsub("^svc: ", ""):gsub("\nsvc: ", "\n")
  if result and result.timedOut then
    text = noctalia.tr("notify.timed_out")
  end
  return text ~= "" and text or noctalia.tr("notify.unknown_error")
end

-- ── on-change hook ───────────────────────────────────────────────────────────

-- The same folder svc uses: next to its config file.
local function hooksDir()
  local cfg = noctalia.getenv("SVC_RUNNER_CONFIG")
  if cfg and cfg ~= "" then
    local parent = noctalia.expandPath(cfg):match("^(.*)/[^/]*$") or "."
    return parent .. "/on-change.d"
  end
  local base = noctalia.getenv("XDG_CONFIG_HOME")
  if not base or base == "" then base = "~/.config" end
  return noctalia.expandPath(base) .. "/svc-runner/on-change.d"
end

local function hookPath()
  return hooksDir() .. "/" .. HOOK_NAME
end

local function installHook()
  local path = hookPath()
  if noctalia.readFile(path) ~= HOOK_SCRIPT then
    local ok, err = noctalia.mkdirAll(hooksDir())
    if ok then ok, err = noctalia.writeFile(path, HOOK_SCRIPT) end
    if not ok then
      noctalia.log("svc-runner: could not write " .. path .. ": " .. tostring(err))
      return
    end
  end
  noctalia.runAsync({ "chmod", "755", path })
end

-- ── reading state ────────────────────────────────────────────────────────────

local function inTransition()
  for _, s in ipairs(state.services) do
    if s.state == "starting" or s.state == "stopping" then return true end
  end
  return false
end

local refresh

local function onList(result)
  refreshing = false
  if result.exitCode == 0 then
    local decoded, err = noctalia.json.decode(result.stdout)
    if type(decoded) == "table" then
      state.services = decoded
      state.error = nil
    else
      state.error = "svc ls --json: " .. tostring(err)
    end
  else
    state.error = errorText(result)
  end

  -- A hook fires while its unit is still starting or stopping; look again
  -- shortly, backing off for slow `pre` commands.
  if inTransition() then
    recheckAt = noctalia.nowMs() + recheckDelay
    recheckDelay = math.min(recheckDelay * 2, 5000)
  else
    recheckAt = nil
    recheckDelay = 700
  end
  publish()

  if refreshAgain then
    refreshAgain = false
    refresh()
  end
end

refresh = function()
  state.available = noctalia.commandExists("svc")
  if not state.available then
    state.services = {}
    state.error = nil
    publish()
    return
  end
  if refreshing then
    refreshAgain = true -- coalesce: one more read after the current one
    return
  end
  refreshing = true
  local started = noctalia.runAsync({ "svc", "ls", "--json" }, onList, CMD_TIMEOUT)
  if not started then
    refreshing = false
    state.error = noctalia.tr("notify.unknown_error")
    publish()
  end
end

local function fetchLogs(name)
  logs = { name = name, text = logs.name == name and logs.text or "", error = nil, loading = true }
  publishLogs()
  noctalia.runAsync({ "svc", "logs", "-n", LOG_LINES, "--", name }, function(result)
    if logs.name ~= name then return end -- the panel moved on to another service
    logs.loading = false
    if result.exitCode == 0 then
      logs.text = trim(result.stdout)
      logs.error = nil
    else
      logs.error = errorText(result)
    end
    publishLogs()
  end, CMD_TIMEOUT)
end

-- ── actions ──────────────────────────────────────────────────────────────────

local function run(op, name, argv, timeout)
  if name ~= "" then state.busy[name] = op end
  publish()
  noctalia.runAsync(argv, function(result)
    if name ~= "" then state.busy[name] = nil end
    if result.exitCode ~= 0 then
      local title = name ~= "" and noctalia.tr("notify.action_failed", { op = op, name = name })
        or noctalia.tr("notify.action_failed_all", { op = op })
      noctalia.notifyError(title, errorText(result))
    end
    refresh()
    if logs.name ~= "" and (logs.name == name or name == "") then fetchLogs(logs.name) end
  end, timeout or CMD_TIMEOUT)
end

local function handleAction(a)
  if type(a) ~= "table" then return end
  local op, name = a.op, tostring(a.name or "")
  if op == "start" or op == "stop" or op == "restart" then
    run(op, name, { "svc", op, "--", name }, op == "stop" and CMD_TIMEOUT or START_TIMEOUT)
  elseif op == "stop_all" then
    run("stop", "", { "svc", "stop", "--all" })
  elseif op == "remove" then
    run("remove", name, { "svc", "rm", "--", name })
  elseif op == "add" then
    local argv = { "svc", "add" }
    local dir = trim(a.dir)
    if dir ~= "" then
      table.insert(argv, "-d")
      table.insert(argv, dir)
    end
    table.insert(argv, "--")
    table.insert(argv, name)
    table.insert(argv, tostring(a.cmd or ""))
    run("add", name, argv)
  elseif op == "logs" then
    if name == "" then
      logs = { name = "", text = "", error = nil, loading = false }
      publishLogs()
    else
      fetchLogs(name)
    end
  elseif op == "refresh" then
    installHook() -- in case the folder was cleared while the plugin ran
    refresh()
  end
end

-- Skip whatever was queued before this entry (re)loaded.
local function newestNonce(value)
  local newest = 0
  if type(value) == "table" and type(value.items) == "table" then
    for _, a in ipairs(value.items) do
      if type(a) == "table" and type(a.nonce) == "number" then newest = math.max(newest, a.nonce) end
    end
  end
  return newest
end
local lastNonce = newestNonce(noctalia.state.get(ACTION_KEY))

noctalia.state.watch(ACTION_KEY, function(value)
  if type(value) ~= "table" or type(value.items) ~= "table" then return end
  for _, a in ipairs(value.items) do
    if type(a) == "table" and type(a.nonce) == "number" and a.nonce > lastNonce then
      lastNonce = a.nonce
      handleAction(a)
    end
  end
end)

-- ── host callbacks ───────────────────────────────────────────────────────────

-- From the hook: payload is "EVENT NAME SERVICE_RESULT EXIT_STATUS".
function onIpc(event, payload)
  if event ~= "refresh" then return end
  refresh()

  local parts = string.split(trim(payload), " ")
  local ev, name = parts[1] or "", parts[2] or ""
  if name ~= "" and logs.name == name then fetchLogs(name) end

  -- A failure caused by a click here is already reported by run().
  if ev == "failed" and name ~= "" and state.busy[name] == nil
    and noctalia.getConfig("notify_failures") ~= false then
    local detail = trim((parts[3] or "") .. " " .. (parts[4] or ""))
    noctalia.notifyError(noctalia.tr("notify.service_failed", { name = name }),
      detail ~= "" and noctalia.tr("notify.service_failed_detail", { detail = detail }) or nil)
  end
end

function update()
  if recheckAt and noctalia.nowMs() >= recheckAt then
    recheckAt = nil
    refresh()
  end
end

function onExit(_signal, reason)
  -- Without the plugin, the hook would only call a `noctalia msg` nobody answers.
  if reason == "disable" or reason == "uninstall" then
    noctalia.removeFile(hookPath())
  end
end

noctalia.setUpdateInterval(500)
installHook()
publishLogs()
refresh()
