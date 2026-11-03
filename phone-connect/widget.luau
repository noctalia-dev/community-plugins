-- widget.luau
-- Phone Connect - bar widget (thin UI entry).
--
-- Renders a device glyph with an optional name and configurable battery status,
-- in the bar's widget colour (charging -> primary when "Show Charging Fill" is
-- on, low -> error, offline -> dimmed).
-- Left-click opens the details panel; right-click opens settings.
-- Reads state from the service entry; no DBus logic here.

-- Local translation: reads from pc.trTable (published by service) so users
-- can switch language at runtime, unlike noctalia.tr() which follows system locale.
local function t(key)
	local table = noctalia.state.get("pc.trTable") or {}
	return table[key] or key
end

local function panelId()
	local mode = noctalia.getConfig("panel_placement")
	if mode == "floating" then
		return "icefish/phone-connect:details_floating"
	elseif mode == "widget" then
		return "icefish/phone-connect:details_widget"
	end
	return "icefish/phone-connect:details"
end

local function glyphFor(d)
	-- connected = paired AND reachable; reachable alone is mere visibility
	if not d or not (d.isPaired and d.isReachable) or d.connectionStatus == "reconnecting" then
		return "phone-off"
	end
	local t = d.type
	if t == "tablet" then
		return "device-tablet"
	end
	if t == "laptop" then
		return "device-laptop"
	end
	if t == "desktop" or t == "computer" then
		return "device-desktop"
	end
	if t == "tv" then
		return "device-tv"
	end
	return "device-mobile"
end

local function batteryGlyph(charge, charging)
	if charging then
		return "battery-charging"
	end
	if type(charge) ~= "number" then
		return "battery"
	end
	if charge >= 90 then
		return "battery"
	end
	if charge >= 60 then
		return "battery-3"
	end
	if charge >= 30 then
		return "battery-2"
	end
	if charge > 0 then
		return "battery-1"
	end
	return "battery-off"
end

local function selectedDevice()
	local devices = noctalia.state.get("pc.devices") or {}
	local order = noctalia.state.get("pc.order") or {}
	local sel = noctalia.state.get("pc.selected")
	local id = sel
	if not id or not devices[id] then
		id = order[1]
	end
	if id then
		return devices[id]
	end
	return nil
end

local function render()
	local backend = noctalia.state.get("pc.backend") or { available = false }
	local d = selectedDevice()
	local enableCharging = noctalia.getConfig("enable_charging_animation")
	local showDeviceName = noctalia.getConfig("show_device_name") == true
	local batteryDisplay = noctalia.getConfig("battery_display") or "icon_and_percent"

	local children
	if not backend.available then
		-- no backend: dim phone-off glyph + localized status
		children = {
			ui.glyph({ name = "phone-off", color = "on_surface/0.4" }),
			ui.label({ text = t("status.no_backend"), fontSize = 10, color = "on_surface/0.5" }),
		}
	elseif not d then
		children = {
			ui.glyph({ name = "phone-off", color = "on_surface/0.4" }),
			ui.label({ text = t("status.no_devices"), fontSize = 10, color = "on_surface/0.5" }),
		}
	else
		-- connected = paired AND reachable; reachable alone is mere visibility
		local recovering = d.connectionStatus == "reconnecting"
		local reachable = d.isPaired == true and d.isReachable == true and not recovering
		local charge = d.batteryCharge
		local charging = d.batteryCharging == true
		local hasCharge = type(charge) == "number" and charge >= 0

		-- device glyph: unset colour inherits the bar's widget icon colour;
		-- primary when charging, dimmed when offline.
		local glyphColor = nil
		if reachable and charging and enableCharging then
			glyphColor = "primary"
		elseif not reachable then
			glyphColor = "on_surface/0.4"
		end

		local kids = { ui.glyph({ name = glyphFor(d), color = glyphColor }) }
		if showDeviceName then
			local aliasMap = noctalia.state.get("pc.aliasMap") or {}
			local name = aliasMap[d.id] or d.name or "Your-Phone"
			table.insert(kids, ui.label({ text = name, color = glyphColor }))
		end

		if reachable and hasCharge then
			local batColor = nil
			if charging and enableCharging then
				batColor = "primary"
			elseif charge <= 20 then
				batColor = "error"
			end

			if batteryDisplay == "icon_and_percent" or batteryDisplay == "icon" then
				table.insert(
					kids,
					ui.glyph({ name = batteryGlyph(charge, charging), color = batColor })
				)
			end
			if batteryDisplay == "icon_and_percent" or batteryDisplay == "percent" then
				table.insert(
					kids,
					ui.label({
						text = tostring(charge) .. "%",
						color = batColor,
					})
				)
			end
		elseif not reachable and d.isPaired then
			-- Offline status remains visible even when other elements are hidden.
			table.insert(
				kids,
				ui.label({
					text = t(recovering and "status.reconnecting" or "status.offline"),
					fontSize = 10,
					color = "on_surface/0.5",
				})
			)
		end
		children = kids
	end

	local container = barWidget.isVertical() and ui.column or ui.row
	barWidget.render(container({ gap = 5, align = "center" }, children))
end

function update()
	noctalia.setUpdateInterval(2000)
	render()
end

function onClick()
	noctalia.togglePanel(panelId())
end

function onRightClick()
	noctalia.openSettings()
end

noctalia.state.watch("pc.devices", render)
noctalia.state.watch("pc.order", render)
noctalia.state.watch("pc.selected", render)
noctalia.state.watch("pc.backend", render)
noctalia.state.watch("pc.aliasMap", render)
noctalia.state.watch("pc.trTable", render)

render()
