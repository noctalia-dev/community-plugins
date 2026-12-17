--!nonstrict
-- After the idle timeout: remember the active power profile and switch to
-- power-saver. On the next input: restore the remembered profile.
-- On/off is shared with the shortcut through noctalia.state and persisted as a
-- "disabled" marker file in the plugin data dir.

local RESTORABLE = { performance = true, balanced = true }

local dataDir = noctalia.pluginDataDir()
local disabledFile = if dataDir then dataDir .. "/disabled" else nil
local savedFile = if dataDir then dataDir .. "/saved" else nil -- survives reloads and crashes
local enabled = not (disabledFile ~= nil and noctalia.fileExists(disabledFile))
local idle = false
local saved = nil -- profile to restore on the next input
local watchId = nil

local function publish()
  noctalia.state.set("enabled", enabled)
end

local function setProfile(profile)
  noctalia.runAsync({ "powerprofilesctl", "set", profile }, function(r)
    if r.exitCode ~= 0 then
      noctalia.notifyError(noctalia.tr("title"), noctalia.string.trim(r.stderr or ""))
    end
  end)
end

local function remember(profile)
  saved = profile
  if savedFile then
    if profile then
      noctalia.writeFile(savedFile, profile)
    else
      noctalia.removeFile(savedFile)
    end
  end
end

local function restoreSaved()
  if saved then
    local profile = saved
    remember(nil)
    setProfile(profile)
  end
end

local function onIdleChanged(nowIdle)
  idle = nowIdle
  if nowIdle then
    if not enabled then
      return
    end
    noctalia.runAsync({ "powerprofilesctl", "get" }, function(r)
      local current = noctalia.string.trim(r.stdout or "")
      -- Input may have arrived while the query ran; power-saver needs nothing.
      if not idle or r.exitCode ~= 0 or not RESTORABLE[current] then
        return
      end
      remember(current)
      -- shortcut: input within the few ms of this call can let it finish after the restore; add a queue if that shows up.
      setProfile("power-saver")
    end)
  else
    restoreSaved()
  end
end

local function watchIdle()
  if watchId then
    -- unwatch sends no final "not idle", so restore before re-arming.
    restoreSaved()
    noctalia.idle.unwatch(watchId)
  end
  local minutes = tonumber(noctalia.getConfig("timeout_minutes")) or 10
  -- Media playback holds an inhibitor; opt-in lets power-saver kick in anyway.
  local ignoreInhibitors = noctalia.getConfig("ignore_inhibitors") == true
  watchId = noctalia.idle.watch(math.max(1, minutes) * 60, onIdleChanged, { ignoreInhibitors = ignoreInhibitors })
end

local function setEnabled(on)
  if on == enabled then
    return
  end
  enabled = on
  if disabledFile then
    if on then
      noctalia.removeFile(disabledFile)
    else
      noctalia.writeFile(disabledFile, "")
    end
  end
  publish()
end

noctalia.state.watch("set_enabled", function(value)
  if type(value) == "boolean" then
    setEnabled(value)
  end
end)

function onIpc(event, _payload)
  if event == "toggle" then
    setEnabled(not enabled)
  elseif event == "enable" then
    setEnabled(true)
  elseif event == "disable" then
    setEnabled(false)
  end
end

function onConfigChanged()
  watchIdle()
end

function onExit(_signal, _reason)
  -- Never leave the machine in power-saver because the plugin went away mid-idle.
  -- The saved file stays as a fallback in case this spawn does not survive shutdown.
  if saved then
    noctalia.runAsync({ "powerprofilesctl", "set", saved })
  end
end

-- A previous instance went away while idle: restore its profile if still in power-saver.
local leftover = savedFile and noctalia.fileExists(savedFile) and noctalia.readFile(savedFile)
if leftover then
  noctalia.removeFile(savedFile)
  leftover = noctalia.string.trim(leftover)
  if RESTORABLE[leftover] then
    noctalia.runAsync({ "powerprofilesctl", "get" }, function(r)
      if r.exitCode == 0 and noctalia.string.trim(r.stdout or "") == "power-saver" then
        setProfile(leftover)
      end
    end)
  end
end

publish()
watchIdle()
