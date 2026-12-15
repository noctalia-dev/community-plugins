--!nonstrict
-- lib/keyboard.luau
-- Owns the 4-zone RGB keyboard state, sysfs I/O (four_zoned_kb + backlight_timeout),
-- keyboard.json persistence, and Keyboard tab UI. Loaded by both service.luau (startup
-- restore) and panel.luau (interactive UI), which run in separate VMs and share state
-- only through keyboard.json and hardware sysfs.

local utils = require("./utils.luau")

local keyboard = {}

-- Sysfs & Storage Paths

local F_PER_ZONE: string = utils.kbPath("per_zone_mode")
local F_FOUR_ZONE: string = utils.kbPath("four_zone_mode")

local STATE_FILE: string = "keyboard.json"
local DEFAULT_HEX: string = "00e5ff"

-- Effect & Direction Metadata

type EffectInfo = {
	id: number,
	label: string,
	usesColor: boolean,
	usesDirection: boolean,
}

-- Matches Linuwu-Sense `four_zone_mode` IDs 1..7 (ID 0 is static mode, handled via `per_zone_mode`).
local EFFECTS: { EffectInfo } = {
	{ id = 1, label = "Breathing", usesColor = true, usesDirection = false },
	{ id = 2, label = "Neon", usesColor = false, usesDirection = false },
	{ id = 3, label = "Wave", usesColor = false, usesDirection = true },
	{ id = 4, label = "Shifting", usesColor = true, usesDirection = true },
	{ id = 5, label = "Zoom", usesColor = true, usesDirection = false },
	{ id = 6, label = "Meteor", usesColor = true, usesDirection = false },
	{ id = 7, label = "Twinkling", usesColor = true, usesDirection = false },
}

local EFFECT_LABELS: { string } = {}
for _, effect in ipairs(EFFECTS) do
	table.insert(EFFECT_LABELS, effect.label)
end

local DIRECTION_LABELS: { string } = { "Right → Left", "Left → Right" }

-- Persistent & Transient State

-- `state` holds committed settings synced to hardware and saved in keyboard.json.
type KeyboardState = {
	mode: "per_zone" | "effect",
	zoneColors: { string },
	brightness: number,
	lastNonZeroBrightness: number,
	effectId: number,
	speed: number,
	direction: number,
	effectHex: string,
	timeoutEnabled: boolean,
}

local state: KeyboardState = {
	mode = "per_zone",
	zoneColors = { DEFAULT_HEX, DEFAULT_HEX, DEFAULT_HEX, DEFAULT_HEX },
	brightness = 100,
	lastNonZeroBrightness = 100,
	effectId = 2,
	speed = 5,
	direction = 1,
	effectHex = DEFAULT_HEX,
	timeoutEnabled = false,
}

local isLoaded: boolean = false
local isLoading: boolean = false
local hasLoadedHints: boolean = false
local hasPerZone: boolean = false
local hasFourZone: boolean = false
local isKbSupported: boolean = false
local isTimeoutSupported: boolean = false
local selectedZone: number = 1

-- Uncommitted UI draft values (isolated from `state` until drag release / explicit apply).
local draftHex: string? = nil
local draftBrightness: number = 100
local draftSpeed: number = 5

-- Write serialization and deduplication: `lastApplied*` skip redundant sysfs writes.
local isWriting: boolean = false
local pendingSync: boolean = false
local pendingRender: (() -> ())? = nil
local lastAppliedModeKey: string = ""
local lastAppliedTimeout: boolean? = nil

-- Formatting & Validation Helpers

-- Strictly validates `#rrggbb` or `#rrggbbaa` and returns 6 lowercase hex digits, or nil if malformed.
local function normalizeHex(raw: unknown): string?
	if type(raw) ~= "string" then
		return nil
	end
	local s = string.lower(noctalia.string.trim(raw))
	if string.sub(s, 1, 1) == "#" then
		s = string.sub(s, 2)
	end
	return string.match(s, "^(%x%x%x%x%x%x)$") or string.match(s, "^(%x%x%x%x%x%x)%x%x$")
end

local function clampInt(raw: unknown, minVal: number, maxVal: number): number?
	if type(raw) ~= "number" then
		return nil
	end
	return math.clamp(math.floor(raw + 0.5), minVal, maxVal)
end

local function hexToRgb(hex: string): (number, number, number)
	return tonumber(string.sub(hex, 1, 2), 16) or 0,
		tonumber(string.sub(hex, 3, 4), 16) or 0,
		tonumber(string.sub(hex, 5, 6), 16) or 0
