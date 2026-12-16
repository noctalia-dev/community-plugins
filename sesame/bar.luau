--!nonstrict

local PANEL_ID = "harukizmoe/sesame:pick"

local function render()
  barWidget.setTooltip(noctalia.tr("panel.title"))
  barWidget.render(ui.glyph({ name = "key", color = "on_surface" }))
end

function update() render() end

function onClick() noctalia.togglePanel(PANEL_ID) end

function onRightClick() noctalia.togglePanel(PANEL_ID) end

function onIpc(event, _payload)
  if event == "toggle" then noctalia.togglePanel(PANEL_ID) end
end
