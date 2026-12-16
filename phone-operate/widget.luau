-- widget.luau
-- Phone Operate - bar widget: device glyph + optional name + battery status,
-- in the bar's widget colour (charging -> primary when "Show Charging Fill" is
-- on, low -> error, offline -> dimmed).
-- Left-click opens the panel; right-click opens settings.

local common = require("./lib/common.luau")

local t = common.t

-- Read the bar orientation once at script root (same pattern as pomodoro/procmon):
-- isVertical() is only valid in the entry render context and returns false when
-- called from a state.watch callback. Re-reading it on every render makes a
-- vertical bar flip between row and column, so the widget contents jitter.
local isVertical = barWidget.isVertical()

local function render()
	local backend = noctalia.state.get("pc.backend") or { available = false }
	local d = common.selectedDevice()
	local enableCharging = noctalia.getConfig("enable_charging_animation")
	local showDeviceName = noctalia.getConfig("show_device_name") == true
	local batteryDisplay = noctalia.getConfig("battery_display") or "icon_and_percent"

	local children
	if not d then
		-- no device (regardless of backend availability): offline glyph + status
		children = {
			ui.glyph({ name = "phone-off", color = "on_surface/0.4" }),
			ui.label({ text = t("status.no_devices"), fontSize = 10,
				color = "on_surface/0.5" }),
		}
	elseif d.source == "adb" then
		-- adb device: usb/wifi glyph + name (no battery)
		-- unset colour inherits the bar's widget icon colour; dim when offline
		local glyphColor = nil
		if not d.isReachable then glyphColor = "on_surface/0.4" end
		local kids = {
			ui.glyph({ name = d.transport == "wifi" and "wifi" or "usb", color = glyphColor }),
		}
		if showDeviceName then
			table.insert(kids, ui.label({ text = d.name, color = glyphColor }))
		end
		if not d.isReachable then
			table.insert(kids, ui.label({ text = t("status.offline"),
				fontSize = 10, color = "on_surface/0.5" }))
		end
		children = kids
	else
		local reachable = d.isPaired == true and d.isReachable == true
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

		local kids = { ui.glyph({ name = common.deviceGlyph(d), color = glyphColor }) }
		if showDeviceName then
			local aliasMap = noctalia.state.get("pc.aliasMap") or {}
			local name = aliasMap[d.id] or d.name or "Your-Phone"
			table.insert(kids, ui.label({ text = name, color = glyphColor }))
		end

		if reachable and hasCharge then
			local batColor = nil
			if charging and enableCharging then batColor = "primary"
			elseif charge <= 20 then batColor = "error" end

			if batteryDisplay == "icon_and_percent" or batteryDisplay == "icon" then
				table.insert(kids, ui.glyph({ name = common.batteryGlyph(charge, charging),
					color = batColor }))
			end
			if batteryDisplay == "icon_and_percent" or batteryDisplay == "percent" then
				table.insert(kids, ui.label({
					text = tostring(charge) .. "%", color = batColor,
				}))
			end
		elseif not reachable and d.isPaired then
			table.insert(kids, ui.label({ text = t("status.offline"),
				fontSize = 10, color = "on_surface/0.5" }))
		end
		children = kids
	end

	local container = isVertical and ui.column or ui.row
	barWidget.render(container({ gap = 5, align = "center" }, children))
end

function update()
	noctalia.setUpdateInterval(2000)
	render()
end

function onClick()
	noctalia.togglePanel(common.panelId())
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
