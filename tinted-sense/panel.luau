--!nonstrict
--!nolint FunctionUnused

-- Panel flow: probe optional sysfs controls, render the selected tab from local state,
-- then persist changes through the serialized async writer below.
local SharedUtils = require("./lib/shared-utils.luau")
local ViewComponents = require("./views/components.luau")
local PowerView = require("./views/power-tab.luau")
local KeyboardView = require("./views/keyboard-tab.luau")
local PROFILE_PATH = "/sys/firmware/acpi/platform_profile"
local PROFILE_CHOICES_PATH = "/sys/firmware/acpi/platform_profile_choices"
local MODULE_ROOTS = {
	"/sys/module/linuwu_sense/drivers/platform:acer-wmi/acer-wmi/predator_sense",
	"/sys/module/linuwu_sense/drivers/platform:acer-wmi/acer-wmi/nitro_sense",
}
local KEYBOARD_ROOT = SharedUtils.ROOT
local DEFAULT_GPU_PCI_ADDRESS = "0000:01:00.0"
local LEGACY_GPU_STATUS_COMMAND = "cat /sys/bus/pci/devices/0000:01:00.0/power/runtime_status"
local DEFAULT_PRIME_RUN_COMMAND = "prime-run"

-- Binary controls are probed on both Predator and Nitro driver paths.
local BOOLEAN_ATTRIBUTES = {
	"backlight_timeout",
	"battery_limiter",
	"boot_animation_sound",
	"lcd_override",
}
local USB_LIMITS = { 0, 10, 20, 30 }

-- Keep the latest panel values here. The view modules receive a snapshot and return UI;
-- callbacks in this entrypoint decide when those values should be written to sysfs.
local paths: { [string]: string } = {}
local boolValues: { [string]: boolean } = {}
local boolAvailable: { [string]: boolean } = {}
local profileChoices = {}
local profileIndex = 0
local profileAvailable = false
local fanValues = { 0, 0 }
local fanAvailable = false
local fanWriteVersion = 0
local fanWriteBusy = false
local keyboardWriteVersion = 0
local keyboardWriteBusy = false
local keyboardSettingsJson = nil
local keyboardEffectProfiles = {}
local themeKeyboardSyncEnabled = false
local themeKeyboardLightness = 50
local themeKeyboardColor = nil
local activeTab = "power"
local showAllSettings = false
local calibrationRunning = false
local calibrationAvailable = false
local usbLimit = 0
local usbAvailable = false
local zoneColors = { "#FFFFFF", "#FFFFFF", "#FFFFFF", "#FFFFFF" }
local zoneBrightness = 100
local zoneAvailable = false
local separateZoneColors = false
local selectedZone = 1
local staticColor = "#FFFFFF"
local staticBrightness = 100
local effectColor = "#FFFFFF"
local effectMode = 0
local effectSpeed = 1
local effectBrightness = 100
local effectDirection = 2
local effectAvailable = false
local loadGeneration = 0
local panelOpen = false
local status = "Looking for Linuwu Sense controls..."
local statusIsError = false
local detectedCount = 0
local gpuPciAddress = DEFAULT_GPU_PCI_ADDRESS
local gpuStatusCommand = ""
local primeRunCommand = DEFAULT_PRIME_RUN_COMMAND
local gpuVendor = ""
local gpuModel = ""
local gpuNameGeneration = 0
local gpuRuntimeStatus = "Checking"
local gpuRuntimeDetail = ""
local gpuStatusPending = false
local primeRunApp = ""
local primeRunInputGeneration = 0
local primeRunBusy = false
local writeQueue = {}
local writeBusy = false
local render
local applyKeyboardLighting
local processWriteQueue
local updateGpuRuntimeStatus
local updateGpuName

-- These helpers don't touch the host; they normalize values from config, commands, and sysfs.
local function trim(value)
	return (value or ""):match("^%s*(.-)%s*$")
end

local function clamp(value, minimum, maximum)
	return math.max(minimum, math.min(value, maximum))
end

local function isValidPciAddress(address)
	return type(address) == "string" and address:match("^%x%x%x%x:%x%x:%x%x%.%x$")
end

-- Parse quoted arguments into argv; never use a shell to interpret user-entered commands.
local function parseCommandLine(command)
	local arguments = {}
	local current = {}
	local quote = nil
	local escaping = false
	local started = false

	for index = 1, #command do
		local character = command:sub(index, index)
		if escaping then
			table.insert(current, character)
			escaping = false
			started = true
		elseif character == "\\" and quote ~= "'" then
			escaping = true
			started = true
		elseif quote then
			if character == quote then
				quote = nil
			else
				table.insert(current, character)
			end
		elseif character == "'" or character == '"' then
			quote = character
			started = true
		elseif character:match("%s") then
			if started then
				table.insert(arguments, table.concat(current))
				current = {}
				started = false
			end
		else
			table.insert(current, character)
			started = true
		end
	end

	if escaping or quote then
		return nil, "Finish the quoted or escaped argument."
	end
	if started then
		table.insert(arguments, table.concat(current))
	end
	if #arguments == 0 then
		return nil, "Enter a command."
	end
	return arguments
