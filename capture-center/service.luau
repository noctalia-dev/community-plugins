--!nonstrict
-- Capture Center - headless service, the single owner of detection.
--
-- Published state   noctalia.state["snapshot"] ->
--   {
--     ready  = bool,                -- false until the first PipeWire snapshot arrives
--     error  = string?,
--     camera = {
--       apps = { App },
--       devices = { { id, name, serial, description, path, state, heldDirectly } },
--       virtual = { ready, live, error?, id?, serial?, source? }?, -- with virtual_camera on
--     },
--     mic    = { apps = { App }, sources = { Source }, default = Source? },
--     screen = { apps = { App } },
--   }
--   App    = { key, name, binary?, pid?, icon, sources = { PipeWire node id } }
--   Source = { id, name, description, isDefault, volume (0-100)?, muted? }
--
-- Detection runs in capture_center.py (`monitor`), one long-lived process that watches
-- PipeWire with `pw-dump --monitor` and prints a compact snapshot line only when something
-- changes. Parsing the full graph is too heavy for a Luau callback, so the script does it.
-- The host terminates the process when this entry reloads or stops; a settings change
-- restarts this entry (no onConfigChanged), which restarts the helper with the new flags.
-- The helper reports its own errors and reconnects to PipeWire by itself; if the process
-- itself dies (killed, out of memory), a watchdog notices and starts a new one, so the
-- indicators never keep showing a stale state.

local actions = require("./lib/actions.luau")
local framing = require("./lib/framing.luau")

local current = nil

-- How often the watchdog checks that the helper is running, and how long a new helper
-- gets to appear in the process list before a check counts.
local WATCHDOG_MS = 15000
local START_GRACE_MS = 5000
local helperScript = (noctalia.pluginDir() or ".") .. "/capture_center.py"
local helperStartedAt = nil -- nil while no helper should be running
local checking = false

local KINDS = { "camera", "mic", "screen" }

local function log(msg)
  noctalia.log(`capture-center: {msg}`)
end

local function emptySnapshot()
  return {
    ready = false,
    camera = { apps = {}, devices = {} },
    mic = { apps = {}, sources = {} },
    screen = { apps = {} },
  }
end

local function ignoredSet()
  local set = {}
  local list = noctalia.getConfig("ignored_apps")
  for _, name in (if type(list) == "table" then list else {}) do
    local n = string.lower(noctalia.string.trim(tostring(name)))
    if n ~= "" then
      set[n] = true
    end
  end
  return set
end

local function withoutIgnored(apps, ignored)
  local kept = {}
  for _, app in apps or {} do
    local name = string.lower(app.name or "")
    local binary = string.lower(app.binary or "")
    if not ignored[name] and not ignored[binary] then
      table.insert(kept, app)
    end
  end
  return kept
end

local function publish(snap)
  local ignored = ignoredSet()
  for _, kind in KINDS do
    snap[kind] = snap[kind] or {}
    snap[kind].apps = withoutIgnored(snap[kind].apps, ignored)
  end
  current = snap
  noctalia.state.set("snapshot", snap)
end

-- Ends every screencast an app is sharing, or all of them when appKey is nil.
local function stopSharing(appKey)
  for _, app in current and current.screen.apps or {} do
    if appKey == nil or app.key == appKey then
      for _, id in app.sources do
        actions.stopScreenSource(id)
      end
    end
  end
end

-- ── Helper process ────────────────────────────────────────────────────────────

local function shellQuote(s)
  return "'" .. string.gsub(s, "'", "'\\''") .. "'"
end

local function onHelperLine(line)
  local decoded, err = noctalia.json.decode(line)
  if type(decoded) ~= "table" then
    log(`unreadable helper output: {err}`)
    return
  end
  if decoded.error ~= nil then
    local snap = emptySnapshot()
    snap.error = tostring(decoded.error)
    publish(snap)
    return
  end
  decoded.ready = true
  publish(decoded)
end

local function startHelper()
  for _, command in { "python3", "pw-dump" } do
    if not noctalia.commandExists(command) then
      local snap = emptySnapshot()
      snap.error = noctalia.tr("errors.missing_command", { command = command })
      publish(snap)
      return
    end
  end
  local cmd = `exec python3 -I {shellQuote(helperScript)} monitor`
  if noctalia.getConfig("scan_v4l2") ~= true then
    cmd ..= " --no-v4l2-scan"
  end
  -- The monitor runs the virtual camera helper, and turns the real camera on behind it
  -- only while something reads it.
  local framingPath = framing.path()
  if noctalia.getConfig("virtual_camera") == true and framingPath ~= nil then
    cmd ..= ` --virtual-camera {shellQuote(framingPath)}`
  end
  if not noctalia.runStream(cmd, onHelperLine) then
    local snap = emptySnapshot()
    snap.error = noctalia.tr("errors.monitor_failed")
    publish(snap)
    return
  end
  helperStartedAt = noctalia.nowMs()
end

local function onWatchdogResult(running)
  checking = false
  if running or helperStartedAt == nil or noctalia.nowMs() - helperStartedAt < START_GRACE_MS then
    return
  end
  log("helper is not running; restarting it")
  local snap = emptySnapshot()
  snap.error = noctalia.tr("errors.monitor_stopped")
  publish(snap)
  startHelper()
end

function update()
  if checking or helperStartedAt == nil or noctalia.nowMs() - helperStartedAt < START_GRACE_MS then
    return
  end
  checking = noctalia.processMatches(onWatchdogResult, helperScript, "monitor")
end

-- ── Lifecycle ─────────────────────────────────────────────────────────────────

-- noctalia msg plugin voltcrash/capture-center:service all <event>
function onIpc(event, _payload)
  if event == "toggle-mic-mute" then
    local source = current and current.mic.default
    if source ~= nil then
      actions.setMute(source.id, not source.muted)
    end
  elseif event == "stop-sharing" then
    stopSharing(nil)
  elseif event == "dump" then
    -- Writes the current snapshot to the Noctalia log, for bug reports.
    log(noctalia.json.encode(current) or "no snapshot")
  else
    log(`unknown IPC event '{event}'`)
  end
end

publish(emptySnapshot())
startHelper()
noctalia.setUpdateInterval(WATCHDOG_MS)
