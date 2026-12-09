--!nonstrict
--!nolint FunctionUnused

-- The service persists keyboard preferences and applies Noctalia's primary palette color
-- without needing the panel to be open.
local SharedUtils = require("./lib/shared-utils.luau")
local ENABLED_KEY = "theme_keyboard_sync:enabled"
local LIGHTNESS_KEY = "theme_keyboard_sync:lightness"
local COLOR_KEY = "theme_keyboard_sync:color"
local KEYBOARD_SETTINGS_KEY = "theme_keyboard_sync:keyboard_settings"
local EFFECT_PATH = SharedUtils.EFFECT_PATH
local ZONES_PATH = SharedUtils.ZONES_PATH

-- These guards keep overlapping palette events, sysfs writes, and profile saves from racing.
local enabled = false
local enabledGeneration = 0
local lightness = 50
local syncBusy = false
local syncAgain = false
local writeBusy = false
local writeQueue = {}
local dataPath
local lightnessPath
local keyboardSettingsPath
local keyboardSettings
local keyboardSettingsJson
local keyboardSettingsSaveBusy = false
local keyboardSettingsSavePending
local syncThemeColor

local function trim(value)
	return (value or ""):match("^%s*(.-)%s*$")
end

local function decodeKeyboardSettings(encoded)
	if type(encoded) ~= "string" then
		return nil
	end
	local decoded, err = noctalia.json.decode(encoded)
	if type(decoded) ~= "table" then
		if err then
			noctalia.log("Could not decode keyboard lighting preferences: " .. tostring(err))
		end
		return nil
	end
	local settings = SharedUtils.decodeSettings(decoded)
	if not settings then
		noctalia.log("Ignoring invalid keyboard lighting preferences.")
	end
	return settings
end

-- Store the enabled flag as a small scalar preference through Noctalia's file API.
local function persistEnabled()
	if not dataPath then
		return
	end
	local ok, err = noctalia.writeFile(dataPath, enabled and "true" or "false")
	if not ok then
		noctalia.log("Could not save keyboard theme sync state: " .. tostring(err))
	end
end

-- Replace profile JSON with a temporary file and rename, so interruption cannot leave a
-- partial file. Rapid changes are coalesced to the newest snapshot.
local function persistKeyboardSettings(encoded)
	if not keyboardSettingsPath then
		return
	end
	keyboardSettingsSavePending = encoded
	if keyboardSettingsSaveBusy then
		return
	end
	keyboardSettingsSaveBusy = true
	-- Keep only the newest pending snapshot while a save is in flight.
	local function saveLatest()
		local latest = keyboardSettingsSavePending
		keyboardSettingsSavePending = nil
		if not latest then
			keyboardSettingsSaveBusy = false
			return
		end
		local accepted = noctalia.runAsync({
			"sh",
			"-c",
			"tmp=\"$2.tmp.$$\"; printf '%s\\n' \"$1\" > \"$tmp\" && mv \"$tmp\" \"$2\"",
			"tinted-sense-keyboard-settings",
			latest,
			keyboardSettingsPath,
		}, function(result)
			if result.exitCode ~= 0 then
				noctalia.log("Could not persist keyboard settings: " .. trim(result.stderr))
			end
			saveLatest()
		end, 5000)
		if not accepted then
			noctalia.log("Could not start keyboard settings persistence.")
			saveLatest()
		end
	end
	saveLatest()
end

local function persistLightness()
	if not lightnessPath then
		return
	end
	local ok, err = noctalia.writeFile(lightnessPath, tostring(lightness))
	if not ok then
		noctalia.log("Could not save keyboard theme lightness: " .. tostring(err))
	end
end

-- Serialize complete driver update batches so a restore cannot overlap a theme sync.
local function runWriteSequence(updates, index, succeeded, onComplete)
	local update = updates[index]
	if not update then
		onComplete(succeeded)
		return
	end
	local accepted = noctalia.runAsync({
		"sh",
		"-c",
		"printf '%s\\n' \"$1\" > \"$2\"",
		"tinted-sense-keyboard-write",
		update.value,
		update.path,
	}, function(result)
		local writeSucceeded = result.exitCode == 0
		if not writeSucceeded then
			noctalia.log("Could not update keyboard lighting: " .. trim(result.stderr))
		end
		runWriteSequence(updates, index + 1, succeeded and writeSucceeded, onComplete)
	end, 5000)
	if not accepted then
		noctalia.log("Could not start a keyboard lighting write.")
		runWriteSequence(updates, index + 1, false, onComplete)
	end
end

local startNextWriteSequence
startNextWriteSequence = function()
	if writeBusy then
		return
	end
	local request = table.remove(writeQueue, 1)
	if not request then
		return
	end
	writeBusy = true
	runWriteSequence(request.updates, 1, true, function(succeeded)
		request.onComplete(succeeded)
		writeBusy = false
		startNextWriteSequence()
	end)
