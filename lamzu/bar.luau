--!nonstrict
local LOW = tonumber(noctalia.getConfig("low_threshold")) or 20

local function render(s)
  s = s or {}
  if not s.online and not s.battery then
    barWidget.setGlyph("mouse-off")
    barWidget.setText("")
    barWidget.setGlyphColor("on_surface_variant")
    barWidget.setTooltip(s.error ~= nil and s.error ~= "" and s.error or "LAMZU: waiting for mouse")
    return
  end
  local low = (s.battery or 100) <= LOW
  barWidget.setGlyph("mouse")
  barWidget.setText(s.battery and (tostring(s.battery) .. "%") or "?")
  barWidget.setGlyphColor(low and "error" or "on_surface")
  local tip = { string.format("Battery: %s%%", tostring(s.battery or "?")) }
  if s.active then table.insert(tip, "Profile " .. tostring(s.active)) end
  if not s.online then table.insert(tip, "asleep - last known value") end
  barWidget.setTooltip(table.concat(tip, " - "))
end

noctalia.state.watch("lamzu.status", render)
render(noctalia.state.get("lamzu.status"))

function onClick() noctalia.togglePanel("mikahatdichlieb/lamzu:panel") end