end

local function rgbToHex(r: number, g: number, b: number): string
	return string.format(
		"%02x%02x%02x",
		math.clamp(math.floor(r), 0, 255),
		math.clamp(math.floor(g), 0, 255),
		math.clamp(math.floor(b), 0, 255)
	)
end

local function resolveSelectIndex(indexStr: string, text: string, options: { string }): number?
	local zeroBased = tonumber(indexStr)
	if zeroBased ~= nil then
		local idx = math.floor(zeroBased) + 1
		if idx >= 1 and idx <= #options then
			return idx
		end
	end
	for idx, label in ipairs(options) do
		if label == text or label == indexStr then
			return idx
		end
	end
	return nil
end

local function setActiveHex(hex: string)
	if state.mode == "per_zone" then
		state.zoneColors[selectedZone] = hex
	else
		state.effectHex = hex
	end
end

local function clampSupportedMode()
	if state.mode == "per_zone" and not hasPerZone and hasFourZone then
		state.mode = "effect"
	elseif state.mode == "effect" and not hasFourZone and hasPerZone then
		state.mode = "per_zone"
	end
end

-- Profile Persistence (pluginDataDir()/keyboard.json)

local function getStateFile(): string?
	local dir = noctalia.pluginDataDir()
	return if dir and dir ~= "" then dir .. "/" .. STATE_FILE else nil
end

local function saveProfile()
	local file = getStateFile()
	if not file then
		return
	end
	local encoded, encodeErr = noctalia.json.encode(state, true)
	if not encoded then
		utils.log("keyboard: failed to encode profile JSON: " .. tostring(encodeErr))
		return
	end
	local ok, writeErr = noctalia.writeFile(file, encoded)
	if not ok then
		utils.log("keyboard: failed to write profile JSON: " .. tostring(writeErr))
	end
end

