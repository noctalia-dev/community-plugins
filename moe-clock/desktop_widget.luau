--!nonstrict
-- Moe Clock desktop widget for Noctalia v5.
-- Ported from kilobyt1/moe-clock-plasmoid using Moe-Counter sprite themes.

local Themes = require("./themes.luau")

local function getBool(key: string, default: boolean): boolean
	local val = noctalia.getConfig(key)
	if val == nil then
		return default
	end
	return val == true
end

local function getInt(key: string, default: number): number
	local val = tonumber(noctalia.getConfig(key))
	if val == nil then
		return default
	end
	return math.floor(val)
end

local function buildDigit(slotIndex: number, themeId: string, themeInfo: Themes.ThemeInfo, digit: string, height: number)
	local ratio = themeInfo.ratios[digit] or 0.55
	local width = math.max(12, math.floor(height * ratio + 0.5))

	return ui.image({
		key = "digit_" .. tostring(slotIndex),
		path = "assets/themes/" .. themeId .. "/" .. digit .. "." .. themeInfo.ext,
		width = width,
		height = height,
		fit = "contain",
	})
end

local function buildColon(slotIndex: number, themeId: string, themeInfo: Themes.ThemeInfo, height: number, visible: boolean)
	local opacity = if visible then 1.0 else 0.2

	if themeInfo.hasColon then
		local ratio = themeInfo.colonRatio or 0.45
		local width = math.max(10, math.floor(height * ratio + 0.5))
		return ui.image({
			key = "colon_" .. tostring(slotIndex),
			path = "assets/themes/" .. themeId .. "/colon." .. themeInfo.ext,
			width = width,
			height = height,
			fit = "contain",
			opacity = opacity,
		})
	end

	local dotSize = math.max(5, math.floor(height * 0.11 + 0.5))
	local dotGap = math.max(4, math.floor(height * 0.14 + 0.5))
	local slotWidth = math.max(10, math.floor(height * 0.24 + 0.5))
	local borderWidth = math.max(1, math.floor(dotSize * 0.18 + 0.5))
	local radius = math.floor(dotSize / 2)

	return ui.column({
		key = "colon_" .. tostring(slotIndex),
		width = slotWidth,
		height = height,
		gap = dotGap,
		align = "center",
		justify = "center",
		opacity = opacity,
	}, {
		ui.box({
			key = "dot_top",
			width = dotSize,
			height = dotSize,
			radius = radius,
			fill = "#FFFFFF",
			border = "#111111",
			borderWidth = borderWidth,
		}),
		ui.box({
			key = "dot_bottom",
			width = dotSize,
			height = dotSize,
			radius = radius,
			fill = "#FFFFFF",
			border = "#111111",
			borderWidth = borderWidth,
		}),
	})
end

local lastRenderKey = ""

function update()
	local themeId = tostring(noctalia.getConfig("theme") or "moebooru")
	local use24h = getBool("use_24h", true)
	local showSeconds = getBool("show_seconds", false)
	local showColon = getBool("show_colon", true)
	local blinkColon = getBool("blink_colon", true)
	local height = math.clamp(getInt("sprite_height", 140), 24, 360)
	local spacing = math.clamp(getInt("sprite_spacing", 4), 0, 48)
	local showBackground = getBool("show_background", false)

	local timeFmt = if showSeconds
		then (if use24h then "%H:%M:%S" else "%I:%M:%S")
		else (if use24h then "%H:%M" else "%I:%M")
	local timeStr = noctalia.formatTime(timeFmt)
	local sec = tonumber(noctalia.formatTime("%S")) or 0
	local colonVisible = (not blinkColon) or (sec % 2 == 0)

	local renderKey = table.concat({
		themeId,
		timeStr,
		tostring(showColon),
		tostring(colonVisible),
		tostring(height),
		tostring(spacing),
		tostring(showBackground),
	}, "|")

	if renderKey == lastRenderKey then
		return
	end
	lastRenderKey = renderKey

	local themeInfo = Themes.get(themeId)
	local children = {}
	local slotIndex = 0

	for i = 1, #timeStr do
		local ch = string.sub(timeStr, i, i)
		if ch == ":" then
			if showColon then
				slotIndex += 1
				table.insert(children, buildColon(slotIndex, themeId, themeInfo, height, colonVisible))
			end
		else
			slotIndex += 1
			table.insert(children, buildDigit(slotIndex, themeId, themeInfo, ch, height))
		end
	end

	desktopWidget.render(
		ui.row({
			gap = spacing,
			align = "center",
			padding = if showBackground then 12 else 4,
			radius = if showBackground then 16 else 0,
			fill = if showBackground then "surface_container" else nil,
		}, children)
	)
end

desktopWidget.setWantsSecondTicks(true)
update()
