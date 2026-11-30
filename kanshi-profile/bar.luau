--!nonstrict

local showLabel = noctalia.getConfig("label_show")
local hideEmptyLabel = noctalia.getConfig("label_hide_when_unmatched")

local function paint()
  barWidget.setVisible(false)
  local status = noctalia.state.get("kanshi.status") or {}
  if status.daemon ~= "ready" then return end
  local text = status.active or noctalia.tr("widget.no_profile")
  barWidget.setGlyph(status.active and "device-desktop" or "device-desktop-off")
  if showLabel and (status.active or not hideEmptyLabel) then
    barWidget.setText(text)
  else
    barWidget.setText("")
  end
  barWidget.setTooltip(text)
  barWidget.setVisible(true)
end

noctalia.state.watch("kanshi.status", paint)

paint()
