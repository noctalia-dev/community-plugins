--!nonstrict
-- lib/system.luau
-- Owns the System tab's hardware state and UI: ACPI thermal profiles, CPU/GPU fan
-- sliders, discrete GPU status + prime-run launcher, and Linuwu-Sense toggle tiles.
-- Talks to /sys/firmware/acpi/platform_profile*, predator_sense/nitro_sense sysfs,
-- PCI runtime_status, and udevadm; runs inside panel.luau's VM.

local utils = require("./utils.luau")

local system = {}

-- Sysfs Paths

local F_SELECTED_PROFILE: string = "/sys/firmware/acpi/platform_profile"
local F_PROFILE_CHOICES: string = "/sys/firmware/acpi/platform_profile_choices"
local DEFAULT_GPU_SLOT: string = "0000:01:00.0"

-- State

type FlagState = {
	supported: boolean,
	active: boolean,
	writing: boolean,
}

type FanTarget = {
	cpu: number,
	gpu: number,
}

-- `refreshSeq` discards superseded async reads; `isRefreshing` pauses 1 Hz GPU polling
-- so it does not compete with a full refresh for Noctalia's bounded read queue.
local refreshSeq: number = 0
local isRefreshing: boolean = false

local choicesLoaded: boolean = false
local choices: { string } = {}
local currentProfile: string = ""
local isSwitchingProfile: boolean = false

-- `cpuFan`/`gpuFan` hold confirmed hardware values (-1 = invalidated after profile switch);
-- `draft*` track live slider positions; `isWritingFans`/`pendingFanWrite` serialize writes.
local fanLoaded: boolean = false
local fanSupported: boolean = false
local isWritingFans: boolean = false
local pendingFanWrite: FanTarget? = nil
local cpuFan: number = 0
local gpuFan: number = 0
local draftCpuFan: number = 0
local draftGpuFan: number = 0

local gpuSlot: string = ""
local gpuLoaded: boolean = false
local gpuVendor: string = ""
local gpuModel: string = ""
local gpuState: string = ""
local isReadingGpuState: boolean = false
-- Incrementing `primeInputRev` changes the input key so Noctalia clears its text buffer on submit.
local primeInputRev: number = 0

local chargeLimit: FlagState = { supported = false, active = false, writing = false }
local bootSound: FlagState = { supported = false, active = false, writing = false }
local lcdOverride: FlagState = { supported = false, active = false, writing = false }

-- Hardware I/O Helpers

-- Validates and normalizes a PCI bus address (`0000:bb:dd.f` or `bb:dd.f`), falling back to default.
local function normalizeGpuSlot(raw: unknown): string
	if type(raw) ~= "string" then
		return DEFAULT_GPU_SLOT
	end
	local trimmed = string.lower(noctalia.string.trim(raw))
	if string.match(trimmed, "^%x%x:%x%x%.%x$") then
		return "0000:" .. trimmed
	end
	if string.match(trimmed, "^%x%x%x%x:%x%x:%x%x%.%x$") then
		return trimmed
	end
	return DEFAULT_GPU_SLOT
end

local function applyFlag(flag: FlagState, raw: string?)
	local parsed = utils.parseFlag(raw)
	flag.supported = (parsed ~= nil)
	if parsed ~= nil and not flag.writing then
		flag.active = parsed
	end
end

-- Formats fan duty cycle cleanly so 0 is clearly shown as Auto and very low manual speeds stand out.
local function formatFanSpeed(speed: number): string
	if speed == 0 then
		return "Auto"
	elseif speed < 20 then
		return tostring(speed) .. "% (low)"
	end
	return tostring(speed) .. "%"
end

-- Linuwu-Sense `fan_speed` expects `"cpu,gpu"` where 0 = EC auto and 1-100 = manual %.
-- Writes are serialized and coalesced via `pendingFanWrite` so rapid drags never drop
-- the final slider target or desync `cpuFan`/`gpuFan`.
local queueFanWrite: (cpu: number, gpu: number, requestRender: () -> ()) -> ()