end

local function writeSequence(updates, onComplete)
	table.insert(writeQueue, { updates = updates, onComplete = onComplete })
	startNextWriteSequence()
end

-- Palette notifications may arrive while sysfs writes are in progress. Finish the current
-- batch, then run one more sync with the latest palette instead of overlapping writes.
local function finishSync()
	syncBusy = false
	if enabled and syncAgain then
		syncAgain = false
		syncThemeColor()
	end
end

local function writeThemeUpdates(updates, color)
	-- Publish the color only when every requested sysfs write succeeded.
	writeSequence(updates, function(allSucceeded)
		if allSucceeded then
			noctalia.state.set(COLOR_KEY, color)
		end
		finishSync()
	end)
end

local function buildAndWriteUpdates(themeColor, targetLightness, effectText, zonesText, generation)
	if not enabled or generation ~= enabledGeneration then
		finishSync()
		return
	end

	local hex, red, green, blue = SharedUtils.normalizeColor(themeColor, targetLightness)
	if not hex then
		noctalia.log("No valid primary color is available from the active Noctalia palette.")
		finishSync()
		return
	end

	-- Preserve the selected effect and its settings; theme sync replaces only its RGB values.
	local effect = SharedUtils.parseEffect(effectText)
	local zones = SharedUtils.parseZones(zonesText)
	local updates = {}
	-- Animated modes keep their mode and settings; static mode also updates zone colors
	-- when the driver exposes that attribute.
	if effect then
		effect[5], effect[6], effect[7] = red, green, blue
		local effectValues = {}
		for index, value in ipairs(effect) do
			effectValues[index] = tostring(value)
		end
		table.insert(updates, { path = EFFECT_PATH, value = table.concat(effectValues, ",") })
	end
	if zones and (not effect or effect[1] == 0) then
		for index = 1, 4 do
			zones[index] = hex
		end
		table.insert(updates, { path = ZONES_PATH, value = table.concat(zones, ",") })
	end
	if #updates == 0 then
		noctalia.log("No readable keyboard lighting attributes are available for theme sync.")
		finishSync()
		return
	end

	writeThemeUpdates(updates, "#" .. hex)
end

local function applySavedKeyboardSettings(settings, onComplete, generation)
	if not settings then
		if onComplete then
			onComplete(false)
		end
		return
	end
	generation = generation or enabledGeneration

	-- Apply only settings supported by the current driver's readable attributes.
	local function buildUpdates(effectText, zonesText)
		if generation ~= enabledGeneration then
			if onComplete then
				onComplete(false)
			end
			return
		end

		local currentEffect = SharedUtils.parseEffect(effectText)
		local currentZones = SharedUtils.parseZones(zonesText)
		local updates = {}
		if currentEffect then
			local mode = settings.mode
			local color, speed, brightness, direction
			if mode == 0 then
				local hex = settings.static.separateZones
						and settings.static.zoneColors[1]
					or settings.static.color:sub(2)
				local _, red, green, blue = SharedUtils.parseColor(hex)
				color = { red, green, blue }
				speed = currentEffect[2]
				brightness = settings.static.brightness
				direction = currentEffect[4] == 1 and 1 or 2
			else
				local profile = settings.effects[tostring(mode)]
				local _, red, green, blue = SharedUtils.parseColor(profile.color)
				color = { red, green, blue }
				speed = profile.speed
				brightness = profile.brightness
				direction = profile.direction
			end
			local effectValue = table.concat({
				tostring(mode),
				tostring(speed),
				tostring(brightness),
				tostring(direction),
				tostring(color[1]),
				tostring(color[2]),
				tostring(color[3]),
			}, ",")
			table.insert(updates, { path = EFFECT_PATH, value = effectValue })
		end
		if settings.mode == 0 and currentZones then
			local colors = {}
			for index = 1, 4 do
				local hex = settings.static.separateZones
						and settings.static.zoneColors[index]
					or settings.static.color:sub(2)
				colors[index] = hex
			end
			colors[5] = tostring(settings.static.brightness)
			table.insert(updates, { path = ZONES_PATH, value = table.concat(colors, ",") })
		end
		if #updates == 0 then
			noctalia.log("Saved keyboard profile cannot be applied because its sysfs controls are unavailable.")
			if onComplete then
				onComplete(false)
			end
			return
		end
		writeSequence(updates, function(success)
			if onComplete then
				onComplete(success)
			end
		end)
	end

	-- Read each attribute independently because some driver versions expose only one.
	local accepted = noctalia.readFileAsync(EFFECT_PATH, function(effectText)
		local acceptedZones = noctalia.readFileAsync(ZONES_PATH, function(zonesText)
			buildUpdates(effectText, zonesText)
		end)
		if not acceptedZones then
			buildUpdates(effectText, nil)
		end
	end)
	if not accepted then
		local acceptedZones = noctalia.readFileAsync(ZONES_PATH, function(zonesText)
			buildUpdates(nil, zonesText)
		end)
		if not acceptedZones then
			buildUpdates(nil, nil)
		end
	end
