--!nonstrict

local M = {}

-- Linuwu Sense exposes static zone colors and effects through these two driver attributes.
M.ROOT = "/sys/module/linuwu_sense/drivers/platform:acer-wmi/acer-wmi/four_zoned_kb"
M.EFFECT_PATH = M.ROOT .. "/four_zone_mode"
M.ZONES_PATH = M.ROOT .. "/per_zone_mode"

-- Remove whitespace from both ends of the value.
local function trim(value)
	return (value or ""):match("^%s*(.-)%s*$")
end

-- Driver values are comma-separated; trim each field before validating it.
function M.splitCsv(value)
	local parts = {}
	for part in string.gmatch(value or "", "[^,]+") do
		table.insert(parts, trim(part))
	end
	return parts
end

-- Accept a six-digit RGB value with or without '#'. Return normalized hex plus channels.
function M.parseColor(color)
	local hex = type(color) == "string" and color:match("^#?(%x%x%x%x%x%x)$")
	if not hex then
		return nil
	end
	return hex:upper(), tonumber(hex:sub(1, 2), 16), tonumber(hex:sub(3, 4), 16), tonumber(hex:sub(5, 6), 16)
end

function M.hexToRgb(color)
	local _, red, green, blue = M.parseColor(color)
	return red, green, blue
end

-- Format integer RGB channels as the uppercase hex form used by the panel.
function M.rgbToHex(red, green, blue)
	return string.format("#%02X%02X%02X", red, green, blue)
end

-- four_zone_mode: mode, speed, brightness, direction, red, green, blue.
-- Reject out-of-range values before either the UI or service uses the driver data.
function M.parseEffect(value)
	local parts = M.splitCsv(value)
	if #parts ~= 7 then
		return nil
	end
	local values = {}
	for index, part in ipairs(parts) do
		values[index] = tonumber(part)
	end
	if
		not values[1]
		or values[1] < 0
		or values[1] > 7
		or not values[2]
		or values[2] < 0
		or values[2] > 9
		or not values[3]
		or values[3] < 0
		or values[3] > 100
		or not values[4]
		or (values[4] ~= 0 and values[4] ~= 1 and values[4] ~= 2)
		or not values[5]
		or values[5] < 0
		or values[5] > 255
		or not values[6]
		or values[6] < 0
		or values[6] > 255
		or not values[7]
		or values[7] < 0
		or values[7] > 255
	then
		return nil
	end
	return values
end

-- per_zone_mode: four six-digit RGB values followed by brightness, all comma-separated.
function M.parseZones(value)
	local parts = M.splitCsv(value)
	local brightness = tonumber(parts[5])
	if #parts ~= 5 or not brightness or brightness < 0 or brightness > 100 then
		return nil
	end
	for index = 1, 4 do
		local color = parts[index]
		if not color:match("^%x%x%x%x%x%x$") then
			return nil
		end
		parts[index] = color:upper()
	end
	parts[5] = tostring(math.floor(brightness))
	return parts
end

-- Validate the persisted profile at the boundary, then return a normalized copy for callers.
-- Check the saved schema and round numeric values before either entrypoint uses it.
function M.decodeSettings(decoded)
	if type(decoded) ~= "table" or decoded.version ~= 1 then
		return nil
	end
	local mode = tonumber(decoded.mode)
	local static = decoded.static
	if not mode or mode < 0 or mode > 7 or type(static) ~= "table" then
		return nil
	end
	local staticColor = type(static.color) == "string" and M.parseColor(static.color)
	local brightness = tonumber(static.brightness)
	if
		not staticColor
		or not brightness
		or brightness < 0
		or brightness > 100
		or type(static.separateZones) ~= "boolean"
		or type(static.zoneColors) ~= "table"
	then
		return nil
	end

	local zoneColors = {}
	for index = 1, 4 do
		local color = type(static.zoneColors[index]) == "string" and M.parseColor(static.zoneColors[index])
		if not color then
			return nil
		end
		zoneColors[index] = color
	end

	local effects = {}
	if type(decoded.effects) == "table" then
		for effectMode = 1, 7 do
			local profile = decoded.effects[tostring(effectMode)]
			if type(profile) == "table" then
				local color = type(profile.color) == "string" and M.parseColor(profile.color)
				local speed = tonumber(profile.speed)
				local effectBrightness = tonumber(profile.brightness)
				local direction = tonumber(profile.direction)
				if
					not color
					or not speed
					or speed < 0
					or speed > 9
					or not effectBrightness
					or effectBrightness < 0
					or effectBrightness > 100
					or not direction
					or (direction ~= 1 and direction ~= 2)
				then
					return nil
				end
				effects[tostring(effectMode)] = {
					color = "#" .. color,
					speed = math.floor(speed + 0.5),
					brightness = math.floor(effectBrightness + 0.5),
					direction = math.floor(direction + 0.5),
				}
			end
		end
	end
	mode = math.floor(mode + 0.5)
	if mode > 0 and not effects[tostring(mode)] then
		return nil
	end
	local selectedZone = tonumber(decoded.selectedZone)
	return {
		version = 1,
		mode = mode,
		selectedZone = selectedZone and math.floor(math.max(1, math.min(selectedZone, 4)) + 0.5) or 1,
		static = {
			color = "#" .. staticColor,
			brightness = math.floor(brightness + 0.5),
			separateZones = static.separateZones,
			zoneColors = zoneColors,
		},
		effects = effects,
	}
end

-- Keep the palette hue and set the requested HSL lightness. Grayscale colors have no
-- meaningful hue, so leave them untouched rather than tinting black, white, or gray.
function M.normalizeColor(color, targetLightness)
	local hex, red, green, blue = M.parseColor(color)
	if not hex then
		return nil
	end
	if red == green and green == blue then
		return hex, red, green, blue
	end

	local r, g, b = red / 255, green / 255, blue / 255
	local maximum = math.max(r, g, b)
	local minimum = math.min(r, g, b)
	local delta = maximum - minimum
	local hue
	if maximum == r then
		hue = ((g - b) / delta) % 6
	elseif maximum == g then
		hue = (b - r) / delta + 2
	else
		hue = (r - g) / delta + 4
	end
	hue = (hue * 60) % 360

	local light = math.max(0, math.min(targetLightness, 100)) / 100
	local chroma = 1 - math.abs(2 * light - 1)
	local secondary = chroma * (1 - math.abs((hue / 60) % 2 - 1))
	local sectorRed, sectorGreen, sectorBlue
	if hue < 60 then
		sectorRed, sectorGreen, sectorBlue = chroma, secondary, 0
	elseif hue < 120 then
		sectorRed, sectorGreen, sectorBlue = secondary, chroma, 0
	elseif hue < 180 then
		sectorRed, sectorGreen, sectorBlue = 0, chroma, secondary
	elseif hue < 240 then
		sectorRed, sectorGreen, sectorBlue = 0, secondary, chroma
	elseif hue < 300 then
		sectorRed, sectorGreen, sectorBlue = secondary, 0, chroma
	else
		sectorRed, sectorGreen, sectorBlue = chroma, 0, secondary
	end
	local offset = light - chroma / 2
	red = math.floor((sectorRed + offset) * 255 + 0.5)
	green = math.floor((sectorGreen + offset) * 255 + 0.5)
	blue = math.floor((sectorBlue + offset) * 255 + 0.5)
	return string.format("%02X%02X%02X", red, green, blue), red, green, blue
end

return M