queueFanWrite = function(cpu: number, gpu: number, requestRender: () -> ())
	local targetCpu = math.clamp(math.floor(cpu + 0.5), 0, 100)
	local targetGpu = math.clamp(math.floor(gpu + 0.5), 0, 100)

	if isWritingFans then
		pendingFanWrite = { cpu = targetCpu, gpu = targetGpu }
		return
	end

	if targetCpu == cpuFan and targetGpu == gpuFan then
		requestRender()
		return
	end

	isWritingFans = true
	local payload = string.format("%d,%d", targetCpu, targetGpu)

	utils.writeSysfs(utils.sensePath("fan_speed"), payload, "Fan speed", function(success: boolean)
		isWritingFans = false
		utils.log(string.format("setFanSpeed: %d,%d -> %s (%s)", cpuFan, gpuFan, payload, tostring(success)))

		if success then
			-- Commit the exact snapshotted target that succeeded (never live draft values).
			cpuFan = targetCpu
			gpuFan = targetGpu
		else
			pendingFanWrite = nil
			if cpuFan >= 0 and gpuFan >= 0 then
				draftCpuFan = cpuFan
				draftGpuFan = gpuFan
			end
		end

		requestRender()

		local nextWrite = pendingFanWrite
		pendingFanWrite = nil
		if nextWrite then
			queueFanWrite(nextWrite.cpu, nextWrite.gpu, requestRender)
		end
	end)
end

-- Queries udev's cached database instead of PCI config space so a D3cold GPU is not woken up.
local function getGpuInfo(slot: string, onDone: (vendor: string, model: string) -> ())
	local sysPath = "/sys/bus/pci/devices/" .. slot
	if not noctalia.fileExists(sysPath .. "/uevent") then
		onDone("", "")
		return
	end

	local accepted = noctalia.runAsync({ "udevadm", "info", "--query=property", "--path=" .. sysPath }, function(result)
		local vendor = ""
		local model = ""
		for _, line in ipairs(string.split(result.stdout or "", "\n")) do
			local v = string.match(line, "^ID_VENDOR_FROM_DATABASE=(.+)$")
			if v then
				vendor = noctalia.string.trim(v)
			end
			local m = string.match(line, "^ID_MODEL_FROM_DATABASE=(.+)$")
			if m then
				model = noctalia.string.trim(m)
			end
		end

		vendor = if vendor ~= "" then vendor else "Graphics device"
		model = if model ~= "" then model else slot
		utils.log(string.format("gpuInfo: slot=%s, vendor=%s, model=%s", slot, vendor, model))
		onDone(vendor, model)
	end)

	if not accepted then
		utils.log("gpuInfo: udevadm runAsync rejected")
		onDone("Graphics device", slot)
	end
end

-- Reads PCI runtime PM state asynchronously so kernel PM lock contention never stalls the UI VM.
local function pollGpuRuntimeStatus(slot: string, requestRender: () -> ())
	if slot == "" or isReadingGpuState or isRefreshing then
		return
	end

	local statusPath = "/sys/bus/pci/devices/" .. slot .. "/power/runtime_status"
	if not noctalia.fileExists(statusPath) then
		if gpuState ~= "" then
			gpuState = ""
			requestRender()
		end
		return
	end

	isReadingGpuState = true
	local accepted = noctalia.readFileAsync(statusPath, function(content: string?)
		isReadingGpuState = false
		if gpuSlot ~= slot then
			return
		end
		local raw = noctalia.string.trim(content or "")
		local nextState = if raw == "" then "" else string.upper(string.sub(raw, 1, 1)) .. string.sub(raw, 2)
		if nextState ~= gpuState then
			gpuState = nextState
			requestRender()
		end
	end)

	if not accepted then
		isReadingGpuState = false
	end
end

-- Splits a command line into argv tokens with basic single/double quote support (no shell eval).
local function tokenizeArgs(input: string): { string }
	local args: { string } = {}
	local current: { string } = {}
	local quote: string? = nil
	local hasToken = false

	for i = 1, #input do
		local ch = string.sub(input, i, i)
		if quote then
			if ch == quote then
				quote = nil
			else
				table.insert(current, ch)
			end
		elseif ch == '"' or ch == "'" then
			quote = ch
			hasToken = true
		elseif string.match(ch, "%s") then
			if hasToken then
				table.insert(args, table.concat(current))
				table.clear(current)
				hasToken = false
			end
		else
			table.insert(current, ch)
			hasToken = true
		end
	end

	if hasToken then
		table.insert(args, table.concat(current))
	end
	return args
