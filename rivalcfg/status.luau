--!nonstrict
local M = {}

function M.text(status)
  if status.phase == "loading" then return noctalia.tr("status.loading") end
  if status.phase == "error" then return noctalia.tr("status.error") end
  if not status.device then return noctalia.tr("status.disconnected") end
  local battery = status.battery or {}
  if status.phase == "unavailable" then return noctalia.tr("status.unavailable") end
  if battery.charging == true then return noctalia.tr("status.charging") end
  if battery.level == 100 and battery.charging == false then return noctalia.tr("status.full") end
  if battery.charging == false then return noctalia.tr("status.on_battery") end
  if battery.supported then return noctalia.tr("status.charge_unknown") end
  return noctalia.tr("status.no_battery")
end

function M.glyph(battery)
  if battery.charging == true then return "battery-charging" end
  if battery.level == nil then return "battery-off" end
  if battery.level <= 10 then return "battery" end
  if battery.level <= 35 then return "battery-1" end
  if battery.level <= 60 then return "battery-2" end
  if battery.level <= 85 then return "battery-3" end
  return "battery-4"
end

function M.low(battery)
  return battery.level ~= nil and battery.level <= (noctalia.getConfig("low_battery_threshold") or 20) and battery.charging ~= true
end

function M.name(device)
  local name = string.gsub(device.name or "", "^SteelSeries ", "")
  name = string.gsub(name, "%s*%([^)]*mode%)$", "")
  return name
end

return M
