--!nonstrict
-- joseloflores/updates-debian:widget
-- Shows the number of pending updates from the service state.
-- Click opens the panel. Right-click requests an immediate check.

local STATUS_KEY = "status"
local COMMAND_KEY = "command"
local PANEL_ID = "joseloflores/updates-debian:panel"

local debCount = 0
local backportsCount = 0
local flatCount = 0
local totalCount = 0

local function cfg(key)
	return noctalia.getConfig(key)
end

local function tr(key, args)
	return noctalia.tr(key, args)
end

local function render()
	if totalCount > 0 then
		barWidget.setVisible(true)
		barWidget.setGlyph("cloud-download")
		if cfg("show_count") ~= false then
			barWidget.setText(tostring(totalCount))
		else
			barWidget.setText("")
		end
		barWidget.setTooltip({
			{ key = tr("tooltip.system"), value = tostring(debCount) },
			{ key = tr("tooltip.backports"), value = tostring(backportsCount) },
			{ key = tr("tooltip.flatpak"), value = tostring(flatCount) },
		})
	else
		barWidget.setText("")
		barWidget.clearTooltip()
		barWidget.setVisible(false)
	end
end

local function applyStatus(s)
	if type(s) ~= "table" then
		return
	end
	debCount = tonumber(s.deb) or 0
	backportsCount = tonumber(s.backports) or 0
	flatCount = tonumber(s.flat) or 0
	totalCount = tonumber(s.total) or (debCount + backportsCount + flatCount)
	render()
end

local function sendCommand(action)
	local prev = noctalia.state.get(COMMAND_KEY)
	local nonce = (type(prev) == "table" and tonumber(prev.nonce) or 0) + 1
	noctalia.state.set(COMMAND_KEY, { nonce = nonce, action = action })
end

function update()
	render()
end

function onClick()
	noctalia.togglePanel(PANEL_ID)
end

function onRightClick()
	sendCommand("check")
end

noctalia.state.watch(STATUS_KEY, applyStatus)
applyStatus(noctalia.state.get(STATUS_KEY))
noctalia.setUpdateInterval(1000)