end

-- Spawns a command detached via `prime-run` (no shell interpretation or output-pipe retention).
local function launchPrimeRun(command: string)
	local trimmed = noctalia.string.trim(command)
	if trimmed == "" then
		return
	end

	local tokens = tokenizeArgs(trimmed)
	if #tokens == 0 then
		return
	end

	local argv: { string } = { "prime-run" }
	for _, token in ipairs(tokens) do
		table.insert(argv, token)
	end

	utils.log("prime-run: " .. table.concat(argv, " "))
	local ok = noctalia.runAsync(argv)
	if not ok then
		utils.log("prime-run: failed to spawn detached process")
		noctalia.notifyError("Tinted Sense", "Failed to launch prime-run (ensure nvidia-prime is installed)")
	end
end

-- Async Sysfs Refresh & 1 Hz GPU Status

function system.onTick(requestRender: () -> ())
	local targetSlot = normalizeGpuSlot(noctalia.getConfig("gpu_pci_address"))
	if targetSlot ~= gpuSlot then
		gpuSlot = targetSlot
		gpuLoaded = false
		gpuVendor = ""
		gpuModel = ""
		gpuState = ""
		getGpuInfo(targetSlot, function(vendor: string, model: string)
			if gpuSlot ~= targetSlot then
				return
			end
			gpuLoaded = true
			gpuVendor = vendor
			gpuModel = model
			requestRender()
		end)
	end

	pollGpuRuntimeStatus(targetSlot, requestRender)
end

-- Reads all 6 sysfs attributes asynchronously without spawning shells.
function system.refresh(requestRender: () -> ())
	refreshSeq += 1
	local seq = refreshSeq
	isRefreshing = true

	utils.readFilesAsync({
		choices = F_PROFILE_CHOICES,
		profile = F_SELECTED_PROFILE,
		fans = utils.sensePath("fan_speed"),
		limiter = utils.sensePath("battery_limiter"),
		bootSound = utils.sensePath("boot_animation_sound"),
		lcdOverride = utils.sensePath("lcd_override"),
	}, function(data)
		if seq ~= refreshSeq then
			return
		end
		isRefreshing = false

		local parsedChoices: { string } = {}
		for token in string.gmatch(data.choices or "", "%S+") do
			table.insert(parsedChoices, token)
		end
		choices = parsedChoices
		choicesLoaded = true
		utils.log("choices: " .. table.concat(choices, ", "))

		if not isSwitchingProfile then
			currentProfile = noctalia.string.trim(data.profile or "")
			utils.log("profile: " .. currentProfile)
		end

		local rawFans = noctalia.string.trim(data.fans or "")
		local cpuStr, gpuStr = string.match(rawFans, "^(%d+)%s*,%s*(%d+)$")
		local cpu: number? = if cpuStr then tonumber(cpuStr) else nil
		local gpu: number? = if gpuStr then tonumber(gpuStr) else nil
		fanLoaded = true
		if cpu and gpu then
			fanSupported = true
			if not isWritingFans and not pendingFanWrite then
				cpuFan, gpuFan = cpu, gpu
				draftCpuFan, draftGpuFan = cpu, gpu
			end
			utils.log(string.format("fanSpeed: cpu=%d, gpu=%d", cpu, gpu))
		else
			-- Keep existing fan controls visible if a transient read returned nil.
			if data.fans ~= nil or not fanSupported then
				fanSupported = false
			end
			utils.log(string.format("fanSpeed: unavailable (nil=%s, raw=%q)", tostring(data.fans == nil), rawFans))
		end

		applyFlag(chargeLimit, data.limiter)
		applyFlag(bootSound, data.bootSound)
		applyFlag(lcdOverride, data.lcdOverride)

		requestRender()
		pollGpuRuntimeStatus(gpuSlot, requestRender)
	end)
