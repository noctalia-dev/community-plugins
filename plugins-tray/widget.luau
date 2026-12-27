--!nonstrict
-- Plugins Tray - bar widget.
--
-- Renders a single dropdown arrow. Clicking it toggles the drawer panel; the
-- arrow flips up while the panel is open (shared through noctalia.state).
-- Pins are reconciled asynchronously on load and periodically, so removing or
-- disabling a plugin cleans the stored list even while the panel stays closed.

local lib = require("./lib.luau")

local open = false
local pins = {}

local configuredGlyph = noctalia.getConfig("glyph")
if type(configuredGlyph) ~= "string" or configuredGlyph == "" then
  configuredGlyph = "chevron-down"
end

local function render()
  local glyph = configuredGlyph
  if open and configuredGlyph == "chevron-down" then
    glyph = "chevron-up"
  end

  barWidget.setGlyph(glyph)

  local countText
  if #pins == 0 then
    countText = noctalia.tr("drawer.tooltip_empty")
  else
    countText = noctalia.tr("drawer.tooltip_count", { count = tostring(#pins) })
  end
  barWidget.setTooltip({
    { key = noctalia.tr("drawer.title"), value = countText },
  })
end

local function samePins(a, b)
  if #a ~= #b then
    return false
  end
  for index = 1, #a do
    if a[index] ~= b[index] then
      return false
    end
  end
  return true
end

local function handleScan(actions, enabled)
  if not actions then
    return
  end
  lib.saveCache(actions, enabled)
  local map = lib.actionMap(actions)
  local loaded = lib.loadPins()
  local nextPins, removed = lib.reconcile(loaded, map)
  if removed > 0 then
    noctalia.log("plugins-tray: pruned " .. tostring(removed) .. " unavailable pinned action(s)")
    lib.savePins(nextPins)
  end
  if not samePins(pins, nextPins) then
    pins = nextPins
    render()
  end
end

local function refresh()
  lib.requestActions(lib.SELF_ID, handleScan)
end

pins = lib.loadPins()
render()
refresh()

function update()
  noctalia.setUpdateInterval(15000)
  refresh()
end

function onClick()
  noctalia.togglePanel(lib.PANEL_ID)
end

function onIpc(event)
  if event == "refresh" then
    refresh()
  elseif event == "toggle" then
    noctalia.togglePanel(lib.PANEL_ID)
  end
end

noctalia.state.watch("drawer.open", function(value)
  open = value == true
  render()
end)