end

local function loadPluginSettings()
	local configuredGpuCommand = noctalia.getConfig("gpu_status_command")
	local configuredGpuAddress = noctalia.getConfig("gpu_pci_address")
	local configuredPrimeRun = noctalia.getConfig("prime_run_command")
	showAllSettings = noctalia.getConfig("show_all_settings") == true
	gpuPciAddress = type(configuredGpuAddress) == "string"
			and trim(configuredGpuAddress) ~= ""
			and string.lower(trim(configuredGpuAddress))
		or DEFAULT_GPU_PCI_ADDRESS
	gpuStatusCommand = type(configuredGpuCommand) == "string" and configuredGpuCommand or ""
	-- Treat the old hard-coded default as unset so the PCIe-address setting remains authoritative.
	if trim(gpuStatusCommand) == LEGACY_GPU_STATUS_COMMAND then
		gpuStatusCommand = ""
	end
	primeRunCommand = type(configuredPrimeRun) == "string" and configuredPrimeRun or DEFAULT_PRIME_RUN_COMMAND
end

local function setStatus(message, isError)
	status = message
	statusIsError = isError == true
end

-- All writes use the same queue so rapid UI changes cannot race one another.
-- Each request carries its own completion handlers for optimistic UI updates.
local function writeAttribute(path, value, label, onSuccess, onFailure)
	table.insert(writeQueue, {
		path = path,
		value = value,
		label = label,
		onSuccess = onSuccess,
		onFailure = onFailure,
	})
	processWriteQueue()
end

-- Sysfs writes are serialized to avoid overlapping updates; values and paths remain
-- separate argv entries rather than being interpolated into the shell script.
processWriteQueue = function()
	if writeBusy or #writeQueue == 0 then
		return
	end

	local request = table.remove(writeQueue, 1)
	writeBusy = true
	setStatus("Updating " .. request.label .. "...", false)
	if panelOpen then
		render()
	end

	local finished = false
	local function complete(result)
		if finished then
			return
		end
		finished = true
		writeBusy = false
		if result.exitCode ~= 0 then
			if request.onFailure then
				request.onFailure()
			end
			local detail = trim(result.stderr)
			if result.timedOut then
				detail = "command timed out"
			elseif detail == "" then
				detail = "write failed"
			end
			setStatus(
				"Couldn't update " .. request.label .. ": " .. detail .. ". Check your Linuwu Sense sysfs permissions.",
				true
			)
		else
			if request.onSuccess then
				request.onSuccess()
			else
				setStatus(request.label .. " updated.", false)
			end
		end
		if panelOpen then
			render()
		end
		processWriteQueue()
	end

	local accepted = noctalia.runAsync({
		"sh",
		"-c",
		'printf \'%s\\n\' "$1" > "$2"',
		"linuwu-sense-write",
		request.value,
		request.path,
	}, complete, 5000)
	if not accepted then
		complete({
			exitCode = 1,
			stderr = "could not start asynchronous sysfs writer",
			timedOut = false,
		})
	end
end

-- Return a fresh array so the saved profile cannot share the panel's mutable zone-color table.
local function copyZoneColors(colors)
	local copied = {}
	for index = 1, 4 do
		copied[index] = colors[index]
	end
	return copied
end

local function saveCurrentEffectProfile()
	if effectMode == 0 then
		return
	end
	keyboardEffectProfiles[tostring(effectMode)] = {
		color = effectColor,
		speed = effectSpeed,
		brightness = effectBrightness,
		direction = effectDirection,
	}
end

local function currentKeyboardSettings()
	saveCurrentEffectProfile()
	-- This versioned shape is also validated and consumed by the background service.
	return {
		version = 1,
		mode = effectMode,
		selectedZone = selectedZone,
		static = {
			color = staticColor,
			brightness = staticBrightness,
			separateZones = separateZoneColors,
			zoneColors = copyZoneColors(zoneColors),
		},
		effects = keyboardEffectProfiles,
	}
end

local function persistKeyboardSettings()
	local encoded, err = noctalia.json.encode(currentKeyboardSettings())
	if not encoded then
		noctalia.log("Could not encode keyboard lighting preferences: " .. tostring(err))
		return
	end
	keyboardSettingsJson = encoded
	noctalia.state.set("theme_keyboard_sync:keyboard_settings", encoded)
end

