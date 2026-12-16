--!nonstrict
local statusUi = require("./status.luau")

local function render()
  local status = noctalia.state.get("status") or { phase = "loading" }
  local battery = status.battery or {}
  local connected = status.device ~= nil
  barWidget.setVisible(noctalia.getConfig("hide_disconnected") ~= true or connected or status.phase == "error")
  local glyph = if connected then "mouse" else "mouse-off"
  if battery.charging == true and noctalia.getConfig("show_charging") ~= false then glyph = "battery-charging" end
  barWidget.setGlyph(glyph)
  barWidget.setGlyphColor(if statusUi.low(battery) then "error" else noctalia.getConfig("icon_color") or "primary")
  local percentage = if battery.level ~= nil then `{battery.level}%` else ""
  barWidget.setText(if noctalia.getConfig("show_percentage") ~= false and not barWidget.isVertical() then percentage else "")
  local name = if status.device then statusUi.name(status.device) else noctalia.tr("title")
  local detail = statusUi.text(status)
  if percentage ~= "" then detail = percentage .. " · " .. detail end
  if status.error_key then detail ..= "\n" .. noctalia.tr(status.error_key) end
  barWidget.setTooltip(name .. "\n" .. detail)
end

noctalia.state.watch("status", render)
function update() render() end
function onConfigChanged() render() end
render()