end

-- UI Helpers & Page Render

local function flagTile(
	key: string,
	glyph: string,
	label: string,
	attr: string,
	flag: FlagState,
	requestRender: () -> ()
): UiNode
	return utils.tile(key, glyph, label, if flag.active then "On" else "Off", flag.supported, flag.active, function()
		if flag.writing then
			return
		end
		flag.writing = true
		local nextState = not flag.active
		utils.writeFlag(label, utils.sensePath(attr), nextState, flag.active, function(success: boolean)
			flag.writing = false
			if success then
				flag.active = nextState
			end
			requestRender()
		end)
	end)
end

function system.render(requestRender: () -> ()): { UiNode }
	-- 1. Thermal Profiles
	local profileBody: UiNode
	if #choices > 0 then
		local tiles: { UiNode } = {}
		for _, mode in ipairs(choices) do
			local selected = (mode == currentProfile)
			table.insert(
				tiles,
				ui.column({
					key = "tile-" .. mode,
					flexGrow = 1,
					paddingV = 12,
					paddingH = 14,
					align = "center",
					justify = "center",
					radius = 12,
					fill = if selected then "primary" else "surface_container/0.55",
					border = if selected then "primary/0.45" else "outline_variant/0.35",
					borderWidth = 1,
					onClick = function()
						if selected or isSwitchingProfile then
							return
						end
						isSwitchingProfile = true
						utils.writeSysfs(F_SELECTED_PROFILE, mode, "Thermal profile", function(success: boolean)
							isSwitchingProfile = false
							utils.log(
								string.format("setProfile: %s -> %s (%s)", currentProfile, mode, tostring(success))
							)
							if success then
								currentProfile = mode
								-- Changing ACPI platform_profile resets EC fan curves; mark cached speeds stale and re-read.
								pendingFanWrite = nil
								cpuFan, gpuFan = -1, -1
								requestRender()
								system.refresh(requestRender)
							else
								requestRender()
							end
						end)
					end,
				}, {
					ui.label({
						text = mode,
						fontSize = 13,
						fontWeight = if selected then "bold" else "medium",
						color = if selected then "on_primary" else "on_surface",
					}),
				})
			)
		end
		profileBody = ui.row({ gap = 8 }, tiles)
	else
		profileBody = ui.label({
			text = if not choicesLoaded
				then "Reading thermal profiles…"
				else "Thermal profiles could not be read from sysfs.",
			fontSize = 13,
			color = "on_surface_variant",
		})
	end

	local profileCard = utils.card(
		"flame",
		"Thermal profiles",
		"ACPI power and fan curve presets",
		profileBody,
		"Saved separately for AC and battery · High-power modes require AC"
	)

	-- 2. Fan Speeds (Left Half)
	local fanBody: UiNode
	local fanHeaderAction: UiNode? = nil

	if fanSupported then
		local isAuto = (cpuFan == 0 and gpuFan == 0 and draftCpuFan == 0 and draftGpuFan == 0)

		fanHeaderAction = ui.row({
			key = "btn-fan-auto",
			paddingV = 5,
			paddingH = 10,
			radius = 10,
			align = "center",
			justify = "center",
			fill = if isAuto then "primary/0.14" else "surface_container/0.55",
			border = if isAuto then "primary/0.45" else "outline_variant/0.35",
			borderWidth = 1,
			onClick = function()
				if isAuto and not isWritingFans and not pendingFanWrite then
					return
				end
				draftCpuFan, draftGpuFan = 0, 0
				requestRender()
				queueFanWrite(0, 0, requestRender)
			end,
		}, {
			ui.label({
				text = "Auto",
				fontSize = 12,
				fontWeight = if isAuto then "semibold" else "medium",
				color = if isAuto then "primary" else "on_surface_variant",
			}),
		})

		local function commitFans()
			queueFanWrite(draftCpuFan, draftGpuFan, requestRender)
		end

		fanBody = ui.column({ gap = 12 }, {
			utils.slider("slider-cpu-fan", "CPU fan", formatFanSpeed(draftCpuFan), 0, 100, draftCpuFan, function(v)
				draftCpuFan = v
				requestRender()
			end, commitFans),
			utils.slider("slider-gpu-fan", "GPU fan", formatFanSpeed(draftGpuFan), 0, 100, draftGpuFan, function(v)
				draftGpuFan = v
				requestRender()
			end, commitFans),
		})
	else
		fanBody = ui.label({
			text = if not fanLoaded then "Reading fan speeds…" else "Fan speed control could not be read from sysfs.",
			fontSize = 13,
			color = "on_surface_variant",
		})
	end

	local fanCard = utils.card(
		"wind",
		"Fan speeds",
		"CPU and GPU cooling",
		fanBody,
		"0 = automatic · 1–100 = manual",
		1,
		fanHeaderAction
	)

	-- 3. GPU Status & Prime-Run (Right Top)
	local statusColor = if gpuState == "Suspended" then "primary" else "on_surface"
	local modelFallback = if not gpuLoaded then "Reading cached PCI info…" else "No GPU at " .. gpuSlot

	local gpuCard = ui.column({
		gap = 12,
		padding = 16,
		radius = 16,
		fill = "surface_container/0.55",
		border = "outline_variant/0.35",
		borderWidth = 1,
	}, {
		ui.row({ align = "center", justify = "space_between" }, {
			ui.column({ gap = 2 }, {
				ui.label({ text = "GPU", fontSize = 15, fontWeight = "semibold", color = "on_surface" }),
				ui.label({
					text = if gpuVendor ~= "" then gpuVendor else "Graphics device",
					fontSize = 11,
					color = "on_surface_variant",
				}),
				ui.label({
					text = if gpuModel ~= "" then gpuModel else modelFallback,
					fontSize = 11,
					color = "on_surface_variant",
					maxLines = 1,
				}),
			}),
			ui.row({ gap = 6, align = "center" }, {
				ui.box({ width = 7, height = 7, radius = 4, fill = statusColor }),
				ui.label({
					text = if gpuState ~= "" then gpuState else "—",
					fontSize = 13,
					fontWeight = "medium",
					color = statusColor,
				}),
			}),
		}),
		ui.row({ gap = 10, align = "center" }, {
			ui.label({ text = "Prime-run:", fontSize = 13, color = "on_surface" }),
			ui.input({
				key = "prime-run-input-" .. tostring(primeInputRev),
				flexGrow = 1,
				controlSize = "sm",
				value = "",
				placeholder = "e.g. blender (no shell syntax)",
				onSubmit = function(text: string)
					launchPrimeRun(text)
					if text ~= "" then
						primeInputRev += 1
						requestRender()
					end
				end,
			}),
		}),
	})

	-- 4. Hardware Toggle Tiles (Right Bottom)
	local toggleRow = ui.row({ flexGrow = 1, gap = 10 }, {
		flagTile(
			"tile-charge-limit",
			"battery-charging",
			"Charge limit",
			"battery_limiter",
			chargeLimit,
			requestRender
		),
		flagTile("tile-boot-sound", "volume", "Boot sound", "boot_animation_sound", bootSound, requestRender),
		flagTile("tile-lcd-override", "device-desktop", "LCD override", "lcd_override", lcdOverride, requestRender),
	})

	return {
		profileCard,
		ui.row({ gap = 14, align = "stretch" }, {
			fanCard,
			ui.column({ flexGrow = 1, gap = 14 }, { gpuCard, toggleRow }),
		}),
	}
end

-- Page Lifecycle

function system.onOpen(requestRender: () -> ())
	system.refresh(requestRender)
	system.onTick(requestRender)
end

function system.onRefresh(requestRender: () -> ())
	system.refresh(requestRender)
	system.onTick(requestRender)
end

function system.onClose()
	-- Discard any uncommitted slider drag if the user closes the panel mid-drag.
	if not isWritingFans and not pendingFanWrite and cpuFan >= 0 and gpuFan >= 0 then
		draftCpuFan = cpuFan
		draftGpuFan = gpuFan
	end
end

return system