-- Saved preferences take precedence over the values reported by the driver.
-- This restores the user's selected mode and sliders when the panel is opened.
local function restoreKeyboardSettings(encoded)
	if type(encoded) ~= "string" then
		return false
	end
	local decoded, err = noctalia.json.decode(encoded)
	if type(decoded) ~= "table" then
		if err then
			noctalia.log("Could not decode saved keyboard lighting preferences: " .. tostring(err))
		end
		return false
	end
	local settings = SharedUtils.decodeSettings(decoded)
	if not settings then
		noctalia.log("Ignoring invalid saved keyboard lighting preferences.")
		return false
	end

	staticColor = settings.static.color
	staticBrightness = settings.static.brightness
	zoneBrightness = settings.static.brightness
	separateZoneColors = settings.static.separateZones
	for index = 1, 4 do
		zoneColors[index] = "#" .. settings.static.zoneColors[index]
	end
	selectedZone = settings.selectedZone
	keyboardEffectProfiles = settings.effects
	effectMode = settings.mode
	if effectMode > 0 then
		local profile = keyboardEffectProfiles[tostring(effectMode)]
		if profile then
			effectColor = profile.color
			effectSpeed = profile.speed
			effectBrightness = profile.brightness
			effectDirection = profile.direction
		end
	end
	return true
end

local function parseFan(value)
	local parts = SharedUtils.splitCsv(value)
	if #parts ~= 2 then
		return nil, nil
	end
	local cpu = tonumber(parts[1])
	local gpu = tonumber(parts[2])
	if not cpu or not gpu or cpu < 0 or cpu > 100 or gpu < 0 or gpu > 100 then
		return nil, nil
	end
	return cpu, gpu
end

-- A control is available only after its current sysfs value passes validation. This keeps
-- unsupported attributes hidden on models that expose only part of the driver interface.
local function applyControls(results)
	paths = {}
	detectedCount = 0
	for _, attribute in ipairs({
		"fan_speed",
		"battery_calibration",
		"usb_charging",
		"backlight_timeout",
		"battery_limiter",
		"boot_animation_sound",
		"lcd_override",
	}) do
		paths[attribute] = nil
	end
	local choicesText = results.profile_choices
	local currentProfile = results.profile_current
	profileChoices = {}
	if choicesText then
		for choice in string.gmatch(choicesText, "%S+") do
			table.insert(profileChoices, choice)
		end
	end
	profileAvailable = currentProfile ~= nil and #profileChoices > 0
	profileIndex = 0
	if currentProfile then
		for index, choice in ipairs(profileChoices) do
			if choice == currentProfile then
				profileIndex = index - 1
				break
			end
		end
	end
	if profileAvailable then
		detectedCount = detectedCount + 1
	end

	fanAvailable = false
	for index, root in ipairs(MODULE_ROOTS) do
		local value = results["module" .. index .. ".fan_speed"]
		if value and not fanAvailable then
			local cpu, gpu = parseFan(value)
			if cpu and gpu then
				paths.fan_speed = root .. "/fan_speed"
				fanValues = { cpu, gpu }
				fanAvailable = true
				detectedCount = detectedCount + 1
			end
		end
	end

	for _, attribute in ipairs(BOOLEAN_ATTRIBUTES) do
		boolAvailable[attribute] = false
		for index, root in ipairs(MODULE_ROOTS) do
			local value = results["module" .. index .. "." .. attribute]
			if value == "0" or value == "1" then
				paths[attribute] = root .. "/" .. attribute
				boolValues[attribute] = value == "1"
				boolAvailable[attribute] = true
				detectedCount = detectedCount + 1
				break
			end
		end
	end

	calibrationAvailable = false
	for index, root in ipairs(MODULE_ROOTS) do
		local value = results["module" .. index .. ".battery_calibration"]
		if value == "0" or value == "1" then
			paths.battery_calibration = root .. "/battery_calibration"
			calibrationRunning = value == "1"
			calibrationAvailable = true
			detectedCount = detectedCount + 1
			break
		end
	end

	usbAvailable = false
	for index, root in ipairs(MODULE_ROOTS) do
		local value = tonumber(results["module" .. index .. ".usb_charging"])
		for _, limit in ipairs(USB_LIMITS) do
			if value == limit then
				paths.usb_charging = root .. "/usb_charging"
				usbLimit = limit
				usbAvailable = true
				detectedCount = detectedCount + 1
				break
			end
		end
		if usbAvailable then
			break
		end
	end

	zoneAvailable = false
	-- per_zone_mode is four six-digit RGB colors followed by a brightness percentage.
	local zoneValue = results.per_zone_mode
	if zoneValue then
		local parts = SharedUtils.parseZones(zoneValue)
		if parts then
			paths.per_zone_mode = KEYBOARD_ROOT .. "/per_zone_mode"
			for index = 1, 4 do
				local color = parts[index]
				zoneColors[index] = "#" .. color:upper()
			end
			zoneBrightness = tonumber(parts[5]) or zoneBrightness
			zoneAvailable = true
			detectedCount = detectedCount + 1
		end
	end

	effectAvailable = false
	-- four_zone_mode uses seven comma-separated fields: mode, speed, brightness,
	-- direction, then the red/green/blue channels.
	local effectValue = results.four_zone_mode
	if effectValue then
		local values = SharedUtils.parseEffect(effectValue)
		if values then
			paths.four_zone_mode = KEYBOARD_ROOT .. "/four_zone_mode"
			effectMode = math.floor(values[1])
			effectSpeed = math.floor(values[2])
			effectBrightness = math.floor(values[3])
			-- 1 maps to left-to-right; 0 and 2 map to right-to-left in the UI.
			effectDirection = values[4] == 1 and 1 or 2
			effectColor = SharedUtils.rgbToHex(math.floor(values[5]), math.floor(values[6]), math.floor(values[7]))
			effectAvailable = true
			detectedCount = detectedCount + 1
		end
	end

	if zoneAvailable then
		staticColor = zoneColors[1]
		staticBrightness = zoneBrightness
	elseif effectAvailable then
		staticColor = effectColor
		staticBrightness = effectBrightness
	end
	if keyboardSettingsJson then
		restoreKeyboardSettings(keyboardSettingsJson)
	elseif effectMode > 0 then
		saveCurrentEffectProfile()
	end

	if detectedCount > 0 then
		setStatus(
			"Detected " .. tostring(detectedCount) .. " available controls. Changes apply directly to sysfs.",
			false
		)
	else
		setStatus(
			"No valid sysfs values were read. Check the module paths and this user's read permissions, then refresh.",
			true
		)
	end
