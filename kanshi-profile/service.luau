--!nonstrict

local profileStatus = { loading = true, profiles = {} }
local status = { daemon = "checking", active = nil }
local reading, checking = false, false
local readAgain, checkAgain = false, false
local switching = false

local function publishStatus()
  noctalia.state.set("kanshi.status", status)
end

local function publishProfiles()
  noctalia.state.set("kanshi.profiles", profileStatus)
end

local function refreshStatus()
  if checking then checkAgain = true; return end
  if not noctalia.commandExists("kanshictl") then
    status.daemon, status.active = "missing", nil
    publishStatus()
    return
  end
  checking = true
  local accepted = noctalia.runAsync({ "kanshictl", "status" }, function(result)
    checking = false
    status.active = nil
    if result.exitCode == 0 and not result.timedOut and not result.stdoutTruncated then
      status.daemon = "ready"
      local current = result.stdout:match("^Current profile: ([^\n]*)")
      if current and current ~= "" then 
        status.active = current ~= "(none)" and current or nil
      else
        status.daemon = "unknown"
      end
    else
      status.daemon = "unavailable"
    end
    publishStatus()
    if checkAgain then checkAgain = false; refreshStatus() end
  end)
  if not accepted then
    checking = false
    status.daemon, status.active = "unavailable", nil
    publishStatus()
  end
end

local function refreshProfiles()
  if reading then readAgain = true; return end

  local overrides = noctalia.getConfig("profiles_override")
  if overrides and #overrides > 0 then
    profileStatus.profiles = overrides
    profileStatus.loading = false
    publishProfiles()
    return
  end

  local configPath = noctalia.getConfig("config_path")
  if type(configPath) ~= "string" or configPath == "" then
    local configHome = noctalia.getenv("XDG_CONFIG_HOME")
    if not configHome or configHome == "" then configHome = "~/.config" end
    configPath = configHome .. "/kanshi/config"
  else
    configPath = noctalia.expandPath(configPath)
  end

  profileStatus.loading = true
  profileStatus.profiles = {}
  publishProfiles()
  reading = true
  local function finish(contents, readError)
    reading = false

    if type(contents) ~= "string" then
      profileStatus.loading = false
      publishProfiles()
      local detail = type(readError) == "string" and readError ~= ""
        and readError or noctalia.tr("error.config_read_detail")
      noctalia.notifyError(noctalia.tr("error.config_read"), configPath .. ": " .. detail)
    else
      local profiles = {}
      for line in contents:gmatch("[^\r\n]+") do
        local name = line:match('^%s*profile%s+"([^"]*)"%s*{')
          or line:match("^%s*profile%s+([^%s{]+)%s*{")
        if name and name ~= "" then table.insert(profiles, name) end
      end

      profileStatus.loading = false
      profileStatus.profiles = profiles
      publishProfiles()
    end

    if readAgain then
      readAgain = false
      refreshProfiles()
    end
  end

  if not noctalia.readFileAsync(configPath, finish) then finish(nil) end
end

function setProfile(value)
  local profileName = value.name
  if switching or status.active == profileName then return end
  switching = true

  local accepted = noctalia.runAsync({ "kanshictl", "switch", profileName }, function(result)
    switching = false
    update()
    if result.exitCode ~= 0 or result.timedOut or result.stderrTruncated then
      local detail = result.stderr ~= "" and result.stderr or noctalia.tr("panel.switch_failed")
      noctalia.notifyError(noctalia.tr("panel.title"), detail)
      publishStatus()
    end
  end)
  if not accepted then
    switching = false
    noctalia.notifyError(noctalia.tr("panel.title"), noctalia.tr("panel.switch_failed"))
    update()
    publishStatus()
  end
end

function update() 
  refreshStatus() 
end

noctalia.setUpdateInterval(5000)
noctalia.state.watch("kanshi.profiles.refresh", refreshProfiles)
noctalia.state.watch("kanshi.profiles.set", setProfile)

update()
refreshProfiles()