local function loadProfile(): boolean
	local file = getStateFile()
	if not file or not noctalia.fileExists(file) then
		return false
	end
	local raw = noctalia.readFile(file)
	if not raw or raw == "" then
		return false
	end
	local decoded = noctalia.json.decode(raw)
	if type(decoded) ~= "table" then
		return false
	end

	if decoded.mode == "per_zone" or decoded.mode == "effect" then
		state.mode = decoded.mode
	end
	if type(decoded.zoneColors) == "table" then
		for idx = 1, 4 do
			local hex = normalizeHex(decoded.zoneColors[idx])
			if hex then
				state.zoneColors[idx] = hex
			end
		end
	end

	state.brightness = clampInt(decoded.brightness, 0, 100) or state.brightness
	state.lastNonZeroBrightness = clampInt(decoded.lastNonZeroBrightness, 1, 100) or state.lastNonZeroBrightness
	state.effectId = clampInt(decoded.effectId, 1, #EFFECTS) or state.effectId
	state.speed = clampInt(decoded.speed, 0, 9) or state.speed
	if decoded.direction == 1 or decoded.direction == 2 then
		state.direction = decoded.direction
	end

	local effectHex = normalizeHex(decoded.effectHex)
	if effectHex then
		state.effectHex = effectHex
	end
	if type(decoded.timeoutEnabled) == "boolean" then
		state.timeoutEnabled = decoded.timeoutEnabled
	end

	clampSupportedMode()
	draftBrightness = state.brightness
	draftSpeed = state.speed
	return true
end

-- Serialized Asynchronous Sysfs I/O

-- Formats either `per_zone_mode` (4 hex colors + brightness) or `four_zone_mode`
-- (mode, speed, brightness, direction, r, g, b) for Linuwu-Sense.
local function buildModeWrite(): (string, string)
	clampSupportedMode()
	if state.mode == "per_zone" then
		local payload = string.format(
			"%s,%s,%s,%s,%d",
			state.zoneColors[1],
			state.zoneColors[2],
			state.zoneColors[3],
			state.zoneColors[4],
			state.brightness
		)
		return F_PER_ZONE, payload
	end

	local r, g, b = hexToRgb(state.effectHex)
	local payload =
		string.format("%d,%d,%d,%d,%d,%d,%d", state.effectId, state.speed, state.brightness, state.direction, r, g, b)
	return F_FOUR_ZONE, payload
end

local function probeSupport(): boolean
	hasPerZone = noctalia.fileExists(F_PER_ZONE)
	hasFourZone = noctalia.fileExists(F_FOUR_ZONE)
	isKbSupported = hasPerZone or hasFourZone
	isTimeoutSupported = noctalia.fileExists(utils.sensePath("backlight_timeout"))
	clampSupportedMode()
	return isKbSupported
end

-- Reads live hardware state from sysfs so the panel always reflects reality
-- (including hardware Fn-key adjustments or failed startup restores).
local function readSysfsAsync(onComplete: () -> ())
	local paths: { [string]: string } = {}
	if hasFourZone then
		paths.fourZone = F_FOUR_ZONE
	end
	if hasPerZone then
		paths.perZone = F_PER_ZONE
	end
	if isTimeoutSupported then
		paths.timeout = utils.sensePath("backlight_timeout")
	end

	utils.readFilesAsync(paths, function(data)
		-- Do not clobber in-flight user writes with an older read snapshot.
		if isWriting then
			onComplete()
			return
		end

		if data.perZone then
			local z1, z2, z3, z4, bStr =
				string.match(noctalia.string.trim(data.perZone), "^(%x+),%s*(%x+),%s*(%x+),%s*(%x+),%s*(%d+)$")
			if z1 and z2 and z3 and z4 and bStr then
				local c1 = normalizeHex(z1) or DEFAULT_HEX
				local c2 = normalizeHex(z2) or c1
				local c3 = normalizeHex(z3) or c1
				local c4 = normalizeHex(z4) or c1
				-- Firmware reports all-black when zones are off or overridden; keep saved colors as hints.
				if not (c1 == "000000" and c2 == "000000" and c3 == "000000" and c4 == "000000") then
					state.zoneColors = { c1, c2, c3, c4 }
				end
				state.brightness = math.clamp(tonumber(bStr) or 100, 0, 100)
			end
		end

		if data.fourZone then
			local mStr, sStr, bStr, dStr, rStr, gStr, blStr = string.match(
				noctalia.string.trim(data.fourZone),
				"^(%d+),%s*(%d+),%s*(%d+),%s*(%d+),%s*(%d+),%s*(%d+),%s*(%d+)$"
			)
			if mStr and sStr and bStr and dStr and rStr and gStr and blStr then
				local modeNum = tonumber(mStr) or 0
				local r, g, b = tonumber(rStr) or 0, tonumber(gStr) or 0, tonumber(blStr) or 0
				state.speed = math.clamp(tonumber(sStr) or 5, 0, 9)
				state.direction = if (tonumber(dStr) or 1) == 2 then 2 else 1
				-- Spectrum-only effects (Neon/Wave) report 0,0,0; keep last chosen effect color.
				if r > 0 or g > 0 or b > 0 then
					state.effectHex = rgbToHex(r, g, b)
				end
				-- mode 0 = static (`per_zone_mode`), 1..7 = animated effects.
				if modeNum >= 1 and modeNum <= #EFFECTS then
					state.mode = "effect"
					state.effectId = modeNum
					state.brightness = math.clamp(tonumber(bStr) or 100, 0, 100)
				else
					state.mode = "per_zone"
				end
			end
		end

		local timeout = utils.parseFlag(data.timeout)
		if timeout ~= nil then
			state.timeoutEnabled = timeout
			lastAppliedTimeout = timeout
		end

		clampSupportedMode()
		if state.brightness > 0 then
			state.lastNonZeroBrightness = state.brightness
		end
		draftHex = nil
		draftBrightness = state.brightness
		draftSpeed = state.speed
		local seedPath, seedPayload = buildModeWrite()
		lastAppliedModeKey = seedPath .. ":" .. seedPayload
		onComplete()
	end)
end

local syncHardware: (requestRender: (() -> ())?, silent: boolean?, persistOnSuccess: boolean?) -> ()

-- Serializes sysfs writes so rapid changes coalesce cleanly, persists only verified state,
-- and reverts UI state from live sysfs if a hardware write fails.
syncHardware = function(requestRender: (() -> ())?, silent: boolean?, persistOnSuccess: boolean?)
	if not isKbSupported then
		return
	end
	if isWriting then
		pendingSync = true
		pendingRender = requestRender or pendingRender
		return
	end

	local modePath, modePayload = buildModeWrite()
	local modeKey = modePath .. ":" .. modePayload
	local needsMode = (modeKey ~= lastAppliedModeKey)
	local targetTimeout = state.timeoutEnabled
	local needsTimeout = isTimeoutSupported and (targetTimeout ~= lastAppliedTimeout)

	if not needsMode and not needsTimeout then
		return
	end

	isWriting = true
	local anySuccess = false
	local anyFailure = false

	local function finishSync()
		isWriting = false
		if anyFailure then
			pendingSync = false
			pendingRender = nil
			if requestRender and not isLoading then
				local renderAfterRevert: () -> () = requestRender
				isLoading = true
				readSysfsAsync(function()
					isLoading = false
					-- Only persist after reverting failed fields if another write in this batch succeeded.
					if anySuccess and persistOnSuccess then
						saveProfile()
					end
					renderAfterRevert()
				end)
			end
			return
		end

		if anySuccess and persistOnSuccess then
			saveProfile()
		end

		if pendingSync then
			local nextRender = pendingRender or requestRender
			pendingSync = false
			pendingRender = nil
			syncHardware(nextRender, silent, persistOnSuccess)
		end
	end

	local function writeTimeoutIfNeeded()
		if not needsTimeout then
			finishSync()
			return
		end
		local flag = if targetTimeout then "1" else "0"
		utils.writeSysfs(utils.sensePath("backlight_timeout"), flag, "Keyboard timeout", function(ok: boolean)
			utils.log(string.format("keyboard: timeout=%s (%s)", flag, tostring(ok)))
			if ok then
				lastAppliedTimeout = targetTimeout
				anySuccess = true
			else
				anyFailure = true
			end
			finishSync()
		end, silent)
	end

	if needsMode then
		utils.writeSysfs(modePath, modePayload, "Keyboard backlight", function(ok: boolean)
			utils.log(string.format("keyboard: %s -> %s (%s)", modePath, modePayload, tostring(ok)))
			if ok then
				lastAppliedModeKey = modeKey
				anySuccess = true
			else
				anyFailure = true
			end
			writeTimeoutIfNeeded()
		end, silent)
	else
		writeTimeoutIfNeeded()
	end
end

local function commitState(requestRender: (() -> ())?)
	if state.brightness > 0 then
		state.lastNonZeroBrightness = state.brightness
	end
	if requestRender then
		requestRender()
	end
	syncHardware(requestRender, false, true)
end

-- Initialization & Startup Restoration

-- Called by service.luau on Noctalia startup.
-- Strictly read-only on keyboard.json (never auto-creates it) and silent on sysfs errors.
function keyboard.restoreOnStartup()
	if not probeSupport() then
		return
	end
	if not loadProfile() then
		return
	end
	isLoaded = true
	syncHardware(nil, true, false)
end

-- UI Helpers & Page Render

local function modeTab(key: string, label: string, selected: boolean, onClick: () -> ()): UiNode
	return ui.column({
		key = key,
		flexGrow = 1,
		paddingV = 8,
		paddingH = 10,
		align = "center",
		justify = "center",
		radius = 12,
		fill = if selected then "primary" else "surface_container/0.55",
		border = if selected then "primary/0.45" else "outline_variant/0.35",
		borderWidth = 1,
		onClick = onClick,
	}, {
		ui.label({
			text = label,
			fontSize = 12,
			fontWeight = if selected then "bold" else "medium",
			color = if selected then "on_primary" else "on_surface",
		}),
	})
end

function keyboard.render(requestRender: () -> ()): { UiNode }
	if not isLoaded or not isKbSupported then
		local message = if not isLoaded
			then "Reading keyboard backlight state…"
			else "four_zoned_kb sysfs interface was not found on this device."
		return {
			utils.card(
				"keyboard",
				"4-Zone RGB Keyboard",
				"Linuwu-Sense four_zoned_kb controller",
				ui.label({ text = message, fontSize = 13, color = "on_surface_variant" }),
				nil,
				1
			),
		}
	end

	local activeEffect = EFFECTS[state.effectId] or EFFECTS[1]
	local isPickerEnabled = (state.mode == "per_zone") or activeEffect.usesColor
	local committedHex = if state.mode == "per_zone" then state.zoneColors[selectedZone] else state.effectHex
	local activeHex = draftHex or committedHex

	-- Left Column: Color Picker & Quick Action
	local leftChildren: { UiNode } = {
		ui.colorPicker({
			key = "kb-color-picker",
			width = 248,
			value = "#" .. activeHex,
			alpha = false,
			inputs = "hex",
			swatches = {},
			enabled = isPickerEnabled,
			onChange = function(rawColor: string)
				local hex = normalizeHex(rawColor)
				if hex and hex ~= activeHex then
					draftHex = hex
					requestRender()
				end
			end,
			onChangeEnd = function(rawColor: string)
				local hex = normalizeHex(rawColor) or draftHex
				draftHex = nil
				if hex then
					setActiveHex(hex)
					commitState(requestRender)
				else
					requestRender()
				end
			end,
		}),
	}

	if state.mode == "per_zone" then
		table.insert(
			leftChildren,
			ui.row({
				key = "btn-apply-all-zones",
				paddingV = 6,
				paddingH = 10,
				radius = 10,
				align = "center",
				justify = "center",
				fill = "primary/0.14",
				border = "primary/0.45",
				borderWidth = 1,
				onClick = function()
					local fillHex = activeHex
					draftHex = nil
					state.zoneColors = { fillHex, fillHex, fillHex, fillHex }
					commitState(requestRender)
				end,
			}, {
				ui.label({
					text = "Apply #" .. string.upper(activeHex) .. " to all 4 zones",
					fontSize = 11,
					fontWeight = "semibold",
					color = "primary",
					maxLines = 1,
				}),
			})
		)
	else
		table.insert(
			leftChildren,
			ui.label({
				text = if activeEffect.usesColor
					then "Color applies to " .. activeEffect.label .. " effect"
					else activeEffect.label .. " uses automatic spectrum colors",
				fontSize = 11,
				color = "on_surface_variant",
				maxLines = 1,
			})
		)
	end

	local leftColumn = ui.column({
		width = 268,
		justify = "space_between",
		gap = 6,
		padding = 10,
		radius = 14,
		fill = "surface_container/0.45",
		border = "outline_variant/0.35",
		borderWidth = 1,
	}, leftChildren)

	-- Right Column: Mode Switcher, Zone/Effect Controls, Sliders & Utility Tiles
	local topControls: { UiNode } = {}

	if hasPerZone and hasFourZone then
		table.insert(
			topControls,
			ui.row({ gap = 8 }, {
				modeTab("kb-mode-per-zone", "Static 4-Zone", state.mode == "per_zone", function()
					if state.mode ~= "per_zone" then
						draftHex = nil
						state.mode = "per_zone"
						commitState(requestRender)
					end
				end),
				modeTab("kb-mode-effect", "Animated Effects", state.mode == "effect", function()
					if state.mode ~= "effect" then
						draftHex = nil
						state.mode = "effect"
						commitState(requestRender)
					end
				end),
			})
		)
	end

	if state.mode == "per_zone" then
		local zoneTiles: { UiNode } = {}
		for zone = 1, 4 do
			local selected = (zone == selectedZone)
			local zoneHex = if selected and draftHex then draftHex else state.zoneColors[zone]
			table.insert(
				zoneTiles,
				ui.column({
					key = "kb-zone-" .. tostring(zone),
					flexGrow = 1,
					paddingV = 20,
					paddingH = 8,
					gap = 5,
					align = "center",
					justify = "center",
					radius = 12,
					fill = if selected then "primary/0.14" else "surface_container/0.55",
					border = if selected then "primary/0.65" else "outline_variant/0.35",
					borderWidth = 1,
					onClick = function()
						if selectedZone ~= zone then
							draftHex = nil
							selectedZone = zone
							requestRender()
						end
					end,
				}, {
					ui.box({ width = 24, height = 4, radius = 2, fill = "#" .. zoneHex }),
					ui.label({
						text = "Zone " .. tostring(zone),
						fontSize = 12,
						fontWeight = if selected then "semibold" else "medium",
						color = "on_surface",
					}),
					ui.label({ text = "#" .. string.upper(zoneHex), fontSize = 10, color = "on_surface_variant" }),
				})
			)
		end

		table.insert(topControls, ui.box({ height = 6 }))
		table.insert(topControls, ui.row({ gap = 8 }, zoneTiles))
	else
		table.insert(
			topControls,
			ui.row({ gap = 10 }, {
				ui.column({ flexGrow = 1, gap = 4 }, {
					ui.label({
						text = "Effect mode",
						fontSize = 12,
						fontWeight = "medium",
						color = "on_surface_variant",
					}),
					ui.select({
						key = "select-kb-effect",
						options = EFFECT_LABELS,
						-- Noctalia ui.select uses 0-based selectedIndex; EFFECTS is 1-based.
						selectedIndex = state.effectId - 1,
						controlSize = "sm",
						onChange = function(index: string, text: string)
							local nextId = resolveSelectIndex(index, text, EFFECT_LABELS)
							if nextId and nextId ~= state.effectId then
								draftHex = nil
								state.effectId = nextId
								commitState(requestRender)
							end
						end,
					}),
				}),
				ui.column({ flexGrow = 1, gap = 4 }, {
					ui.label({ text = "Direction", fontSize = 12, fontWeight = "medium", color = "on_surface_variant" }),
					ui.select({
						key = "select-kb-direction",
						options = DIRECTION_LABELS,
						selectedIndex = state.direction - 1,
						controlSize = "sm",
						enabled = activeEffect.usesDirection,
						onChange = function(index: string, text: string)
							local nextDirection = resolveSelectIndex(index, text, DIRECTION_LABELS)
							if nextDirection and nextDirection ~= state.direction then
								state.direction = nextDirection
								commitState(requestRender)
							end
						end,
					}),
				}),
			})
		)
	end

	table.insert(
		topControls,
		utils.slider(
			"slider-kb-brightness",
			"Brightness",
			tostring(draftBrightness) .. "%",
			0,
			100,
			draftBrightness,
			function(v)
				draftBrightness = v
				requestRender()
			end,
			function()
				state.brightness = draftBrightness
				commitState(requestRender)
			end
		)
	)

	if state.mode == "effect" then
		table.insert(
			topControls,
			utils.slider(
				"slider-kb-speed",
				"Effect speed",
				tostring(draftSpeed) .. " / 9",
				0,
				9,
				draftSpeed,
				function(v)
					draftSpeed = v
					requestRender()
				end,
				function()
					state.speed = draftSpeed
					commitState(requestRender)
				end
			)
		)
	end

	local isBacklightOn = (state.brightness > 0)
	local utilityRow = ui.row({ gap = 10 }, {
		utils.tile(
			"tile-kb-backlight",
			"sun",
			"Backlight",
			if isBacklightOn then "On" else "Off",
			true,
			isBacklightOn,
			function()
				local nextBrightness = if state.brightness > 0 then 0 else state.lastNonZeroBrightness
				state.brightness = nextBrightness
				draftBrightness = nextBrightness
				commitState(requestRender)
			end,
			98
		),
		utils.tile(
			"tile-kb-timeout",
			"clock",
			"30s timeout",
			if state.timeoutEnabled then "On" else "Off",
			isTimeoutSupported,
			state.timeoutEnabled,
			function()
				state.timeoutEnabled = not state.timeoutEnabled
				commitState(requestRender)
			end,
			98
		),
		utils.tile("tile-kb-reset", "refresh", "Reset", "Cyan · 100%", true, false, function()
			draftHex = nil
			state.zoneColors = { DEFAULT_HEX, DEFAULT_HEX, DEFAULT_HEX, DEFAULT_HEX }
			state.effectHex = DEFAULT_HEX
			state.brightness = 100
			state.lastNonZeroBrightness = 100
			state.speed = 5
			state.direction = 1
			draftBrightness = 100
			draftSpeed = 5
			commitState(requestRender)
		end, 98),
	})

	local body = ui.row({ flexGrow = 1, gap = 14, align = "stretch" }, {
		leftColumn,
		ui.column({ flexGrow = 1, justify = "space_between", gap = 10 }, {
			ui.column({ gap = 8 }, topControls),
			utilityRow,
		}),
	})

	return {
		utils.card(
			"keyboard",
			"4-Zone RGB Keyboard",
			"Zone colors, animated effects, and backlight illumination",
			body,
			nil,
			1
		),
	}
end

-- Page Lifecycle

function keyboard.onOpen(requestRender: () -> ())
	if not probeSupport() then
		isLoaded = true
		requestRender()
		return
	end
	if isLoading or isWriting then
		requestRender()
		return
	end

	-- Seed non-hardware-recoverable hints (e.g. `lastNonZeroBrightness` and fallback colors
	-- when the backlight is currently off) once before overlaying live sysfs state.
	if not hasLoadedHints then
		hasLoadedHints = true
		loadProfile()
	end

	isLoading = true
	readSysfsAsync(function()
		isLoading = false
		isLoaded = true
		requestRender()
	end)
end

function keyboard.onRefresh(requestRender: () -> ())
	if isLoading or isWriting then
		return
	end
	if not probeSupport() then
		isLoaded = true
		requestRender()
		return
	end
	isLoading = true
	readSysfsAsync(function()
		isLoading = false
		isLoaded = true
		requestRender()
	end)
end

function keyboard.onClose()
	-- Discard uncommitted drafts if the panel or tab closes mid-interaction.
	draftHex = nil
	draftBrightness = state.brightness
	draftSpeed = state.speed
end

return keyboard
