--!nonstrict

local M = {}

-- Callback strings are resolved by panel.luau. Keep the labels and callback order aligned.
local EFFECT_NAMES = { "Static", "Breathing", "Neon", "Wave", "Shifting", "Zoom", "Meteor", "Twinkling" }
local DIRECTIONS = { "Left to right", "Right to left" }
local ZONE_NAMES = { "Zone 1", "Zone 2", "Zone 3", "Zone 4" }
local ZONE_CALLBACKS = {
	"onSelectZone1Clicked",
	"onSelectZone2Clicked",
	"onSelectZone3Clicked",
	"onSelectZone4Clicked",
}

function M.build(state, components)
	-- The panel passes a state snapshot. This builder creates UI nodes without changing it.
	-- The panel passes a state snapshot. This builder creates UI nodes without changing it.
	local sections = {}
	local tiles = {}
	if state.boolAvailable.backlight_timeout then
		table.insert(
			tiles,
			components.powerTile(state, "Backlight timeout", "keyboard", "backlight_timeout", "onBacklightTimeoutTileClicked")
		)
	end
	if state.zoneAvailable or state.effectAvailable then
		table.insert(
			tiles,
			components.toggleTile(
				"Theme color sync",
				"palette",
				state.themeKeyboardSyncEnabled,
				"onThemeColorSyncTileClicked"
			)
		)
		table.insert(
			tiles,
			ui.column({ flexGrow = 2, minWidth = 0, height = 82, padding = 8, gap = 5, justify = "center" }, {
				ui.row({ align = "center", justify = "space_between" }, {
					ui.label({ text = "Theme lightness", fontSize = 11, color = "on_surface_variant" }),
					ui.label({
						text = tostring(state.themeKeyboardLightness) .. "%",
						fontSize = 11,
						fontWeight = "semibold",
						color = "primary",
					}),
				}),
				ui.slider({
					min = 0,
					max = 100,
					step = 1,
					value = state.themeKeyboardLightness,
					onChange = "onThemeKeyboardLightnessChanged",
				}),
			})
		)
	end
	if #tiles > 0 then
		table.insert(sections, ui.row({ gap = 10, align = "stretch", minWidth = 0 }, tiles))
	end

	-- Keep the sync tile visible when the driver has no writable lighting controls, but don't
	-- build color/effect controls unless at least one lighting attribute was detected.
	if not (state.zoneAvailable or state.effectAvailable) then
		return sections
	end

	local colors = {}
	local settings = {}
	if state.effectAvailable then
		table.insert(
			settings,
			ui.column({ gap = 3 }, {
				ui.label({ text = "Lighting mode", fontWeight = "semibold", color = "on_surface" }),
				ui.label({
					text = "Choose a static or animated effect.",
					fontSize = 12,
					color = "on_surface_variant",
				}),
			})
		)
		table.insert(
			settings,
			ui.select({
				options = EFFECT_NAMES,
				selectedIndex = state.effectMode,
				onChange = "onEffectModeSelected",
			})
		)
	end

	table.insert(
		colors,
		ui.column({ gap = 3 }, {
			ui.label({ text = "Color", fontWeight = "semibold", color = "on_surface" }),
			ui.label({
				text = state.effectMode == 0
						and state.separateZoneColors
						and state.zoneAvailable
						and "Select a zone, then choose its color."
					or "Choose the color used by this lighting mode.",
				fontSize = 12,
				color = "on_surface_variant",
			}),
		})
	)
	-- Separate zone editing is only meaningful for static mode; animated modes use one color.
	if state.effectMode == 0 and state.separateZoneColors and state.zoneAvailable then
		local zoneButtons = {}
		for index, name in ipairs(ZONE_NAMES) do
			table.insert(
				zoneButtons,
				ui.column({
					flexGrow = 1,
					minWidth = 0,
					gap = 6,
					padding = 8,
					align = "center",
					fill = state.selectedZone == index and "primary/0.12" or "surface_container/0.55",
					radius = 11,
					border = state.selectedZone == index and "primary/0.55" or "outline_variant/0.35",
					borderWidth = 1,
					onClick = ZONE_CALLBACKS[index],
				}, {
					ui.box({ width = 28, height = 18, fill = state.zoneColors[index], radius = 6 }),
					ui.label({
						text = name,
						fontSize = 11,
						color = state.selectedZone == index and "primary" or "on_surface_variant",
					}),
				})
			)
		end
		table.insert(colors, ui.row({ gap = 6, align = "stretch", minWidth = 0 }, zoneButtons))
		table.insert(
			colors,
			components.colorField(
				ZONE_NAMES[state.selectedZone],
				state.themeKeyboardSyncEnabled and state.themeKeyboardColor or state.zoneColors[state.selectedZone],
				"onSelectedZoneColorChanged",
				not state.themeKeyboardSyncEnabled
			)
		)
	else
		local color = state.themeKeyboardSyncEnabled and state.themeKeyboardColor
			or (state.effectMode == 0 and state.staticColor or state.effectColor)
		local callback = state.effectMode == 0 and "onStaticColorChanged" or "onEffectColorChanged"
		local label = state.effectMode == 0 and "Color for all zones" or "Effect color"
		table.insert(colors, components.colorField(label, color, callback, not state.themeKeyboardSyncEnabled))
	end

	-- Show only controls that affect the selected mode. This avoids settings that appear
	-- editable but are ignored by the driver's current effect.
	if state.effectMode == 0 then
		if state.zoneAvailable then
			table.insert(
				settings,
				ui.row({ gap = 10, align = "center" }, {
					ui.column({ gap = 3, flexGrow = 1 }, {
						ui.label({ text = "Separate zone colors", color = "on_surface", fontWeight = "medium" }),
						ui.label({
							text = "Choose each zone independently.",
							color = "on_surface_variant",
							fontSize = 12,
						}),
					}),
					ui.toggle({ checked = state.separateZoneColors, onChange = "onSeparateZoneColorsChanged" }),
				})
			)
		end
		table.insert(
			settings,
			components.valueSlider("Brightness", state.staticBrightness, "%", 0, 100, "onStaticBrightnessChanged")
		)
	else
		table.insert(
			settings,
			components.valueSlider("Effect speed", state.effectSpeed, "", 0, 9, "onEffectSpeedChanged")
		)
		table.insert(
			settings,
			components.valueSlider("Brightness", state.effectBrightness, "%", 0, 100, "onEffectBrightnessChanged")
		)
		if state.effectMode == 3 or state.effectMode == 4 then
			table.insert(
				settings,
				ui.row({ gap = 10, align = "center" }, {
					ui.label({ text = "Direction", color = "on_surface", fontWeight = "medium", flexGrow = 1 }),
					ui.select({
						options = DIRECTIONS,
						selectedIndex = state.effectDirection - 1,
						onChange = "onEffectDirectionSelected",
					}),
				})
			)
		end
	end

	local keyboardCardContents = {
		ui.row({ gap = 14, align = "stretch", minWidth = 0 }, {
			ui.column({
				flexGrow = 1,
				minWidth = 0,
				padding = 12,
				gap = 8,
				align = "stretch",
				fill = "surface_container/0.35",
				radius = 14,
				border = "outline_variant/0.3",
				borderWidth = 1,
			}, colors),
			ui.column({
				flexGrow = 1,
				minWidth = 0,
				padding = 12,
				gap = 12,
				align = "stretch",
				fill = "surface_container/0.35",
				radius = 14,
				border = "outline_variant/0.3",
				borderWidth = 1,
			}, settings),
		}),
	}
	table.insert(
		sections,
		components.card(
			"Keyboard lighting",
			"Choose an effect, then tune only its relevant controls",
			"keyboard",
			keyboardCardContents
		)
	)
	return sections
end

return M
