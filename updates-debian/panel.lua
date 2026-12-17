--!nonstrict
-- joseloflores/updates-debian:panel
-- Panel to view and apply Debian updates (system + backports + Flatpak).

local function cfg(key) return noctalia.getConfig(key) end

local deb = 0
local backports = 0
local flat = 0
local total = 0
local status = "idle"   -- idle | checking | upgrading | done | error
local message = ""

local function applyStatus(s)
	if type(s) == "table" then
		deb = s.deb or 0
		backports = s.backports or 0
		flat = s.flat or 0
		total = s.total or 0
		status = s.ok and "done" or "idle"
		message = s.message or ""
	end
	render()
end

local function render()
	panel.clearItems()

	-- Header
	panel.addItem({
		type = "header",
		title = noctalia.tr("panel.title"),
		subtitle = message ~= "" and message or noctalia.tr("panel.subtitle", { total = tostring(total) }),
	})

	if total > 0 then
		panel.addItem({
			type = "group",
			title = noctalia.tr("panel.updates_available"),
			items = {
				{ type = "text", label = noctalia.tr("panel.system"), value = tostring(deb) },
				{ type = "text", label = noctalia.tr("panel.backports"), value = tostring(backports) },
				{ type = "text", label = noctalia.tr("panel.flatpak"), value = tostring(flat) },
			},
		})

		panel.addItem({
			type = "group",
			title = noctalia.tr("panel.actions"),
			items = {
				{ type = "button", label = noctalia.tr("panel.btn_system"), action = "upgrade_system" },
				{ type = "button", label = noctalia.tr("panel.btn_backports"), action = "upgrade_backports" },
				{ type = "button", label = noctalia.tr("panel.btn_flatpak"), action = "upgrade_flatpak" },
				{ type = "button", label = noctalia.tr("panel.btn_all"), action = "upgrade_all" },
			},
		})
	else
		panel.addItem({
			type = "text",
			label = noctalia.tr("panel.no_updates"),
		})
	end

	panel.addItem({
		type = "button",
		label = noctalia.tr("panel.btn_check"),
		action = "check",
	})
end

-- Listen to status changes from the service (singleton)
noctalia.state.watch("status", applyStatus)

-- Panel commands (buttons)
function onCommand(cmd)
	if cmd.action == "check" then
		status = "checking"
		message = noctalia.tr("panel.checking")
		render()
		-- Spawns a background check process via the service.
		noctalia.state.set("command", { action = "check", nonce = noctalia.nowMs() })
	elseif cmd.action == "upgrade_system" then
		status = "upgrading"
		message = noctalia.tr("panel.upgrading_system")
		render()
		-- Spawns a terminal with sudo apt upgrade.
		noctalia.state.set("command", { action = "upgrade_system", nonce = noctalia.nowMs() })
	elseif cmd.action == "upgrade_backports" then
		status = "upgrading"
		message = noctalia.tr("panel.upgrading_backports")
		render()
		-- Spawns a terminal with sudo apt -t backports upgrade.
		noctalia.state.set("command", { action = "upgrade_backports", nonce = noctalia.nowMs() })
	elseif cmd.action == "upgrade_flatpak" then
		status = "upgrading"
		message = noctalia.tr("panel.upgrading_flatpak")
		render()
		-- Spawns a terminal with flatpak update.
		noctalia.state.set("command", { action = "upgrade_flatpak", nonce = noctalia.nowMs() })
	elseif cmd.action == "upgrade_all" then
		status = "upgrading"
		message = noctalia.tr("panel.upgrading_all")
		render()
		-- Spawns a terminal applying all updates.
		noctalia.state.set("command", { action = "upgrade_all", nonce = noctalia.nowMs() })
	end
end

-- Initial state
status = "idle"
message = ""
render()
