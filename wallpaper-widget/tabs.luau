-- Going through the buttons with Tab.
local scene = require("./scene.luau")

local tabs = {
  focused = nil, -- key of the button that Tab went to
}

-- The buttons in the order of Tab, as { key, action, value }, and those of the parts while they are drawn.
local tabStops = {}
local firstTabStop = 1
local drawnStops = {}
local tabSteps = nil -- how many of the steps are done

function tabs.add(button)
  table.insert(drawnStops, { key = button.key, action = button.action, value = button.value })
end

function tabs.takeDrawn()
  local stops = drawnStops
  drawnStops = {}
  return stops
end

local function stopIndex(stops, key)
  for i, stop in ipairs(stops) do
    if stop.key == key then return i end
  end
  return nil
end

-- What a button opened comes right after it.
local function setTabStops(barStops, rowStops, backStops)
  -- The search button would end the search.
  local stops, first = {}, scene.view.searching and 2 or 1
  for _, stop in ipairs(barStops) do
    table.insert(stops, stop)
    local opened = stop.action == "row" and stop.value == scene.view.row and rowStops or stop.key == "back" and scene.view.back and backStops or {}
    if #opened > 0 then first = #stops + 1 end
    for _, inner in ipairs(opened) do
      table.insert(stops, inner)
    end
  end
  tabStops, firstTabStop = stops, first
end

-- Goes along with Tab. The first step leads into what is open.
function tabs.follow()
  if not scene.view.tabSteps then
    tabs.focused, tabSteps = nil, nil
    return
  end
  -- Nothing was drawn yet, so `render` catches up.
  if #tabStops == 0 then return end
  local delta = scene.view.tabSteps - (tabSteps or 0)
  tabSteps = scene.view.tabSteps
  if delta == 0 then
    if tabs.focused then return end
    delta = 1 -- this script started over meanwhile
  end
  local index = tabs.focused and stopIndex(tabStops, tabs.focused)
  if not index then
    index = delta > 0 and firstTabStop - 1 or #tabStops + 1
  end
  tabs.focused = tabStops[(index + delta - 1) % #tabStops + 1].key
end

function tabs.start()
  drawnStops = {}
end

-- Takes over the buttons of a finished drawing. Returns true when Tab went on or its button
-- disappeared, which needs another drawing.
function tabs.finish(barStops, rowStops, backStops, isShown)
  local oldStops = tabStops
  setTabStops(barStops, rowStops, backStops)
  if not isShown then tabStops = {} end
  if scene.view.tabSteps and scene.view.tabSteps ~= tabSteps then
    tabs.follow()
    return true
  end
  if not tabs.focused or stopIndex(tabStops, tabs.focused) then return false end
  -- The one before it takes over.
  local index = stopIndex(oldStops, tabs.focused) or 1
  repeat
    index = index - 1
  until index < 1 or stopIndex(tabStops, oldStops[index].key)
  tabs.focused = index < 1 and tabStops[1].key or oldStops[index].key
  return true
end

-- The button that Tab is on, or nil.
function tabs.current()
  return tabs.focused and tabStops[stopIndex(tabStops, tabs.focused)]
end

return tabs
