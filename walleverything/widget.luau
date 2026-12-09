--!nonstrict
-- Bar button: left click opens the browser, right click switches to the next wallpaper.

local function render()
  barWidget.setGlyph(noctalia.getConfig("glyph"))
  barWidget.setTooltip(noctalia.tr("widget_tooltip"))
end

function update()
  render()
end

function onClick()
  noctalia.togglePanel("v1rus-dev/walleverything:browser")
end

function onRightClick()
  noctalia.state.set("command", { action = "rotate", nonce = noctalia.nowMs() })
end

render()
