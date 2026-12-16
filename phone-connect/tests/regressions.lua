-- The plugin uses the Lua-compatible subset of Luau. No processes are spawned.
local directory, mode = arg[1], arg[2]
local values, queue, commands = {}, {}, {}
local clock = 1000
local function noop() end
local api = {
	state = {
		get = function(key)
			return values[key]
		end,
		set = function(key, value)
			values[key] = value
		end,
		watch = noop,
	},
	getConfig = function(key)
		return ({ language = "en", state_update_interval = 30, enable_clipboard_action = true })[key]
	end,
	pluginDataDir = function()
		return "/mock"
	end,
	pluginDir = function()
		return "/mock"
	end,
	readFile = function()
		return nil
	end,
	writeFile = noop,
	fileExists = function()
		return false
	end,
	commandExists = function()
		return true
	end,
	setUpdateInterval = noop,
	nowMs = function()
		return clock
	end,
	runStream = function()
		return true
	end,
	log = noop,
	notifyError = function(message)
		error(message)
	end,
	json = {
		encode = function()
			return "{}"
		end,
	},
	runAsync = function(command, callback)
		table.insert(commands, command)
		if callback then
			table.insert(queue, { command = command, callback = callback })
		end
		return true
	end,
}
local env = setmetatable({ noctalia = api }, { __index = _G })
local modules = {}
env.require = function(path)
	if not modules[path] then
		modules[path] = assert(loadfile(directory .. "/" .. path, "t", env))()
	end
	return modules[path]
end

if mode == "service" then
	assert(loadfile(directory .. "/service.luau", "t", env))()
	local index = 1
	while queue[index] do
		assert(index < 30, "Unexpected refresh loop")
		local item = queue[index]
		local response = "()"
		if type(item.command) == "table" then
			response = "{}" -- Dependency probe; mocked without starting Python.
		elseif item.command:find("NameHasOwner", 1, true) then
			response = "(true,)"
		elseif item.command:find(".devices false false", 1, true) then
			response = "(['test_phone'],)"
		elseif item.command:find("device.battery", 1, true) then
			response = "({'charge': <45>, 'isCharging': <false>},)"
		elseif item.command:find("device.connectivity_report", 1, true) then
			response = "({'cellularNetworkType': <''>, 'cellularNetworkStrength': <-1>},)"
		elseif item.command:find("device.mprisremote", 1, true) then
			response = "({},)"
		elseif item.command:find("Properties.GetAll", 1, true) then
			response =
				"({'name': <'Test phone'>, 'type': <'phone'>, 'isPaired': <true>, 'isReachable': <true>},)"
		end
		item.callback({ stdout = response })
		index = index + 1
	end
	assert(values["pc.devices"].test_phone.batteryCharge == 45)
	assert(values["pc.messaging"].bridgeStatus == "unavailable")
	local refreshed = false
	for _, command in ipairs(commands) do
		if type(command) == "string" and command:find("kdeconnect-cli --refresh", 1, true) then
			refreshed = true
		end
	end
	assert(refreshed, "Missing cellular report must use the defined CLI helper")
	local nextCallback = #queue + 1
	env.onIpc("refresh")
	assert(
		queue[nextCallback].command[1] == "kdeconnect-cli"
			and queue[nextCallback].command[2] == "--refresh",
		"Explicit Refresh must reconnect, not just reread cached properties"
	)
	assert(#queue == nextCallback, "Device reads must wait until the reconnect request completes")
	queue[nextCallback].callback({ stdout = "()" })
	local deviceList
	for i = nextCallback + 1, #queue do
		if queue[i].command:find(".devices false false", 1, true) then
			deviceList = queue[i]
		end
	end
	assert(deviceList, "Reconnect completion must refresh device properties")
	clock = clock + 6000
	nextCallback = #queue + 1
	env.onIpc("refresh")
	queue[nextCallback].callback({ exitCode = 0 })
	local retry = queue[#queue]
	assert(retry ~= deviceList and retry.command:find(".devices false false", 1, true))
	deviceList.callback({ stdout = "([],)", exitCode = 0 })
	assert(values["pc.devices"].test_phone.isReachable, "Ignore a superseded device list result")
	retry.callback({ stdout = "", exitCode = 1 })
	assert(
		not values["pc.devices"].test_phone.isReachable,
		"A failed discovery must not leave stale connected flags"
	)
elseif mode == "panel" then
	local device = {
		id = "test_phone",
		name = "Test phone",
		type = "phone",
		isPaired = true,
		isReachable = true,
	}
	values["pc.devices"] = { test_phone = device }
	values["pc.order"] = { "test_phone" }
	values["pc.backend"] = { available = true }
	env.ui = setmetatable({}, {
		__index = function(_, kind)
			return function(props, children)
				-- Model Noctalia's child-list requirement, including holes before later nodes.
				local maximum = 0
				for key in pairs(children or {}) do
					if type(key) == "number" then
						maximum = math.max(maximum, key)
					end
				end
				for index = 1, maximum do
					assert(type(children[index]) == "table", "UI child is missing or not a table")
				end
				return { kind = kind, props = props, children = children }
			end
		end,
	})
	local renders = 0
	env.panel = {
		render = function()
			renders = renders + 1
		end,
		close = noop,
		setNeedsFrameTick = noop,
	}
	assert(loadfile(directory .. "/panel.luau", "t", env))()
	env.onOpen()
	device.mediavolume = 50
	env.render()
	device.isReachable = false
	device.mediavolume = nil
	env.render()
	assert(renders == 3)

	-- Inherit the bar theme unless charging fill is enabled. Recovery takes
	-- priority even if the cached device still looks reachable and charging.
	device.isReachable = true
	device.batteryCharge = 70
	device.batteryCharging = true
	local highlight = false
	api.getConfig = function(key)
		if key == "enable_charging_animation" then
			return highlight
		end
	end
	local widget
	env.barWidget = {
		isVertical = function()
			return false
		end,
		render = function(node)
			widget = node.children
		end,
	}
	assert(loadfile(directory .. "/widget.luau", "t", env))()
	assert(#widget == 3)
	for _, item in ipairs(widget) do
		assert(item.props.color == nil)
	end
	highlight = true
	env.update()
	assert(#widget == 3)
	for _, item in ipairs(widget) do
		assert(item.props.color == "primary")
	end
	device.connectionStatus = "reconnecting"
	env.update()
	assert(#widget == 2 and widget[1].props.name == "phone-off")
	assert(widget[2].props.text == "status.reconnecting")
else
	error("Unknown test case")
end
