-- Drawing side of the carousel: a see-through layer that shows what panel.luau publishes
-- and sends clicks back.
local buttons = require("./buttons.luau")
local cards = require("./cards.luau")
local layouts = require("./layouts.luau")
local preview = require("./preview.luau")
local rows = require("./rows.luau")
local scene = require("./scene.luau")
local tabs = require("./tabs.luau")
local texts = require("./texts.luau")

local TALLEST_ROW = 2 * scene.BAR_HEIGHT + buttons.GAP -- one with two lines
local SLIDE_TIME_MS = 80
local FADE_TIME_MS = 45
local TURN_TIME_MS = 70
local HIDE_SECONDS = "0.5"
local MAX_SLIDE_CARDS = 4
local MAX_SLIDE_ROWS = 2

local showNames = noctalia.getConfig("show_names") ~= false
local dimFill = ("#000000%02x"):format(math.round(scene.dimAlpha * 255))

local jumpRevision = -1
local turnedPlace = nil -- the place of the card that `scene.turn` belongs to
local ticking = false
local isLeaving = false

local function setTicking(on)
  if ticking ~= on then
    ticking = on
    layer.setNeedsFrameTick(on)
  end
end

local function render()
  if not scene.view then return end
  scene.isHoveredShown = false
  tabs.start()
  local hasCards = #scene.paths > 0 and not scene.view.isScanning
  -- A new scroll area starts out at its own place.
  if scene.view.isPreviewing or not hasCards then scene.wheel = { at = 0 } end
  if scene.view.isPreviewing and #scene.paths > 0 then
    layer.render(preview.draw())
    scene.hovered = nil
    return
  end
  local barButtons = rows.mainButtons()
  -- Tab brings hidden buttons back for as long as it is used.
  local showButtons = scene.view.showButtons or scene.view.tabSteps ~= nil
  -- What is typed shows in the first one.
  if not showButtons then barButtons = scene.view.searching and { barButtons[1] } or {} end
  local children = { buttons.names(barButtons), rows.main(barButtons) }
  local barStops = tabs.takeDrawn()
  local row, isTall = rows.open()
  if row then table.insert(children, row) end
  local rowStops = tabs.takeDrawn()
  if not hasCards then
    table.insert(children, texts.message())
  else
    table.insert(children, cards.draw())
    if showNames then table.insert(children, texts.footer()) end
  end
  if scene.view.showHints then table.insert(children, texts.hints()) end

  if tabs.finish(barStops, rowStops, tabs.takeDrawn(), showButtons) then
    render()
    return
  end
  -- Makes up for the row, so that the buttons at the top stay where they are when one opens.
  if not row then
    table.insert(children, ui.box({ key = "row-room", width = 1, height = TALLEST_ROW }))
  elseif not isTall then
    table.insert(children, ui.box({ key = "row-room", width = 1, height = TALLEST_ROW - scene.BAR_HEIGHT - scene.ROW_GAP }))
  end
  layer.render(ui.column({
    key = "screen",
    width = scene.screenWidth,
    height = scene.screenHeight,
    justify = "center",
    gap = scene.ROW_GAP,
    opacity = scene.fade,
    fill = dimFill,
    onClick = function() scene.send("close") end,
  }, children))
  -- The pointer does not report leaving a button that disappears.
  if not scene.isHoveredShown then scene.hovered = nil end
end

scene.render = render

-- The row that the wall should start with.
local function targetScroll()
  if scene.measures.name ~= "wall" or #scene.paths == 0 then return 0 end
  return layouts.firstRow(scene.measures, (scene.view.destination - 1) % #scene.paths + 1, #scene.paths)
end

local function useLayout(name)
  if scene.measures.name == name then return end
  scene.useLayout(name)
  scene.wheel.base = nil
  scene.position = scene.view.destination
  scene.scroll = targetScroll()
  -- The arrow keys need it to move by a row.
  noctalia.state.set("strip-columns", scene.measures.columns)
end

local function animationsEnabled()
  return noctalia.getSetting("shell.animation.enabled") ~= false
end

-- Usually the panel hides this layer first. It cannot when Noctalia starts it over, for example
-- because any plugin was updated, and the layer would go on taking every click, unseen.
local function hideSoon()
  if isLeaving then return end
  isLeaving = noctalia.runAsync({ "sleep", HIDE_SECONDS }, function()
    isLeaving = false
    if not scene.view.open then noctalia.layer.hide("strip") end
  end)
end

local function showView(newView)
  if not newView then return end
  scene.view = newView
  if not newView.open then hideSoon() end
  if scene.view.listRevision ~= scene.listRevision then
    local list = noctalia.state.get("strip-list")
    if list and list.revision == scene.view.listRevision then
      scene.listRevision = list.revision
      scene.paths = list.paths
    end
  end

  useLayout(scene.view.layout)
  tabs.follow()

  local target = scene.view.open and 1 or 0
  if scene.view.destination ~= turnedPlace then scene.turn = 0 end
  turnedPlace = scene.view.destination
  scene.back = scene.view.back or scene.turn > 0 and scene.back or nil
  if scene.view.jumpRevision ~= jumpRevision or not animationsEnabled() then
    jumpRevision = scene.view.jumpRevision
    scene.position = scene.view.destination
    scene.scroll = targetScroll()
  end
  if not animationsEnabled() then scene.fade, scene.turn = target, scene.view.back and 1 or 0 end
  scene.position = math.clamp(scene.position, scene.view.destination - MAX_SLIDE_CARDS, scene.view.destination + MAX_SLIDE_CARDS)
  local row = targetScroll()
  scene.scroll = math.clamp(scene.scroll, row - MAX_SLIDE_ROWS, row + MAX_SLIDE_ROWS)
  setTicking(scene.position ~= scene.view.destination or scene.scroll ~= row or scene.fade ~= target or scene.turn ~= (scene.view.back and 1 or 0))
  render()
end

local function approach(value, target, deltaMs, timeMs, tolerance)
  local nextValue = target + (value - target) * math.exp(-deltaMs / timeMs)
  return math.abs(target - nextValue) < tolerance and target or nextValue
end

function onFrameTick(deltaMs)
  if not scene.view then return end
  local delta = math.min(tonumber(deltaMs) or 16, 50)
  local target = scene.view.open and 1 or 0
  scene.position = approach(scene.position, scene.view.destination, delta, SLIDE_TIME_MS, 0.003)
  local row = targetScroll()
  scene.scroll = approach(scene.scroll, row, delta, SLIDE_TIME_MS, 0.003)
  scene.fade = approach(scene.fade, target, delta, FADE_TIME_MS, 0.01)
  local turnTarget = scene.view.back and 1 or 0
  scene.turn = approach(scene.turn, turnTarget, delta, TURN_TIME_MS, 0.01)
  if scene.turn == 0 then scene.back = nil end
  if scene.position == scene.view.destination and scene.scroll == row and scene.fade == target and scene.turn == turnTarget then setTicking(false) end
  render()
end

noctalia.state.watch("strip-view", showView)
noctalia.state.watch("strip-press", function()
  local stop = tabs.current()
  if stop then scene.send(stop.action, stop.value, true) end
end)
showView(noctalia.state.get("strip-view"))
