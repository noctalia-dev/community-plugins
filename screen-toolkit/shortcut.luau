--!nonstrict
-- Screen Toolkit — control-center [[shortcut]] tile.
--
-- Mirrors the bar widget: shows the recording state and toggles the main
-- panel. Drives the [[service]] through the "command"
-- state channel — no shell-out, no IPC PATH dependency.

local recording = false
local timerEndsAt = nil
local timerDuration = nil

local function timerActive()
  return type(timerEndsAt) == "number" and type(timerDuration) == "number" and timerEndsAt > os.time()
end

local function apply()
  if recording then
    shortcut.setLabel(noctalia.tr("shortcut.recording"))
    shortcut.setIcon("crosshair", "crosshair")
    shortcut.setActive(true)
  elseif timerActive() then
    shortcut.setLabel(noctalia.tr("shortcut.timer"))
    shortcut.setIcon("hourglass", "hourglass")
    shortcut.setActive(true)
  else
    shortcut.setLabel(noctalia.tr("shortcut.label"))
    shortcut.setIcon("crosshair", "crosshair")
    shortcut.setActive(false)
  end
end

noctalia.state.watch("recording", function(value)
  recording = value == true
  apply()
end)
noctalia.state.watch("timerEndsAt", function(value)
  timerEndsAt = value
  timerDuration = noctalia.state.get("timerDuration")
  apply()
end)
noctalia.state.watch("timerDuration", function(value)
  timerDuration = value
  apply()
end)

function onClick()
  -- The shortcut tile never stops a recording; it just opens the panel so
  -- the stop button (in the panel header, next to the close X) is reachable.
  noctalia.togglePanel("alexander/screen-toolkit:panel")
end

apply()
