--!nonstrict
local enabled = true
local ready = false
local busy = false
local configuredTimeout = noctalia.getConfig("idle_timeout")
local savedTimeout = nil

local function paint()
  barWidget.setGlyph(ready and enabled and "device-desktop-filled" or "device-desktop")
  barWidget.setText("")
  barWidget.setGlyphColor(ready and enabled and "primary" or "on_surface")
  local tooltip = not ready and "Update CachySaver to v0.12.7 or newer and run its Noctalia setup" or (enabled and "CachySaver on · click to turn off automatic animations" or "CachySaver off · click to turn on automatic animations")
  if ready and savedTimeout then tooltip = tooltip .. " · " .. savedTimeout .. " s idle delay" end
  barWidget.setTooltip(tooltip)
end

local function refresh()
  if busy then return end
  noctalia.runAsync({ "cachysaver", "--widget-capability" }, function(check)
    ready = check.exitCode == 0 and (check.stdout or ""):match("^cachysaver%-noctalia%-safe%-v4%s*$") ~= nil
    if not ready then
      paint()
      return
    end
    noctalia.runAsync({ "cachysaver", "--enabled" }, function(result)
      enabled = result.exitCode == 0 and (result.stdout or ""):match("^enabled%s*$") ~= nil
      noctalia.runAsync({ "cachysaver", "--timeout" }, function(timeout)
        savedTimeout = timeout.exitCode == 0 and (timeout.stdout or ""):match("^(%d+)%s*$") or nil
        paint()
      end)
    end)
  end)
end

function update()
  noctalia.setUpdateInterval(2000)
  local seconds = noctalia.getConfig("idle_timeout")
  if seconds ~= configuredTimeout then onConfigChanged() end
  refresh()
end

function onClick()
  if busy then return end
  busy = true
  noctalia.runAsync({ "cachysaver", "--widget-capability" }, function(check)
    ready = check.exitCode == 0 and (check.stdout or ""):match("^cachysaver%-noctalia%-safe%-v4%s*$") ~= nil
    if not ready then
      busy = false
      paint()
      return
    end
    noctalia.runAsync({ "cachysaver", "--enabled" }, function(state)
      local value = state.exitCode == 0 and (state.stdout or ""):match("^(%a+)%s*$") or nil
      if value ~= "enabled" and value ~= "disabled" then
        busy = false
        refresh()
        return
      end
      noctalia.runAsync({ "cachysaver", value == "enabled" and "--disable" or "--enable" }, function(_)
        busy = false
        refresh()
      end)
    end)
  end)
end

function onIpc(event, _payload)
  if event == "refresh" then refresh() end
  if event == "toggle" then onClick() end
end

function onConfigChanged()
  local seconds = noctalia.getConfig("idle_timeout")
  if seconds == configuredTimeout then return end
  if type(seconds) ~= "number" or seconds < 1 or seconds > 86400 or seconds % 1 ~= 0 then return end
  configuredTimeout = seconds
  noctalia.runAsync({ "cachysaver", "--widget-capability" }, function(check)
    if check.exitCode ~= 0 or not (check.stdout or ""):match("^cachysaver%-noctalia%-safe%-v4%s*$") then return end
    noctalia.runAsync({ "cachysaver", "--timeout", tostring(seconds) }, function(_) refresh() end)
  end)
end
