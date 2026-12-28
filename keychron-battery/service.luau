--!nonstrict
-- Keychron mouse battery backend. Publishes a snapshot of all Keychron mice for
-- the widget and panel on a timer, and sends low/critical notifications once
-- per discharge (re-armed after charging or climbing back above the threshold).
--
-- A mouse on a receiver or cable comes from the keychron-battery kernel module
-- (power_supply "keychron_mouse"); its uevent file is read directly, which is
-- what UPower itself reads for it. Bluetooth mice only show up in UPower
-- (standard BLE battery service), so `upower --dump` still runs, but only when
-- it can find something: on start and manual refresh, every poll while a
-- Bluetooth mouse is known or no receiver mouse is there, and otherwise every
-- BLUETOOTH_SCAN_S to notice a newly connected Bluetooth mouse. Each upower run
-- forks the whole shell process, so this keeps the common receiver case free of
-- process starts.

local SNAPSHOT_KEY = "keychron_snapshot"
local COMMAND_KEY = "keychron_command"
local HYSTERESIS = 5

local RECEIVER_UEVENT = "/sys/class/power_supply/keychron_mouse/uevent"
-- Same id UPower gives the receiver mouse, so alert state carries over.
local RECEIVER_ID = "/org/freedesktop/UPower/devices/battery_keychron_mouse"

-- While no battery level comes in, read at least this often so the bar
-- recovers soon after the mouse or receiver is back.
local MISSING_POLL_S = 30
-- While the receiver mouse is there and no Bluetooth mouse is known, look for
-- Bluetooth mice in UPower this often.
local BLUETOOTH_SCAN_S = 600

local running = false
local lastRun = 0
-- nowMs of the last upower run; nil until the first one.
local lastScan = nil
-- Bluetooth Keychron mice from the last upower run.
local bluetoothDevices = {}
-- Error text of the last upower run, "" when it worked.
local upowerError = ""
-- True while the last reading had no Keychron mouse with a battery level.
local missing = false
-- Per device id: "normal" | "low" | "critical".
local alertState = {}

local function intConfig(key, fallback)
	return tonumber(noctalia.getConfig(key)) or fallback
end

local function displayName(model)
	-- The kernel module reports a generic model name; prefer the configured one.
	local configured = noctalia.getConfig("mouse_name")
	if configured ~= nil and configured ~= "" then
		return configured
	end
	if model ~= "" then
		return model
	end
	return noctalia.tr("kind.mouse")
end

local function checkAlerts(device)
	local low = intConfig("low_threshold", 20)
	local critical = intConfig("critical_threshold", 10)
	local level = device.level
	if type(level) ~= "number" then
		return
	end
	local previous = alertState[device.id] or "normal"
	local state = previous
	if device.charging or level > low + HYSTERESIS then
		state = "normal"
	elseif level <= critical then
		state = "critical"
	elseif level <= low and previous == "normal" then
		state = "low"
	end
	alertState[device.id] = state
	if state == previous or state == "normal" or noctalia.getConfig("notify") == false then
		return
	end
	local subst = { name = device.displayName, level = tostring(level) }
	if state == "critical" then
		noctalia.notifyError(noctalia.tr("notify.critical_title", subst), noctalia.tr("notify.critical_body", subst))
	else
		noctalia.notify(noctalia.tr("notify.low_title", subst), noctalia.tr("notify.low_body", subst))
	end
end

-- One `upower --dump` block -> device table, or nil when it is not a Keychron mouse.
local function parseBlock(block)
	local path = block:match("^%s*Device:%s*(%S+)")
	if path == nil then
		return nil
	end
	local props = {}
	local isMouse = false
	for line in block:gmatch("[^\n]+") do
		local key, value = line:match("^%s*([%w%-%s]-):%s*(.-)%s*$")
		if key ~= nil then
			props[key] = value
		elseif noctalia.string.trim(line) == "mouse" then
			isMouse = true
		end
	end
	local nativePath = props["native-path"] or ""
	local ident = ((props.vendor or "") .. " " .. (props.model or "") .. " " .. nativePath):lower()
	if not ident:find("keychron", 1, true) then
		return nil
	end
	-- UPower lists the kernel module's battery under kind "keyboard", so match it
	-- by its power_supply name; Bluetooth mice come with kind "mouse".
	if not isMouse and not nativePath:find("keychron_mouse", 1, true) then
		return nil
	end
	local level = tonumber((props.percentage or ""):match("[%d%.]+"))
	if level ~= nil then
		level = math.floor(level + 0.5)
	end
	local state = props.state or ""
	local device = {
		id = path,
		model = props.model or "",
		connection = nativePath:find("keychron_mouse", 1, true) and "receiver" or "bluetooth",
		level = level,
		-- UPower also reports "fully-charged" for a mouse at 100% on the receiver,
		-- so only "charging" means it is on the cable.
		charging = state == "charging",
		available = level ~= nil and (props.present or "yes") ~= "no",
	}
	device.displayName = displayName(device.model)
	return device