end

syncThemeColor = function()
	if not enabled then
		return
	end
	if syncBusy then
		syncAgain = true
		return
	end
	syncBusy = true
	syncAgain = false
	local generation = enabledGeneration
	-- Read the palette once per batch so both supported attributes use the same color.
	local sourceColor = noctalia.getColor("primary")
	if not sourceColor then
		noctalia.log("Could not read the primary color from the active Noctalia palette.")
		finishSync()
		return
	end
	local targetLightness = lightness

	local accepted = noctalia.readFileAsync(EFFECT_PATH, function(effectText)
		local acceptedZones = noctalia.readFileAsync(ZONES_PATH, function(zonesText)
			buildAndWriteUpdates(sourceColor, targetLightness, effectText, zonesText, generation)
		end)
		if not acceptedZones then
			buildAndWriteUpdates(sourceColor, targetLightness, effectText, nil, generation)
		end
	end)
	if not accepted then
		local acceptedZones = noctalia.readFileAsync(ZONES_PATH, function(zonesText)
			buildAndWriteUpdates(sourceColor, targetLightness, nil, zonesText, generation)
		end)
		if not acceptedZones then
			buildAndWriteUpdates(sourceColor, targetLightness, nil, nil, generation)
		end
	end
end

-- Load durable preferences before publishing shared state. The panel subscribes to this
-- state and can then display the saved values even if it opens before the next palette event.
local dataDir, dataDirError = noctalia.pluginDataDir()
if dataDir then
	dataPath = dataDir .. "/keyboard-theme-sync-enabled"
	lightnessPath = dataDir .. "/keyboard-theme-sync-lightness"
	keyboardSettingsPath = dataDir .. "/keyboard-lighting-settings.json"
	local savedState = noctalia.readFile(dataPath)
	enabled = trim(savedState) == "true"
	local savedLightnessText = noctalia.readFile(lightnessPath)
	local savedLightness = tonumber(trim(savedLightnessText))
	if savedLightness then
		lightness = math.floor(math.max(0, math.min(savedLightness, 100)) + 0.5)
	end
	keyboardSettingsJson = noctalia.readFile(keyboardSettingsPath)
	keyboardSettings = decodeKeyboardSettings(keyboardSettingsJson)
	if not keyboardSettings then
		keyboardSettingsJson = nil
	end
elseif dataDirError then
	noctalia.log("Could not locate plugin data directory: " .. tostring(dataDirError))
end
noctalia.state.set(ENABLED_KEY, enabled)
noctalia.state.set(LIGHTNESS_KEY, lightness)
if keyboardSettingsJson then
	noctalia.state.set(KEYBOARD_SETTINGS_KEY, keyboardSettingsJson)
end

-- State watches are the bridge between panel controls, Noctalia's palette hook, and disk.
noctalia.state.watch(ENABLED_KEY, function(value)
	if type(value) ~= "boolean" or value == enabled then
		return
	end
	enabled = value
	enabledGeneration = enabledGeneration + 1
	persistEnabled()
	if enabled then
		syncThemeColor()
	else
		applySavedKeyboardSettings(keyboardSettings, nil, enabledGeneration)
	end
end)

noctalia.state.watch(LIGHTNESS_KEY, function(value)
	local nextLightness = tonumber(value)
	if not nextLightness then
		return
	end
	nextLightness = math.floor(math.max(0, math.min(nextLightness, 100)) + 0.5)
	if nextLightness == lightness then
		return
	end
	lightness = nextLightness
	persistLightness()
	if enabled then
		syncThemeColor()
	end
end)

noctalia.state.watch(KEYBOARD_SETTINGS_KEY, function(value)
	if type(value) ~= "string" or value == keyboardSettingsJson then
		return
	end
	local decoded = decodeKeyboardSettings(value)
	if not decoded then
		noctalia.log("Ignoring invalid keyboard lighting preferences.")
		return
	end
	keyboardSettings = decoded
	keyboardSettingsJson = value
	persistKeyboardSettings(value)
end)

-- Restore the saved lighting first; when sync is enabled, the active theme color is applied
-- after that write completes so startup does not briefly leave the keyboard at an old color.
if keyboardSettings then
	applySavedKeyboardSettings(keyboardSettings, function()
		if enabled then
			syncThemeColor()
		end
	end, enabledGeneration)
elseif enabled then
	syncThemeColor()
end

-- Noctalia resolves this global callback by entry convention; the README hook sends "sync".
function onIpc(event)
	if event == "sync" then
		syncThemeColor()
	end
end