--!nonstrict
-- Capture Center - control-center tile that mutes the default microphone.
-- Active (highlighted) while the microphone is live; right click opens the panel.

local actions = require("./lib/actions.luau")

local snapshot = noctalia.state.get("snapshot")

local function source()
  return snapshot and snapshot.mic and snapshot.mic.default
end

local function render()
  local s = source()
  shortcut.setEnabled(s ~= nil)
  local muted = s ~= nil and s.muted == true
  shortcut.setLabel(noctalia.tr(if muted then "shortcut.muted" else "shortcut.live"))
  shortcut.setIcon("microphone", "microphone-off")
  shortcut.setActive(s ~= nil and not muted)
end

noctalia.state.watch("snapshot", function(value)
  snapshot = value
  render()
end)

function onClick()
  local s = source()
  if s ~= nil then
    actions.setMute(s.id, not s.muted)
  end
end

function onRightClick()
  noctalia.togglePanel("voltcrash/capture-center:panel")
end

render()
