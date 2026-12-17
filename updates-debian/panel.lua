--!nonstrict
-- joseloflores/updates-debian:panel
-- Panel to view and apply Debian updates (system + backports + Flatpak).
-- Declarative UI via panel.render(ui.* tree).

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
	local items = {
		ui.column({ gap = 16, padding = 24 }, {
			ui.row({ align = "center", justify = "space_between" }, {
				ui.label({ text = noctalia.tr("panel.title"), fontSize = 16, fontWeight = "bold", color = "primary", flexGrow = 1 }),
				ui.button({ glyph = "close", glyphSize = 16, variant = "ghost", onClick = "onCloseClicked" }),
			}),
			ui.separator({ orientation = "horizontal" }),
			ui.label({ text = message ~= "" and message or noctalia.tr("panel.subtitle", { total = tostring(total) }), color = "on_surface" }),
		}),
	}

	if total > 0 then
		table.insert(items[2].children, ui.column({ gap = 8 }, {
			ui.label({ text = noctalia.tr("panel.updates_available"), fontSize = 12, fontWeight = "bold", color = "on_surface_variant" }),
			ui.row({ gap = 6 }, {
				ui.label({ text = noctalia.tr("panel.system") .. ": " .. tostring(deb), color = "on_surface" }),
				ui.label({ text = noctalia.tr("panel.backports") .. ": " .. tostring(backports), color = "on_surface" }),
				ui.label({ text = noctalia.tr("panel.flatpak") .. ": " .. tostring(flat), color = "on_surface" }),
			}),
			ui.separator({ orientation = "horizontal" }),
			ui.label({ text = noctalia.tr("panel.actions"), fontSize = 12, fontWeight = "bold", color = "on_surface_variant" }),
			ui.row({ gap = 8 }, {
				ui.button({ text = noctalia.tr("panel.btn_system"), variant = "primary", onClick = "onUpgradeSystem" }),
				ui.button({ text = noctalia.tr("panel.btn_backports"), variant = "primary", onClick = "onUpgradeBackports" }),
			}),
			ui.row({ gap = 8 }, {
				ui.button({ text = noctalia.tr("panel.btn_flatpak"), variant = "primary", onClick = "onUpgradeFlatpak" }),
				ui.button({ text = noctalia.tr("panel.btn_all"), variant = "destructive", onClick = "onUpgradeAll" }),
			}),
		}))
	else
		table.insert(items[2].children, ui.label({ text = noctalia.tr("panel.no_updates"), color = "on_surface_variant" }))
	end

	table.insert(items[2].children, ui.button({ text = noctalia.tr("panel.btn_check"), variant = "ghost", onClick = "onCheck" }))

	panel.render(ui.column({ gap = 0 }, items))
end

-- Listen to status changes from the service (singleton)
noctalia.state.watch("status", applyStatus)

-- Panel lifecycle: called when the panel opens
function onOpen(context)
	render()
end

-- Panel commands (buttons)
function onCheck()
	status = "checking"
	message = noctalia.tr("panel.checking")
	render()
	noctalia.state.set("command", { action = "check", nonce = noctalia.nowMs() })
end

function onUpgradeSystem()
	status = "upgrading"
	message = noctalia.tr("panel.upgrading_system")
	render()
	noctalia.state.set("command", { action = "upgrade_system", nonce = noctalia.nowMs() })
	panel.close()
end

function onUpgradeBackports()
	status = "upgrading"
	message = noctalia.tr("panel.upgrading_backports")
	render()
	noctalia.state.set("command", { action = "upgrade_backports", nonce = noctalia.nowMs() })
	panel.close()
end

function onUpgradeFlatpak()
	status = "upgrading"
	message = noctalia.tr("panel.upgrading_flatpak")
	render()
	noctalia.state.set("command", { action = "upgrade_flatpak", nonce = noctalia.nowMs() })
	panel.close()
end

function onUpgradeAll()
	status = "upgrading"
	message = noctalia.tr("panel.upgrading_all")
	render()
	noctalia.state.set("command", { action = "upgrade_all", nonce = noctalia.nowMs() })
	panel.close()
end

function onCloseClicked()
	panel.close()
end
