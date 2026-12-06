--!nonstrict

local M = {}

-- Build only controls reported as available by the panel's sysfs probe.
function M.build(state, components)
	-- The panel passes a state snapshot. This builder creates UI nodes without changing it.
	-- The panel passes a state snapshot. This builder creates UI nodes without changing it.
	local sections = {}
	local tiles = {}
	if state.boolAvailable.battery_limiter then
		table.insert(
			tiles,
			components.powerTile(state, "Charge limit", "battery-charging", "battery_limiter", "onBatteryLimiterTileClicked")
		)
	end
	if state.boolAvailable.boot_animation_sound then
		table.insert(tiles, components.powerTile(state, "Boot sound", "volume-2", "boot_animation_sound", "onBootSoundTileClicked"))
	end
	if state.boolAvailable.lcd_override then
		table.insert(tiles, components.powerTile(state, "LCD override", "device-desktop", "lcd_override", "onLcdOverrideTileClicked"))
	end

	local overview = { components.gpuPrimeRunRow(state) }
	if #tiles > 0 then
		table.insert(overview, ui.row({ gap = 10, align = "stretch", minWidth = 0 }, tiles))
	end
	table.insert(sections, ui.column({ gap = 10, align = "stretch" }, overview))

	local performance = {}
	if state.profileAvailable then
		table.insert(
			performance,
			components.card("Thermal profile", "System platform profile", "gauge", {
				ui.select({ options = state.profileChoices, selectedIndex = state.profileIndex, onChange = "onProfileSelected" }),
			}, 1)
		)
	end
	if state.fanAvailable then
		table.insert(
			performance,
			components.card("Fan speeds", "CPU and GPU cooling", "wind", {
				components.valueSlider("CPU fan", state.fanValues[1], "%", 0, 100, "onCpuFanChanged"),
				components.valueSlider("GPU fan", state.fanValues[2], "%", 0, 100, "onGpuFanChanged"),
				ui.label({ text = "0 = automatic · 1–100 = manual", fontSize = 12, color = "on_surface_variant" }),
			}, 1)
		)
	end
	if #performance > 0 then
		table.insert(sections, ui.row({ gap = 12, align = "stretch", minWidth = 0 }, performance))
	end

	-- Calibration and USB charging are intentionally secondary and can be hidden in settings.
	if state.showAllSettings then
		local secondary = {}
		if state.calibrationAvailable then
			local calibrationLabel = state.calibrationRunning and "Calibration is running" or "Calibration is stopped"
			local calibrationVariant = state.calibrationRunning and "destructive" or "primary"
			table.insert(
				secondary,
				components.card("Battery calibration", "Keep AC connected throughout calibration", "battery-cog", {
					ui.label({
						text = "Charges to 100%, drains to 0%, then recharges to improve battery percentage accuracy.",
						color = "on_surface_variant",
						maxLines = 3,
					}),
					ui.row({ gap = 10, align = "center" }, {
						ui.label({ text = calibrationLabel, color = "on_surface_variant", flexGrow = 1 }),
						ui.button({
							text = state.calibrationRunning and "Stop" or "Start",
							variant = calibrationVariant,
							onClick = "onCalibrationClicked",
						}),
					}),
				}, 1)
			)
		end
		if state.usbAvailable then
			table.insert(
				secondary,
				components.card("USB charging", "Power the USB port while the laptop is off", "usb", {
					ui.label({
						text = "Choose the battery threshold at which USB power stops.",
						color = "on_surface_variant",
					}),
					ui.select({
						options = { "Off", "10%", "20%", "30%" },
						selectedIndex = math.floor(state.usbLimit / 10),
						onChange = "onUsbLimitSelected",
					}),
				}, 1)
			)
		end
		if #secondary > 0 then
			table.insert(sections, ui.row({ gap = 12, align = "stretch", minWidth = 0 }, secondary))
		end
	end

	return sections
end

return M
