--!nonstrict
-- Control-center tile: click opens the panel, right-click exports the GUI settings to
-- the Nix file directly. When the last export failed, the tile shows a warning icon and
-- is highlighted (the shortcut API has no colors).

local STATUS_KEY = "nix_settings_sync.status"
local COMMAND_KEY = "nix_settings_sync.command"

local status = noctalia.state.get(STATUS_KEY) or {}

local function render()
	local conflict = status.state == "conflict"
	local failed = conflict or (status.error ~= nil and status.error ~= "")
	shortcut.setIcon(failed and "alert-triangle" or "snowflake")
	if conflict then
		shortcut.setLabel(noctalia.tr("shortcut.conflict"))
	elseif failed then
		shortcut.setLabel(noctalia.tr("shortcut.error"))
	elseif status.pending then
		shortcut.setLabel(noctalia.tr("shortcut.pending"))
	else
		shortcut.setLabel(noctalia.tr("shortcut.label"))
	end
	shortcut.setActive(failed)
end

noctalia.state.watch(STATUS_KEY, function(value)
	if type(value) == "table" then
		status = value
		render()
	end
end)

function onClick()
	noctalia.togglePanel("valerie9686/nix-settings-sync:panel")
end

function onRightClick()
	noctalia.state.set(COMMAND_KEY, { action = "export", nonce = tostring(noctalia.nowMs()) })
end

render()