end

local function loadControls()
	loadGeneration = loadGeneration + 1
	local generation = loadGeneration
	local requests = {}
	local function addRequest(key, path)
		table.insert(requests, { key = key, path = path })
	end

	addRequest("profile_choices", PROFILE_CHOICES_PATH)
	addRequest("profile_current", PROFILE_PATH)
	for index, root in ipairs(MODULE_ROOTS) do
		for _, attribute in ipairs({
			"fan_speed",
			"battery_calibration",
			"usb_charging",
			"backlight_timeout",
			"battery_limiter",
			"boot_animation_sound",
			"lcd_override",
		}) do
			addRequest("module" .. index .. "." .. attribute, root .. "/" .. attribute)
		end
	end
	addRequest("per_zone_mode", KEYBOARD_ROOT .. "/per_zone_mode")
	addRequest("four_zone_mode", KEYBOARD_ROOT .. "/four_zone_mode")

	paths = {}
	detectedCount = 0
	profileAvailable = false
	fanAvailable = false
	calibrationAvailable = false
	usbAvailable = false
	zoneAvailable = false
	effectAvailable = false
	for _, attribute in ipairs(BOOLEAN_ATTRIBUTES) do
		boolAvailable[attribute] = false
	end
	setStatus("Scanning hardware attributes asynchronously...", false)
	render()

	-- Read one path at a time to keep host I/O predictable. A generation token makes
	-- callbacks from an older refresh harmless if the user refreshes again before it ends.
	local results = {}
	local function readAt(index)
		if generation ~= loadGeneration then
			return
		end
		local request = requests[index]
		if not request then
			applyControls(results)
			if panelOpen then
				render()
			end
			return
		end

		local finished = false
		local function finish(contents)
			if finished then
				return
			end
			finished = true
			if generation ~= loadGeneration then
				return
			end
			results[request.key] = contents ~= nil and trim(contents) or nil
			readAt(index + 1)
		end
		local accepted = noctalia.readFileAsync(request.path, function(contents, _err)
			finish(contents)
		end)
		if not accepted then
			finish(nil)
		end
	end
	readAt(1)
end

-- Convert mutable panel state to the smaller view-state contract used by the tab builders.
-- Callback names in the returned tree are resolved against globals in this entrypoint.
render = function()
	local viewState = {
		boolValues = boolValues,
		boolAvailable = boolAvailable,
		profileChoices = profileChoices,
		profileIndex = profileIndex,
		profileAvailable = profileAvailable,
		fanValues = fanValues,
		fanAvailable = fanAvailable,
		gpuVendor = gpuVendor,
		gpuModel = gpuModel,
		gpuRuntimeStatus = gpuRuntimeStatus,
		gpuRuntimeDetail = gpuRuntimeDetail,
		primeRunInputGeneration = primeRunInputGeneration,
		primeRunApp = primeRunApp,
		primeRunBusy = primeRunBusy,
		showAllSettings = showAllSettings,
		calibrationAvailable = calibrationAvailable,
		calibrationRunning = calibrationRunning,
		usbAvailable = usbAvailable,
		usbLimit = usbLimit,
		themeKeyboardSyncEnabled = themeKeyboardSyncEnabled,
		themeKeyboardLightness = themeKeyboardLightness,
		themeKeyboardColor = themeKeyboardColor,
		zoneAvailable = zoneAvailable,
		effectAvailable = effectAvailable,
		zoneColors = zoneColors,
		separateZoneColors = separateZoneColors,
		selectedZone = selectedZone,
		staticColor = staticColor,
		staticBrightness = staticBrightness,
		effectColor = effectColor,
		effectMode = effectMode,
		effectSpeed = effectSpeed,
		effectBrightness = effectBrightness,
		effectDirection = effectDirection,
	}
	local sections = activeTab == "power" and PowerView.build(viewState, ViewComponents)
		or KeyboardView.build(viewState, ViewComponents)
	local headerActions = {
		ui.button({
			glyph = "refresh",
			tooltip = "Refresh hardware state",
			variant = "ghost",
			onClick = "onRefreshClicked",
		}),
		ui.button({ glyph = "close", tooltip = "Close panel", variant = "ghost", onClick = "onCloseClicked" }),
	}
	local panelChildren = {
		ui.row({ align = "center", gap = 10 }, {
			ui.column({ gap = 2, flexGrow = 1 }, {
				ui.label({ text = "Tinted Sense", fontSize = 20, fontWeight = "bold", color = "on_surface" }),
				ui.label({ text = "Predator · Nitro control center", fontSize = 12, color = "on_surface_variant" }),
			}),
			table.unpack(headerActions),
		}),
		ui.row({ gap = 8, align = "stretch" }, {
			ui.button({
				text = "Power & display",
				glyph = "bolt",
				flexGrow = 1,
				controlSize = "md",
				variant = activeTab == "power" and "primary" or "ghost",
				selected = activeTab == "power",
				onClick = "onPowerTabClicked",
			}),
			ui.button({
				text = "Keyboard",
				glyph = "keyboard",
				flexGrow = 1,
				controlSize = "md",
				variant = activeTab == "keyboard" and "primary" or "ghost",
				selected = activeTab == "keyboard",
				onClick = "onKeyboardTabClicked",
			}),
		}),
	}
	if statusIsError then
		table.insert(panelChildren, ViewComponents.statusCard(status, statusIsError))
	end
	table.insert(panelChildren, ui.scroll({ flexGrow = 1, minHeight = 0, gap = 14, align = "stretch" }, sections))
	panel.render(ui.column({ flexGrow = 1, minHeight = 0, gap = 18, align = "stretch" }, panelChildren))
