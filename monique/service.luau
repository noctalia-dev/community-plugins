--!nonstrict
-- Headless service: polls the `monique` CLI and publishes shared state.
--
-- Published state (noctalia.state):
--   monique.installed  bool     monique was found on PATH
--   monique.path       string   resolved monique executable ("" if missing)
--   monique.active     string   active profile ("" if none)
--   monique.profiles   {string} saved profiles
--   monique.busy       bool     a profile switch is running
--
-- Commands:
--   monique.cmd = { action = "switch", name = "<profile>", seq = n }  (from the panel)
--   monique.cmd = { action = "refresh", seq = n }
--   noctalia msg plugin torvaldz/monique:service all switch "<profile>"
--   noctalia msg plugin torvaldz/monique:service all refresh

local BIN = "monique"

-- Resolved once, so every poll skips the PATH lookup (and any version-manager shim)
local binPath = ""
local resolving = false
local refreshing = false
local switching = false

noctalia.state.set("monique.installed", false)
noctalia.state.set("monique.path", "")
noctalia.state.set("monique.active", "")
noctalia.state.set("monique.profiles", {})
noctalia.state.set("monique.busy", false)

local function applyInterval()
  local ms = tonumber(noctalia.getConfig("refresh_interval")) or 5000
  noctalia.setUpdateInterval(ms)
end

local function setPath(path)
  binPath = path
  noctalia.state.set("monique.path", path)
  noctalia.state.set("monique.installed", path ~= "")
  if path == "" then
    noctalia.state.set("monique.active", "")
    noctalia.state.set("monique.profiles", {})
  end
end

local function loadProfiles()
  noctalia.runAsync({ binPath, "--list-profiles" }, function(res)
    if res.exitCode ~= 0 then
      noctalia.log("list-profiles failed: " .. noctalia.string.trim(res.stderr or ""))
      return
    end
    local list, err = noctalia.json.decode(res.stdout or "[]")
    if type(list) ~= "table" then
      noctalia.log("cannot parse profiles: " .. tostring(err))
      list = {}
    end
    noctalia.state.set("monique.profiles", list)
  end)
end

local function refreshActive()
  if binPath == "" or refreshing then
    return
  end
  refreshing = true
  noctalia.runAsync({ binPath, "--current-profile" }, function(res)
    refreshing = false
    -- Exit code 1 means "no active profile", not an error
    local active = ""
    if res.exitCode == 0 then
      active = noctalia.string.trim(res.stdout or "")
    end
    noctalia.state.set("monique.active", active)
  end)
end

-- Looks monique up on PATH, then reloads profiles and the active one
local function refreshAll()
  if resolving then
    return
  end
  if not noctalia.commandExists(BIN) then
    setPath("")
    return
  end
  resolving = true
  noctalia.runAsync("command -v " .. BIN, function(res)
    resolving = false
    local path = res.exitCode == 0 and noctalia.string.trim(res.stdout or "") or ""
    setPath(path)
    if path ~= "" then
      loadProfiles()
      refreshActive()
    end
  end)
end

local function switchProfile(name)
  if binPath == "" or switching or type(name) ~= "string" or name == "" then
    return
  end
  switching = true
  noctalia.state.set("monique.busy", true)
  noctalia.runAsync({ binPath, "--switch-profile", name }, function(res)
    switching = false
    noctalia.state.set("monique.busy", false)
    if res.exitCode == 0 then
      noctalia.state.set("monique.active", name)
      noctalia.notify(noctalia.tr("toast.title"), noctalia.tr("toast.switched", { name = name }))
    else
      local err = noctalia.string.trim(res.stderr or "")
      noctalia.log("switch-profile failed: " .. err)
      noctalia.notifyError(noctalia.tr("toast.title"), err ~= "" and err or noctalia.tr("toast.error"))
    end
    refreshActive()
  end)
end

noctalia.state.watch("monique.cmd", function(cmd)
  if type(cmd) ~= "table" then
    return
  end
  if cmd.action == "switch" then
    switchProfile(cmd.name)
  elseif cmd.action == "refresh" then
    refreshAll()
  end
end)

applyInterval()
refreshAll()

function update()
  -- Keep checking PATH while missing: monique may be installed later
  if binPath == "" then
    refreshAll()
    return
  end
  refreshActive()
end

function onConfigChanged()
  applyInterval()
end

function onResume()
  refreshAll()
end

function onOutputsChanged()
  -- The monique daemon switches profile on hotplug: refresh right away
  refreshActive()
end

function onIpc(event, payload)
  if event == "switch" then
    switchProfile(payload)
  elseif event == "refresh" then
    refreshAll()
  end
end
