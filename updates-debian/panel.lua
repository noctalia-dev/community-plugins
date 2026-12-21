--!nonstrict
-- joseloflores/updates-debian:panel
-- Declarative panel to view and apply Debian updates (system + backports + Flatpak).

local STATUS_KEY = "status"
local COMMAND_KEY = "command"

local state = {
	ok = true,
	message = "",
	deb = 0,
	backports = 0,
	flat = 0,
	total = 0,
}

local render -- forward declaration

local function tr(key, args)
	return noctalia.tr(key, args)
end

local function sendCommand(action)
	local prev = noctalia.state.get(COMMAND_KEY)
	local nonce = (type(prev) == "table" and tonumber(prev.nonce) or 0) + 1
	noctalia.state.set(COMMAND_KEY, { nonce = nonce, action = action })
end

local function applyStatus(s)
	if type(s) ~= "table" then
		return
	end
	state = {
		ok = s.ok ~= false,
		message = tostring(s.message or ""),
		deb = tonumber(s.deb) or 0,
		backports = tonumber(s.backports) or 0,
		flat = tonumber(s.flat) or 0,
		total = tonumber(s.total) or 0,
	}
	if render then
		render()
	end
end

render = function()
	local children = {}

	table.insert(children, ui.row({ gap = 8, align = "center" }, {
		ui.label({
			text = tr("panel.title"),
			fontSize = 16,
			fontWeight = "bold",
			color = "on_surface",
			flexGrow = 1,
		}),
		ui.button({
			key = "close",
			glyph = "close",
			variant = "ghost",
			tooltip = tr("panel.close"),
			onClick = function()
				panel.close()
			end,
		}),
	}))

	table.insert(children, ui.separator({}))

	local subtitle = state.message ~= "" and state.message or tr("panel.subtitle", { total = tostring(state.total) })
	table.insert(children, ui.label({ text = subtitle, color = "on_surface_variant", maxLines = 2 }))

	if state.total > 0 then
		table.insert(children, ui.column({ gap = 6, align = "stretch" }, {
			ui.label({
				text = tr("panel.updates_available"),
				fontSize = 12,
				fontWeight = "bold",
				color = "on_surface_variant",
			}),
			ui.row({ gap = 12, align = "center" }, {
				ui.label({ text = tr("panel.system") .. ": " .. tostring(state.deb), color = "on_surface" }),
				ui.label({ text = tr("panel.backports") .. ": " .. tostring(state.backports), color = "on_surface" }),
				ui.label({ text = tr("panel.flatpak") .. ": " .. tostring(state.flat), color = "on_surface" }),
			}),
			ui.separator({}),
			ui.label({
				text = tr("panel.actions"),
				fontSize = 12,
				fontWeight = "bold",
				color = "on_surface_variant",
			}),
			ui.row({ gap = 8, align = "center" }, {
				ui.button({
					key = "upgrade-system",
					text = tr("panel.btn_system"),
					glyph = "download",
					variant = "primary",
					flexGrow = 1,
					onClick = function()
						sendCommand("upgrade_system")
						panel.close()
					end,
				}),
				ui.button({
					key = "upgrade-backports",
					text = tr("panel.btn_backports"),
					glyph = "download",
					variant = "primary",
					flexGrow = 1,
					onClick = function()
						sendCommand("upgrade_backports")
						panel.close()
					end,
				}),
			}),
			ui.row({ gap = 8, align = "center" }, {
				ui.button({
					key = "upgrade-flatpak",
					text = tr("panel.btn_flatpak"),
					glyph = "download",
					variant = "primary",
					flexGrow = 1,
					onClick = function()
						sendCommand("upgrade_flatpak")
						panel.close()
					end,
				}),
				ui.button({
					key = "upgrade-all",
					text = tr("panel.btn_all"),
					glyph = "download",
					variant = "primary",
					flexGrow = 1,
					onClick = function()
						sendCommand("upgrade_all")
						panel.close()
					end,
				}),
			}),
		}))
	else
		table.insert(children, ui.label({ text = tr("panel.no_updates"), color = "on_surface_variant" }))
	end

	table.insert(children, ui.separator({}))
	table.insert(children, ui.row({ gap = 8, align = "center", justify = "end" }, {
		ui.button({
			key = "check",
			text = tr("panel.btn_check"),
			glyph = "refresh",
			variant = "ghost",
			onClick = function()
				sendCommand("check")
			end,
		}),
	}))

	panel.render(ui.column({ flexGrow = 1, gap = 10, align = "stretch" }, children))
end

function onOpen(_context)
	applyStatus(noctalia.state.get(STATUS_KEY))
	render()
end

noctalia.state.watch(STATUS_KEY, applyStatus)
applyStatus(noctalia.state.get(STATUS_KEY))
render()