end

-- Noctalia calls update once per second while second ticks are enabled. Run a one-shot
-- command each time instead of leaving a long-running `watch` process behind.
updateGpuRuntimeStatus = function()
	if not panelOpen or gpuStatusPending then
		return
	end

	local function showStatus(value, detail)
		if gpuRuntimeStatus ~= value or gpuRuntimeDetail ~= detail then
			gpuRuntimeStatus = value
			gpuRuntimeDetail = detail
			if panelOpen then
				render()
			end
		end
	end

	local command
	if trim(gpuStatusCommand) == "" then
		if not isValidPciAddress(gpuPciAddress) then
			showStatus("Invalid address", "Check the configured PCIe address.")
			return
		end
		command = { "cat", "/sys/bus/pci/devices/" .. gpuPciAddress .. "/power/runtime_status" }
	else
		local parseError
		command, parseError = parseCommandLine(gpuStatusCommand)
		if not command then
			showStatus("Unavailable", parseError)
			return
		end
	end
	if command[1] == "watch" then
		showStatus("Invalid command", "Use a one-shot command; the panel polls it once per second.")
		return
	end

	gpuStatusPending = true
	local accepted = noctalia.runAsync(command, function(result)
		gpuStatusPending = false
		if result.exitCode == 0 then
			local value = trim(result.stdout)
			if value == "" then
				showStatus("Unknown", "The status command returned no output.")
			else
				value = value:sub(1, 1):upper() .. value:sub(2):lower()
				showStatus(value, "Updated every second while this panel is open.")
			end
		else
			local detail = trim(result.stderr)
			if result.timedOut then
				detail = "The status command timed out."
			elseif detail == "" then
				detail = "The status command exited with code " .. tostring(result.exitCode) .. "."
			end
			showStatus("Unavailable", detail)
		end
	end, 1500)
	if not accepted then
		gpuStatusPending = false
		showStatus("Unavailable", "Could not start the GPU status command.")
	end
end

updateGpuName = function()
	gpuNameGeneration = gpuNameGeneration + 1
	local generation = gpuNameGeneration
	if not isValidPciAddress(gpuPciAddress) then
		gpuVendor = "Invalid PCIe address"
		gpuModel = ""
		if panelOpen then
			render()
		end
		return
	end

	gpuVendor = ""
	gpuModel = ""
	if not noctalia.commandExists("udevadm") then
		gpuVendor = "PCIe device"
		gpuModel = gpuPciAddress
		if panelOpen then
			render()
		end
		return
	end

	-- udevadm reads the PCI device's database properties without probing it with lspci.
	local accepted = noctalia.runAsync({
		"udevadm",
		"info",
		"--query=property",
		"--path=/sys/bus/pci/devices/" .. gpuPciAddress,
	}, function(result)
		if generation ~= gpuNameGeneration then
			return
		end
		if result.exitCode == 0 then
			for line in string.gmatch(result.stdout or "", "[^\r\n]+") do
				local vendor = line:match("^ID_VENDOR_FROM_DATABASE=(.*)$")
				local model = line:match("^ID_MODEL_FROM_DATABASE=(.*)$")
				if vendor then
					gpuVendor = trim(vendor)
				elseif model then
					gpuModel = trim(model)
				end
			end
		end
		if gpuVendor == "" and gpuModel == "" then
			gpuVendor = "PCIe device"
			gpuModel = gpuPciAddress
		end
		if panelOpen then
			render()
		end
	end, 3000)
	if not accepted then
		gpuVendor = "PCIe device"
		gpuModel = gpuPciAddress
		if panelOpen then
			render()
		end
	end
