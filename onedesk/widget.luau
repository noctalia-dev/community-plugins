--!nonstrict
-- Thin bar widget launcher for OneDesk.
-- Heavy state, filesystem, and persistence logic live in service.luau.

local shared = require("./shared.luau")

local function render()
  barWidget.setGlyph(noctalia.getConfig("glyph") or "folder")
  barWidget.setTooltip(noctalia.tr("widget_tooltip"))
end

function onClick()
  noctalia.togglePanel(shared.PANEL_ID)
end

function onIpc(event, _payload)
  if event == "toggle" then
    noctalia.togglePanel(shared.PANEL_ID)
  elseif event == "refresh" then
    local prev = noctalia.state.get(shared.STATE_ACTION)
    local nextSeq = (type(prev) == "table" and tonumber(prev.seq) or 0) + 1
    noctalia.state.set(shared.STATE_ACTION, {
      seq = nextSeq,
      action = "refresh_files",
      payload = {},
    })
  end
end

render()
