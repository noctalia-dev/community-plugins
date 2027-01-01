local PANEL_ID = "nirikshak01/flexa:player"

local label = "Flexa"
local icon = "music"

local function render()
    shortcut.setLabel(label)
    shortcut.setIcon(icon)
end

render()

local function sendCommand(payload: { [string]: any })
	payload._at = noctalia.nowMs()
	noctalia.state.set("command", payload)
end

function onClick()
	noctalia.togglePanel(PANEL_ID)
end

function onRightClick()
	sendCommand({ action = "play-pause" })
end

noctalia.state.watch("playback", function(value)
	local isPlaying = type(value) == "table" and value.playing == true and value.paused ~= true
  icon = isPlaying and "disc" or "music"
  shortcut.setActive(isPlaying)
	render()
end)
