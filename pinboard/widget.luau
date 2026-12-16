--!nonstrict
-- Pinboard bar widget: a pin glyph in the bar. Left click toggles the panel,
-- right click pins the clipboard, and an optional counter (the show_count
-- widget setting, off by default) shows how many items are pinned.
--
-- The host draws the widget: the script only sets the glyph, the label and the
-- tooltip, and never calls barWidget.render. Pins are the service's work: a
-- right click sends the same pin command as the panel button, from src
-- "widget", and the service shows the confirmation. The counter reads the
-- plain number the service publishes on pinboard.count, never the snapshot.
--
-- A changed setting rebuilds the widget, so the setting is read once here.

local PANEL_ID = "torvaldz/pinboard:panel"
local CMD_KEY = "pinboard.cmd"
local COUNT_KEY = "pinboard.count"
local SRC = "widget"
local GLYPH = "pin"

-- The label: the count, or nothing at 0 and while the service has published none.
local function showCount(count)
  if type(count) == "number" and count >= 1 then
    barWidget.setText(string.format("%d", count))
  else
    barWidget.setText("")
  end
end

barWidget.setGlyph(GLYPH)
barWidget.setTooltip({
  { noctalia.tr("widget.tooltip_click"), noctalia.tr("widget.tooltip_click_action") },
  { noctalia.tr("widget.tooltip_right_click"), noctalia.tr("widget.tooltip_right_click_action") },
})

if noctalia.getConfig("show_count") == true then
  -- watch sends no initial event: read the current value once
  noctalia.state.watch(COUNT_KEY, showCount)
  showCount(noctalia.state.get(COUNT_KEY))
end

function onClick()
  noctalia.togglePanel(PANEL_ID)
end

-- No seq: the service runs every command it receives, and a pin expects no answer.
function onRightClick()
  noctalia.state.set(CMD_KEY, { action = "pin", src = SRC })
end
