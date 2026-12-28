--!nonstrict
-- Control center tile that opens the WallEverything browser.

local function render()
  shortcut.setLabel("WallEverything")
  shortcut.setIcon("photo")
end

render()

function onClick()
  noctalia.togglePanel("v1rus-dev/walleverything:browser")
end
