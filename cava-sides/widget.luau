--!nonstrict
-- Left-bar button for the Cava Wallpaper: clicking it toggles the settings
-- panel, attached to the bar the widget lives on.

local PANEL_ID = "faminec/cava-sides:panel"

local function render()
  local glyph = noctalia.getConfig("glyph")
  if type(glyph) ~= "string" or glyph == "" then
    glyph = "chart-bar"
  end
  barWidget.setGlyph(glyph)
  barWidget.setTooltip(noctalia.tr("widget.tooltip"))
end

function update()
  render()
end

function onConfigChanged()
  render()
end

function onClick()
  noctalia.togglePanel(PANEL_ID)
end

function onIpc(event, _payload)
  if event == "toggle" or event == "click" then
    onClick()
  end
end

render()