end

local function publish(devices, err)
	missing = true
	for _, d in ipairs(devices) do
		if type(d.level) == "number" then
			missing = false
		end
	end
	noctalia.state.set(SNAPSHOT_KEY, { devices = devices, error = err or "", updatedAt = noctalia.nowMs() })
end

-- Receiver/cable mouse from the kernel module's uevent file, or nil when the
-- module has not registered one (yet).
local function readReceiver()
	local text = noctalia.readFile(RECEIVER_UEVENT)
	if type(text) ~= "string" then
		return nil
	end
	local level = tonumber(text:match("POWER_SUPPLY_CAPACITY=(%d+)"))
	local device = {
		id = RECEIVER_ID,
		model = text:match("POWER_SUPPLY_MODEL_NAME=([^\n]*)") or "",
		connection = "receiver",
		level = level,
		-- "Full" (100% on the cable) does not count as charging, as with UPower.
		charging = text:match("POWER_SUPPLY_STATUS=(%a+)") == "Charging",
		available = level ~= nil and text:match("POWER_SUPPLY_PRESENT=(%d)") ~= "0",
	}
	device.displayName = displayName(device.model)
	return device
end

local function publishAll(receiver)
	local devices = {}
	if receiver ~= nil then
		checkAlerts(receiver)
		table.insert(devices, receiver)
	end
	for _, d in ipairs(bluetoothDevices) do
		table.insert(devices, d)
	end
	publish(devices, upowerError ~= "" and upowerError or nil)
end

local function scanUpower()
	running = true
	lastScan = noctalia.nowMs()
	local started = noctalia.runAsync({ "upower", "--dump" }, function(result)
		running = false
		-- Read the receiver again so the published snapshot is current.
		local receiver = readReceiver()
		if result.exitCode ~= 0 then
			upowerError = noctalia.tr("errors.upower")
			bluetoothDevices = {}
			publishAll(receiver)
			return
		end
		upowerError = ""
		local found = {}
		local out = (result.stdout or "") .. "\n\n"
		for block in out:gmatch("(.-)\n%s*\n") do
			local device = parseBlock(block)
			if device ~= nil then
				if device.connection == "receiver" then
					-- Only when the uevent file could not be read.
					if receiver == nil then
						receiver = device
					end
				else
					checkAlerts(device)
					table.insert(found, device)
				end
			end
		end
		bluetoothDevices = found
		publishAll(receiver)
	end, 10000)
	if not started then
		-- No callback will come; do not block later polls.
		running = false
		upowerError = noctalia.tr("errors.upower")
		bluetoothDevices = {}
		publishAll(readReceiver())
	end
end

-- full: also run upower (start, manual refresh).
local function poll(full)
	if running then
		return
	end
	lastRun = noctalia.nowMs()
	local receiver = readReceiver()
	if full or receiver == nil or #bluetoothDevices > 0 or lastScan == nil
		or lastRun - lastScan >= BLUETOOTH_SCAN_S * 1000 then
		scanUpower()
		return
	end
	publishAll(receiver)
end

noctalia.state.watch(COMMAND_KEY, function(cmd)
	if type(cmd) == "table" and cmd.action == "refresh" then
		poll(true)
	end
end)

function onIpc(event, _payload)
	if event == "refresh" then
		poll(true)
	end
end

-- Tick every few seconds and read the battery once the configured interval passed,
-- so a changed poll_interval takes effect without a restart.
noctalia.setUpdateInterval(5000)

function update()
	local interval = intConfig("poll_interval", 60)
	if missing then
		interval = math.min(interval, MISSING_POLL_S)
	end
	if noctalia.nowMs() - lastRun >= interval * 1000 then
		poll()
	end
end

poll(true)