end

-- Lifecycle entry points and named UI handlers must remain global for Noctalia to resolve them.
function onOpen(_context)
	panelOpen = true
	themeKeyboardSyncEnabled = noctalia.state.get("theme_keyboard_sync:enabled") == true
	themeKeyboardColor = noctalia.state.get("theme_keyboard_sync:color")
	restoreKeyboardSettings(noctalia.state.get("theme_keyboard_sync:keyboard_settings"))
	local savedLightness = tonumber(noctalia.state.get("theme_keyboard_sync:lightness"))
	if savedLightness then
		themeKeyboardLightness = clamp(math.floor(savedLightness + 0.5), 0, 100)
	end
	loadPluginSettings()
	loadControls()
	panel.setWantsSecondTicks(true)
	updateGpuName()
	updateGpuRuntimeStatus()
end

function onClose()
	panelOpen = false
	panel.setWantsSecondTicks(false)
end

function update()
	updateGpuRuntimeStatus()
end

local function launchPrimeRunApp(applicationCommand)
	if primeRunBusy then
		return
	end

	local prefix, prefixError = parseCommandLine(primeRunCommand)
	if not prefix then
		noctalia.notifyError("Tinted Sense", "Could not launch the app: " .. prefixError)
		return
	end
	local application, applicationError = parseCommandLine(applicationCommand)
	if not application then
		noctalia.notifyError("Tinted Sense", "Could not launch the app: " .. applicationError)
		return
	end

	-- Parse both configured prefix and user input into argv, then pass them positionally.
	-- The shell only launches "$@" in the background; neither input is evaluated as shell code.
	local commandArguments = {}
	for _, argument in ipairs(prefix) do
		table.insert(commandArguments, argument)
	end
	for _, argument in ipairs(application) do
		table.insert(commandArguments, argument)
	end

	local launchCommand = {
		"sh",
		"-c",
		'"$@" </dev/null >/dev/null 2>&1 &',
		"tinted-sense-launch",
	}
	for _, argument in ipairs(commandArguments) do
		table.insert(launchCommand, argument)
	end

	primeRunBusy = true
	render()
	local accepted = noctalia.runAsync(launchCommand, function(result)
		primeRunBusy = false
		if result.exitCode ~= 0 then
			local detail = trim(result.stderr)
			if detail == "" then
				detail = "The launcher exited with code " .. tostring(result.exitCode) .. "."
			end
			noctalia.notifyError("Tinted Sense", "Could not launch the app: " .. detail)
		end
		if panelOpen then
			render()
		end
	end, 5000)
	if not accepted then
		primeRunBusy = false
		noctalia.notifyError("Tinted Sense", "Could not start the launcher command.")
		render()
	end
end

function onPrimeRunAppChanged(value)
	primeRunApp = value
	render()
end

function onPrimeRunAppSubmitted(value)
	primeRunApp = ""
	primeRunInputGeneration = primeRunInputGeneration + 1
	render()
	launchPrimeRunApp(value)
end

-- A config change can affect the GPU address and commands, so refresh both GPU displays.
function onConfigChanged()
	loadPluginSettings()
	gpuRuntimeStatus = "Checking"
	gpuRuntimeDetail = ""
	if panelOpen then
		render()
	end
	updateGpuName()
	updateGpuRuntimeStatus()
end

function onRefreshClicked()
	loadControls()
	updateGpuName()
	updateGpuRuntimeStatus()
end

function onCloseClicked()
	panel.close()
end

-- Switching tabs only changes what is rendered; it does not restart the hardware scan.
function onPowerTabClicked()
	activeTab = "power"
	render()
end

function onKeyboardTabClicked()
	activeTab = "keyboard"
	render()
end

function onProfileSelected(index)
	local nextIndex = tonumber(index)
	local profile = nextIndex and profileChoices[nextIndex + 1]
	if not profile then
		setStatus("Select one of the profiles reported by the system.", true)
		render()
		return
	end
	local previousIndex = profileIndex
	profileIndex = nextIndex
	writeAttribute(PROFILE_PATH, profile, "Thermal profile", function()
		setStatus("Thermal profile set to " .. profile .. ".", false)
	end, function()
		profileIndex = previousIndex
	end)
end

-- Slider callbacks can fire rapidly. Keep one write in flight, then write only the latest pair.
local function writeFanSpeeds()
	if not paths.fan_speed then
		return
	end
	fanWriteVersion = fanWriteVersion + 1
	if fanWriteBusy then
		return
	end

	fanWriteBusy = true
	local version = fanWriteVersion
	local cpu = fanValues[1]
	local gpu = fanValues[2]
	local function finish()
		fanWriteBusy = false
		if fanWriteVersion ~= version then
			writeFanSpeeds()
		end
	end
	writeAttribute(paths.fan_speed, tostring(cpu) .. "," .. tostring(gpu), "Fan speeds", function()
		setStatus("Fan speeds set: CPU " .. tostring(cpu) .. "%, GPU " .. tostring(gpu) .. "%.", false)
		finish()
	end, finish)
