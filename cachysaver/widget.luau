--!nonstrict
local enabled = true

local function paint()
  barWidget.setGlyph(enabled and "device-desktop-filled" or "device-desktop")
  barWidget.setText("")
  barWidget.setGlyphColor(enabled and "primary" or "on_surface")
  barWidget.setTooltip(enabled and "CachySaver on · click to turn off automatic animations" or "CachySaver off · click to turn on automatic animations")
end

local function refresh()
  noctalia.runAsync({ "cachysaver", "--enabled" }, function(result)
    enabled = result.exitCode == 0 and string.find(result.stdout or "", "enabled", 1, true) ~= nil
    paint()
  end)
end

function update()
  noctalia.setUpdateInterval(2000)
  refresh()
end

function onClick()
  noctalia.runAsync({ "cachysaver", enabled and "--disable" or "--enable" }, function(_) refresh() end)
end

function onIpc(event, _payload)
  if event == "refresh" then refresh() end
  if event == "toggle" then onClick() end
end
