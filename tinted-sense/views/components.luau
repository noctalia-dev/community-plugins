--!nonstrict

local M = {}

-- Shared visual building blocks keep spacing, borders, and typography consistent across tabs.
-- Cards accept content nodes so each tab can compose its own controls.
function M.card(title, subtitle, glyph, children, flexGrow)
	local header = {
		ui.row({ width = 34, height = 34, fill = "primary/0.14", radius = 11, align = "center", justify = "center" }, {
			ui.glyph({ name = glyph, size = 17, color = "primary" }),
		}),
		ui.column({ gap = 2, flexGrow = 1 }, {
			ui.label({ text = title, fontWeight = "semibold", color = "on_surface" }),
			ui.label({ text = subtitle, fontSize = 12, color = "on_surface_variant" }),
		}),
	}
	local content = {
		ui.row({ gap = 10, align = "center" }, header),
		ui.separator({ thickness = 1, color = "outline_variant/0.4", spacing = 2 }),
	}
	for _, child in ipairs(children) do
		table.insert(content, child)
	end
	return ui.column({
		gap = 12,
		align = "stretch",
		flexGrow = flexGrow,
		minWidth = 0,
		padding = 14,
		fill = "surface_container/0.55",
		radius = 16,
		border = "outline_variant/0.35",
		borderWidth = 1,
	}, content)
end

-- Show the current hardware status, with a stronger treatment for errors.
-- Show the current hardware status, with a stronger treatment for errors.
function M.statusCard(status, isError)
	return ui.column({
		gap = 8,
		padding = 14,
		fill = isError and "error/0.12" or "primary/0.12",
		radius = 16,
		border = isError and "error/0.28" or "primary/0.25",
		borderWidth = 1,
	}, {
		ui.row({ gap = 10, align = "center" }, {
			ui.glyph({
				name = isError and "alert-triangle" or "device-laptop",
				size = 20,
				color = isError and "error" or "primary",
			}),
			ui.label({
				text = "Hardware warning",
				fontWeight = "semibold",
				color = "error",
				flexGrow = 1,
			}),
		}),
		ui.label({ text = status, color = "on_surface_variant", maxLines = 3 }),
	})
end

-- `callback` is a panel handler name resolved by Noctalia when the tile is clicked.
-- `callback` is a panel handler name resolved by Noctalia when the tile is clicked.
function M.toggleTile(title, icon, enabled, callback)
	local color = enabled and "primary" or "on_surface_variant"
	return ui.column({
		gap = 4,
		height = 82,
		flexGrow = 1,
		minWidth = 0,
		padding = 8,
		align = "center",
		justify = "center",
		fill = enabled and "primary/0.16" or "surface_container/0.7",
		radius = 12,
		border = enabled and "primary/0.5" or "outline_variant/0.45",
		borderWidth = 1,
		onClick = callback,
		tooltip = enabled and (title .. " is enabled") or (title .. " is disabled"),
	}, {
		ui.glyph({ name = icon, size = 17, color = color }),
		ui.label({
			text = title,
			fontSize = 11,
			fontWeight = "medium",
			color = "on_surface",
			textAlign = "center",
			maxLines = 1,
		}),
		ui.label({ text = enabled and "On" or "Off", fontSize = 10, color = color, textAlign = "center" }),
	})
end

-- Bind a generic tile to one boolean value in the detected-control state.
-- Bind a generic tile to one boolean value in the detected-control state.
function M.powerTile(state, title, icon, key, callback)
	return M.toggleTile(title, icon, state.boolValues[key] == true, callback)
end

-- Disable the picker visually and interactively while theme sync owns the color.
-- Disable the picker visually and interactively while theme sync owns the color.
function M.colorField(label, color, callback, enabled)
	return ui.column({ gap = 6, align = "stretch" }, {
		ui.label({ text = label, fontSize = 12, color = "on_surface_variant" }),
		ui.colorPicker({
			value = color,
			inputs = "hex",
			enabled = enabled ~= false,
			opacity = enabled == false and 0.45 or 1,
			onChange = callback,
		}),
	})
end

-- Keep the current value beside the slider while the user adjusts it.
-- Keep the current value beside the slider while the user adjusts it.
function M.valueSlider(label, value, suffix, minimum, maximum, callback)
	return ui.column({ gap = 6, align = "stretch" }, {
		ui.row({ align = "center", justify = "space_between" }, {
			ui.label({ text = label, color = "on_surface", fontWeight = "medium" }),
			ui.label({ text = tostring(value) .. suffix, color = "primary", fontWeight = "semibold" }),
		}),
		ui.slider({ min = minimum, max = maximum, step = 1, value = value, onChange = callback }),
	})
end

-- Keep GPU identity/status and the app launcher together in the overview row.
-- Keep GPU identity/status and the app launcher together in the overview row.
function M.gpuPrimeRunRow(state)
	local gpuStatusColor = state.gpuRuntimeStatus:lower() == "suspended" and "primary" or "tertiary"
	return ui.row({
		key = "gpu-prime-run-row",
		gap = 12,
		align = "center",
		justify = "start",
		minWidth = 0,
		paddingV = 22,
	}, {
		ui.column({ flexGrow = 1, minWidth = 0, gap = 1 }, {
			ui.label({ text = "GPU", color = "on_surface", fontWeight = "medium" }),
			ui.label({
				text = state.gpuVendor,
				fontSize = 10,
				color = "on_surface_variant",
				maxLines = 1,
				tooltip = state.gpuVendor,
			}),
			ui.label({
				text = state.gpuModel,
				fontSize = 10,
				color = "on_surface_variant",
				maxLines = 1,
				tooltip = state.gpuModel,
			}),
		}),
		ui.row({
			height = 52,
			gap = 7,
			align = "center",
			justify = "center",
			tooltip = state.gpuRuntimeDetail,
		}, {
			ui.box({ width = 8, height = 8, fill = gpuStatusColor, radius = 4 }),
			ui.label({ text = state.gpuRuntimeStatus, color = gpuStatusColor, fontWeight = "medium" }),
		}),
		ui.label({ text = "Prime-run:", color = "on_surface", fontWeight = "medium" }),
		ui.input({
			key = "prime-run-app-input-" .. tostring(state.primeRunInputGeneration),
			value = state.primeRunApp,
			width = 240,
			height = 52,
			flexGrow = 1,
			enabled = not state.primeRunBusy,
			onChange = "onPrimeRunAppChanged",
			onSubmit = "onPrimeRunAppSubmitted",
		}),
	})
end

return M