end

function onCpuFanChanged(value)
	fanValues[1] = clamp(math.floor((tonumber(value) or 0) + 0.5), 0, 100)
	writeFanSpeeds()
	render()
end

function onGpuFanChanged(value)
	fanValues[2] = clamp(math.floor((tonumber(value) or 0) + 0.5), 0, 100)
	writeFanSpeeds()
	render()
end

-- Boolean controls update optimistically and roll back if their sysfs write fails.
local function setBoolean(key, value)
	local enabled = value == "true"
	local path = paths[key]
	if path then
		local previous = boolValues[key]
		boolValues[key] = enabled
		writeAttribute(path, enabled and "1" or "0", key:gsub("_", " "), function()
			setStatus(key:gsub("_", " ") .. (enabled and " enabled." or " disabled."), false)
		end, function()
			boolValues[key] = previous
		end)
	else
		render()
	end
end

function onBatteryLimiterTileClicked()
	setBoolean("battery_limiter", boolValues.battery_limiter and "false" or "true")
end

function onBacklightTimeoutTileClicked()
	setBoolean("backlight_timeout", boolValues.backlight_timeout and "false" or "true")
end

-- This toggle is shared with the service. Turning sync off reapplies the saved manual profile.
function onThemeColorSyncTileClicked()
	themeKeyboardSyncEnabled = not themeKeyboardSyncEnabled
	noctalia.state.set("theme_keyboard_sync:enabled", themeKeyboardSyncEnabled)
	if not themeKeyboardSyncEnabled then
		applyKeyboardLighting()
	end
	render()
end

function onThemeKeyboardLightnessChanged(value)
	themeKeyboardLightness = clamp(math.floor((tonumber(value) or 50) + 0.5), 0, 100)
	noctalia.state.set("theme_keyboard_sync:lightness", themeKeyboardLightness)
	render()
end

function onBootSoundTileClicked()
	setBoolean("boot_animation_sound", boolValues.boot_animation_sound and "false" or "true")
end

function onLcdOverrideTileClicked()
	setBoolean("lcd_override", boolValues.lcd_override and "false" or "true")
end

function onCalibrationClicked()
	local nextRunning = not calibrationRunning
	if paths.battery_calibration then
		local previous = calibrationRunning
		calibrationRunning = nextRunning
		writeAttribute(paths.battery_calibration, nextRunning and "1" or "0", "Battery calibration", function()
			setStatus(
				nextRunning and "Battery calibration started. Keep the laptop connected to AC power."
					or "Battery calibration stopped.",
				false
			)
		end, function()
			calibrationRunning = previous
		end)
	else
		render()
	end
end

function onUsbLimitSelected(index)
	local selected = USB_LIMITS[(tonumber(index) or 0) + 1]
	if selected ~= nil and paths.usb_charging then
		local previous = usbLimit
		usbLimit = selected
		writeAttribute(paths.usb_charging, tostring(selected), "USB charging threshold", function()
			setStatus(
				selected == 0 and "USB charging while powered off disabled."
					or ("USB charging enabled until the battery reaches " .. tostring(selected) .. "%."),
				false
			)
		end, function()
			usbLimit = previous
		end)
	else
		render()
	end
end

-- Static mode can update both keyboard attributes; animated modes only use four_zone_mode.
-- Build a complete snapshot before writing so theme sync and multi-zone colors stay consistent.
applyKeyboardLighting = function()
	local isStatic = effectMode == 0
	local colors = {}
	local syncedColor = themeKeyboardSyncEnabled and themeKeyboardColor or nil
	local sharedColor = syncedColor or (separateZoneColors and zoneAvailable and zoneColors[1] or staticColor)
	local firstRed, firstGreen, firstBlue = SharedUtils.hexToRgb(isStatic and sharedColor or syncedColor or effectColor)
	if
		(isStatic and (zoneAvailable or effectAvailable) and not firstRed)
		or (not isStatic and effectAvailable and not firstRed)
	then
		setStatus("Choose a valid hex color before updating keyboard lighting.", true)
		render()
		return
	end

	if isStatic and zoneAvailable then
		for index = 1, 4 do
			local color = syncedColor or (separateZoneColors and zoneColors[index] or staticColor)
			local red, green, blue = SharedUtils.hexToRgb(color)
			if not red then
				setStatus("Choose a valid hex color for each keyboard zone.", true)
				render()
				return
			end
			colors[index] = string.format("%02x%02x%02x", red, green, blue)
		end
		table.insert(colors, tostring(staticBrightness))
	end

	local updates = {}
	if effectAvailable then
		local brightness = isStatic and staticBrightness or effectBrightness
		local effectValue = table.concat({
			tostring(effectMode),
			tostring(effectSpeed),
			tostring(brightness),
			tostring(effectDirection),
			tostring(firstRed),
			tostring(firstGreen),
			tostring(firstBlue),
		}, ",")
		table.insert(updates, { path = paths.four_zone_mode, value = effectValue })
	end
	if isStatic and zoneAvailable then
		table.insert(updates, { path = paths.per_zone_mode, value = table.concat(colors, ",") })
	end
	if #updates == 0 then
		setStatus("No writable keyboard lighting controls were detected.", true)
		render()
		return
	end

	-- Color pickers and sliders update immediately; while a write is active, retain state
	-- and apply only the newest complete lighting configuration when the current batch ends.
	keyboardWriteVersion = keyboardWriteVersion + 1
	if keyboardWriteBusy then
		render()
		return
	end

	keyboardWriteBusy = true
	local version = keyboardWriteVersion
	local remaining = #updates
	local function finishWrite()
		remaining = remaining - 1
		if remaining == 0 then
			keyboardWriteBusy = false
			if keyboardWriteVersion ~= version then
				applyKeyboardLighting()
			end
		end
	end
	for _, keyboardUpdate in ipairs(updates) do
		writeAttribute(keyboardUpdate.path, keyboardUpdate.value, "Keyboard lighting", finishWrite, finishWrite)
	end
