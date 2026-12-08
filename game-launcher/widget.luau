local glyph = noctalia.getConfig("glyph")

function update()
  noctalia.setUpdateInterval(60000)
  barWidget.setGlyph(glyph)
  barWidget.setTooltip("Game Launcher — click to browse")
end

function onClick()
  -- Open the configured panel directly. Routing through :browser first would
  -- create and close a panel just to reopen the original one.
  local ok, mode = pcall(noctalia.getConfig, "panel_mode")
  if ok and mode == "original" then
    noctalia.togglePanel("alexander/game-launcher:original")
    return
  end
  noctalia.togglePanel("alexander/game-launcher:browser")
end

function onIpc(event, _payload)
  if event == "toggle" then onClick() end
end
