--!nonstrict
-- Bar widget button to open the Widget Maker Studio panel.

local function toggleStudio()
  if type(noctalia.togglePanel) == "function" then
    noctalia.togglePanel("ishan0121/widget-maker:studio")
  end
end

local function render()
  local enabled = noctalia.state.get("wm.overlayVisible")
  if enabled == nil then
    enabled = noctalia.state.get("wm.overlayEnabled") ~= false
  end
  local activeId = noctalia.state.get("wm.activePreset") or "swiss-lab"
  local tooltip = "Widget Maker (" .. activeId .. (enabled and " · on)" or " · hidden)")
  if type(barWidget.setTooltip) == "function" then
    barWidget.setTooltip(tooltip)
  end
  barWidget.render(ui.glyph({
    name = "artboard",
    color = enabled and "primary" or "on_surface_variant",
  }))
end

function onClick()
  toggleStudio()
end

function update()
  noctalia.setUpdateInterval(5000)
  render()
end

if noctalia.state and type(noctalia.state.watch) == "function" then
  noctalia.state.watch("wm.overlayVisible", render)
  noctalia.state.watch("wm.overlayEnabled", render)
  noctalia.state.watch("wm.activePreset", render)
end