end

function onSelectedZoneColorChanged(value)
	zoneColors[selectedZone] = value
	if selectedZone == 1 then
		staticColor = value
	end
	persistKeyboardSettings()
	applyKeyboardLighting()
end

function onSelectZone1Clicked()
	selectedZone = 1
	persistKeyboardSettings()
	render()
end

function onSelectZone2Clicked()
	selectedZone = 2
	persistKeyboardSettings()
	render()
end

function onSelectZone3Clicked()
	selectedZone = 3
	persistKeyboardSettings()
	render()
end

function onSelectZone4Clicked()
	selectedZone = 4
	persistKeyboardSettings()
	render()
end

function onEffectModeSelected(index)
	local nextMode = clamp(tonumber(index) or 0, 0, 7)
	if nextMode == effectMode then
		return
	end
	saveCurrentEffectProfile()
	effectMode = nextMode
	if effectMode > 0 then
		local profile = keyboardEffectProfiles[tostring(effectMode)]
		if profile then
			effectColor = profile.color
			effectSpeed = profile.speed
			effectBrightness = profile.brightness
			effectDirection = profile.direction
		else
			saveCurrentEffectProfile()
		end
	end
	persistKeyboardSettings()
	applyKeyboardLighting()
end

function onSeparateZoneColorsChanged(value)
	separateZoneColors = value == "true"
	persistKeyboardSettings()
	applyKeyboardLighting()
end

function onStaticColorChanged(value)
	staticColor = value
	if not separateZoneColors then
		for index = 1, 4 do
			zoneColors[index] = value
		end
	end
	persistKeyboardSettings()
	applyKeyboardLighting()
end

function onStaticBrightnessChanged(value)
	staticBrightness = clamp(math.floor((tonumber(value) or 0) + 0.5), 0, 100)
	zoneBrightness = staticBrightness
	persistKeyboardSettings()
	applyKeyboardLighting()
end

function onEffectSpeedChanged(value)
	effectSpeed = clamp(math.floor((tonumber(value) or 0) + 0.5), 0, 9)
	saveCurrentEffectProfile()
	persistKeyboardSettings()
	applyKeyboardLighting()
end

function onEffectBrightnessChanged(value)
	effectBrightness = clamp(math.floor((tonumber(value) or 0) + 0.5), 0, 100)
	saveCurrentEffectProfile()
	persistKeyboardSettings()
	applyKeyboardLighting()
end

function onEffectDirectionSelected(index)
	effectDirection = (tonumber(index) or 0) + 1
	saveCurrentEffectProfile()
	persistKeyboardSettings()
	applyKeyboardLighting()
end

function onEffectColorChanged(value)
	effectColor = value
	saveCurrentEffectProfile()
	persistKeyboardSettings()
	applyKeyboardLighting()
end

-- The service owns durable theme-sync/profile files. These watchers mirror its shared state
-- into the panel, including changes made while it was closed.
noctalia.state.watch("theme_keyboard_sync:enabled", function(value)
	themeKeyboardSyncEnabled = value == true
	if panelOpen then
		render()
	end
end)

noctalia.state.watch("theme_keyboard_sync:lightness", function(value)
	local nextLightness = tonumber(value)
	if not nextLightness then
		return
	end
	themeKeyboardLightness = clamp(math.floor(nextLightness + 0.5), 0, 100)
	if panelOpen then
		render()
	end
end)

noctalia.state.watch("theme_keyboard_sync:color", function(value)
	if type(value) ~= "string" or not value:match("^#%x%x%x%x%x%x$") then
		return
	end
	themeKeyboardColor = value
	if panelOpen then
		render()
	end
end)

noctalia.state.watch("theme_keyboard_sync:keyboard_settings", function(value)
	if restoreKeyboardSettings(value) and panelOpen then
		render()
	end
end)
