local interval = noctalia.getConfig("interval") or 3
noctalia.setUpdateInterval(interval * 1000)
if noctalia.state.get("toggled") == nil then
  noctalia.state.set("toggled", noctalia.getConfig("enable-monitoring") ~= false)
end

noctalia.state.watch("toggled", function(enabled)
  toggleMonitor(enabled)
end)
noctalia.state.watch("player-active", function(inhibit)
  callInhibit(inhibit)
end)

function update()
  if noctalia.getConfig("enable-monitoring") == false then
    return
  end
  local player = noctalia.mediaPlayer()
  local active = noctalia.state.get("player-active")
  if player == nil then
    if active then
      noctalia.state.set("player-active", false)
    end
    return
  end
  if player.status == "Playing" then
    if not active then
      noctalia.state.set("player-active", true)
    end
  else
    if active then
      noctalia.state.set("player-active", false)
    end
  end
end

function onConfigChanged()
  local interval = noctalia.getConfig("interval") or 3
  noctalia.setUpdateInterval(interval * 1000)
  local monitoring_enabled = noctalia.getConfig("enable-monitoring")
  noctalia.osd.show("music-exclamation", monitoring_enabled and "Inhibiting on media" or "NOT inhibiting on media")
  if not monitoring_enabled then
    noctalia.runAsync("noctalia msg caffeine-disable")
    noctalia.state.set("player-active", false)
  end
end

function onExit(_signal, reason)
  noctalia.state.set("player-active", false)
  if not noctalia.getConfig("disable-caffeine-on-shutdown") then
    return
  end
  if reason == "disable" or reason == "uninstall" or reason == "shutdown" then
    noctalia.runAsync("noctalia msg caffeine-disable")
  end
end

function toggleMonitor(enabled)
  noctalia.runAsync("noctalia msg config-set 'plugin_settings.\"maeromono/medinhibitor\".enable-monitoring' " .. tostring(enabled))
end

function callInhibit(inhibit)
  noctalia.runAsync("noctalia msg caffeine-" .. tostring(inhibit and "enable" or "disable"))
end