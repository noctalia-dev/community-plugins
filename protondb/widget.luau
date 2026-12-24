--!nonstrict
-- Bar widget: shows the ProtonDB gamepad glyph and toggles the companion panel.

local function render()
  barWidget.setGlyph("device-gamepad-2")
  barWidget.setTooltip(noctalia.tr("widget.tooltip"))
end

function update()
  render()
end

function onClick()
  -- Bar clicks toggle the panel by its canonical plugin entry id.
  noctalia.togglePanel("foxtr0/protondb:panel")
end

render()
