--!nonstrict
-- Capture Center - headless service, the single owner of detection.
--
-- Published state   noctalia.state["snapshot"] ->
--   {
--     ready  = bool,                -- false until the first PipeWire snapshot arrives
--     error  = string?,
--     camera = { apps = { App }, devices = { { id, serial, description, path, state } } },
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

local actions = require("./lib/actions.luau")

-- An app must hold a device this long before it triggers a notification, so a browser
-- probing devices on page load stays quiet.
local NOTIFY_GRACE_MS = 1500
-- Everything already in use when the service starts is the baseline, not news.
local BASELINE_MS = 3000

local startedAt = noctalia.nowMs()
local current = nil
local pending = {} -- "<kind>|<app key>" -> first seen (ms)
local notified = {} -- "<kind>|<app key>" -> true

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

-- ── Notifications ─────────────────────────────────────────────────────────────

local function stopSharing(appKey)
  for _, app in current and current.screen.apps or {} do
    if appKey == nil or app.key == appKey then
      for _, id in app.sources do
        actions.stopScreenSource(id)
      end
    end
  end
end

function onNotificationAction(id, context)
  if id == "stop" then
    stopSharing(tostring(context))
  end
end

local function notifyStart(kind, app)
  if kind == "screen" then
    noctalia.notify(noctalia.tr("notify.screen", { app = app.name }), nil, {
      actions = { { id = "stop", label = noctalia.tr("panel.stop_sharing") } },
      onAction = "onNotificationAction",
      context = app.key,
    })
  else
    noctalia.notify(noctalia.tr(`notify.{kind}`, { app = app.name }))
  end
end

local function trackNotifications(now)
  if current == nil or not current.ready then
    return
  end
  local present = {}
  for _, kind in KINDS do
    for _, app in current[kind].apps do
      local k = `{kind}|{app.key}`
      present[k] = { kind = kind, app = app }
      if not notified[k] and pending[k] == nil then
        pending[k] = now
      end
    end
  end
  for k in pending do
    if present[k] == nil then
      pending[k] = nil
    end
  end
  for k in notified do
    if present[k] == nil then
      notified[k] = nil
    end
  end

  local baseline = now - startedAt < BASELINE_MS
  local enabled = noctalia.getConfig("notify_on_use") == true
  for k, since in pending do
    if baseline or now - since >= NOTIFY_GRACE_MS then
      pending[k] = nil
      notified[k] = true
      if enabled and not baseline then
        notifyStart(present[k].kind, present[k].app)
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
  trackNotifications(noctalia.nowMs())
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
  local script = (noctalia.pluginDir() or ".") .. "/capture_center.py"
  local cmd = `exec python3 -I {shellQuote(script)} monitor`
  if noctalia.getConfig("scan_v4l2") ~= true then
    cmd ..= " --no-v4l2-scan"
  end
  if not noctalia.runStream(cmd, onHelperLine) then
    local snap = emptySnapshot()
    snap.error = noctalia.tr("errors.monitor_failed")
    publish(snap)
  end
end

-- ── Lifecycle ─────────────────────────────────────────────────────────────────

-- Promotes pending notifications once their grace period has passed.
function update()
  trackNotifications(noctalia.nowMs())
end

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

noctalia.setUpdateInterval(500)
publish(emptySnapshot())
startHelper()
