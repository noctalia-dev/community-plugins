--!nonstrict
-- Screen Toolkit — bar [[widget]].
--
-- Crosshair glyph; a pulsing red dot appears while a recording is active,
-- and an hourglass with a draining progress bar appears while a delayed
-- screenshot countdown runs.
-- Left click toggles the main panel; right click quick-picks a color.
-- Recording and timer logic live in the [[service]] — this widget
-- only reflects the published state and drives the service through the
-- "command" state channel.
-- When "hide-when-unused" is enabled, the widget is hidden until a
-- recording or a timer countdown starts (issue #444).

local recording = noctalia.state.get("recording") == true
local timerEndsAt = noctalia.state.get("timerEndsAt")
local timerDuration = noctalia.state.get("timerDuration")
local hideWhenUnused = noctalia.getConfig("hide-when-unused") == true
local phase = 0
local startedAt = noctalia.state.get("recordStartedAt")

local function elapsed()
  if not startedAt then return "00:00" end
  local seconds = math.max(0, os.time() - startedAt)
  return string.format("%02d:%02d", math.floor(seconds / 60), seconds % 60)
end

local function timerActive()
  return type(timerEndsAt) == "number" and type(timerDuration) == "number" and timerDuration > 0 and timerEndsAt > os.time()
end

local function timerRemaining()
  if not timerActive() then return 0 end
  local left = timerEndsAt - os.time()
  if left < 0 then left = 0 end
  return math.floor(left + 0.5)
end

local function timerProgress()
  if not timerActive() then return 0 end
  local p = timerRemaining() / timerDuration
  if p < 0 then p = 0 end
  if p > 1 then p = 1 end
  return p
end

local function timerClock()
  local left = timerRemaining()
  return string.format("%d:%02d", math.floor(left / 60), left % 60)
end

local function render()
  local timerOn = timerActive()
  if hideWhenUnused and not recording and not timerOn then
    barWidget.setVisible(false)
    return
  end
  barWidget.setVisible(true)

  local container = barWidget.isVertical() and ui.column or ui.row
  local children = {}
  if recording then
    table.insert(children, ui.box({
      key = "rec-dot",
      width = 7,
      height = 7,
      radius = 4,
      fill = (phase % 2 == 0) and "error" or "error/0.35",
    }))
    table.insert(children, ui.label({ text = `REC {elapsed()}`, fontSize = 11, fontWeight = "bold", color = "error" }))
  end
  if timerOn then
    table.insert(children, ui.glyph({ name = "hourglass", size = 14, color = "primary" }))
    table.insert(children, ui.label({ text = timerClock(), fontSize = 11, fontWeight = "bold", color = "primary" }))
    if barWidget.isVertical() then
      table.insert(children, ui.progress({ key = "timer-bar", progress = timerProgress(), width = 3, height = 44, radius = 2, fill = "primary", track = "surface_container" }))
    else
      table.insert(children, ui.progress({ key = "timer-bar", progress = timerProgress(), width = 44, height = 3, radius = 2, fill = "primary", track = "surface_container" }))
    end
  end
  table.insert(children, ui.glyph({ name = "crosshair", size = 14 }))
  barWidget.render(container({ gap = 6, align = "center" }, children))
  if recording then
    barWidget.setTooltip(noctalia.tr("widget.recording") .. " " .. elapsed())
  elseif timerOn then
    barWidget.setTooltip(noctalia.tr("widget.timer_countdown", { time = timerClock() }))
  else
    barWidget.setTooltip(noctalia.tr("widget.tooltip"))
  end
end

-- Pulse the dot and drain the timer bar: the bar has no frame ticks, so
-- re-render on a half-second cadence while recording or a delayed shot is
-- counting down. The tick cannot be switched off, so idle it fires once an
-- hour and does nothing. (yshxsp's idle-tick idea from PR #1816.)
local IDLE_TICK_MS = 3600000
local function setTick()
  noctalia.setUpdateInterval((recording or timerActive()) and 500 or IDLE_TICK_MS)
end

function update()
  setTick()
  if not recording and not timerActive() then return end
  phase += 1
  render()
end

noctalia.state.watch("recording", function(value)
  recording = value == true
  startedAt = noctalia.state.get("recordStartedAt")
  setTick()
  render()
end)
noctalia.state.watch("timerEndsAt", function(value)
  timerEndsAt = value
  timerDuration = noctalia.state.get("timerDuration")
  setTick()
  render()
end)
noctalia.state.watch("timerDuration", function(value)
  timerDuration = value
  setTick()
  render()
end)
noctalia.state.watch("recordStartedAt", function(value)
  startedAt = value
  render()
end)

function onConfigChanged()
  hideWhenUnused = noctalia.getConfig("hide-when-unused") == true
  render()
end

function onClick()
  -- The bar icon never stops a recording; it just opens the panel so the
  -- stop button (in the panel header, next to the close X) is reachable.
  noctalia.togglePanel("alexander/screen-toolkit:panel")
end

function onRightClick()
  -- Quick pick: copies the color and notifies, but never toggles the panel.
  noctalia.state.set("command", { action = "colorPicker", payload = { reopen = false } })
end

render()
