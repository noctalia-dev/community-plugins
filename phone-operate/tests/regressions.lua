-- Regression checks for the phone-operate bar widget, panel, and service.
-- The plugin uses the Lua-compatible subset of Luau. No processes are spawned.
-- Run from the repository root, for example:
--   lua phone-operate/tests/regressions.lua phone-operate widget
--   lua phone-operate/tests/regressions.lua phone-operate widget-colors
--   lua phone-operate/tests/regressions.lua phone-operate panel
--   lua phone-operate/tests/regressions.lua phone-operate service
local directory, mode = arg[1], arg[2]
assert(directory and mode, "usage: regressions.lua <plugin-dir> <widget|widget-colors|panel|service>")

local function noop() end

-- ui mock: models Noctalia's child-list requirement (a dense array of node
-- tables) so missing, nil, or boolean children fail loudly.
local function makeUi()
	return setmetatable({}, {__index = function(_, kind)
		return function(props, children)
			if children ~= nil then
				local maximum = 0
				for key in pairs(children) do
					if type(key) == "number" then maximum = math.max(maximum, key) end
				end
				for index = 1, maximum do
					assert(type(children[index]) == "table",
						"UI child " .. index .. " of " .. kind .. " is missing or not a table")
				end
			end
			return {kind = kind, props = props, children = children}
		end
	end})
end

local commonMock = {
	t = function(key) return key end,
	sendCmd = noop,
	panelId = function() return "icefish/phone-operate:main" end,
	deviceGlyph = function() return "device-mobile" end,
	batteryGlyph = function() return "battery-3" end,
	ipFromSerial = function() return nil end,
	adbCoveredByKde = function() return false end,
	selectedDevice = function() return nil end,
}

local persistenceMock = {
	loadFavorites = function() return {{number = "123", name = ""}} end,
	saveFavorites = noop,
	loadParams = function() return {max_size = 1920, bit_rate = 8, max_fps = 60} end,
	saveParams = noop,
	loadCustom = function() return nil end,
	saveCustom = noop,
	loadName = function() return nil end,
	addHistory = noop,
	loadHistory = function() return {} end,
}

local function makeRequire()
	return function(path)
		if path:find("common", 1, true) then return commonMock end
		if path:find("persistence", 1, true) then return persistenceMock end
		error("unexpected require: " .. tostring(path))
	end
end

if mode == "widget" then
	local vertical = true
	local rendered = {}
	local watchers = {}
	local env = setmetatable({
		ui = makeUi(),
		require = makeRequire(),
		barWidget = {
			isVertical = function() return vertical end,
			render = function(node) table.insert(rendered, node) end,
		},
		noctalia = {
			state = {
				get = function() return nil end,
				set = noop,
				watch = function(key, callback) watchers[key] = callback end,
			},
			getConfig = function(key)
				return ({language = "en", show_device_name = false,
					battery_display = "icon_and_percent"})[key]
			end,
			setUpdateInterval = noop,
		},
	}, {__index = _G})
	assert(loadfile(directory .. "/widget.luau", "t", env))()
	-- The script renders once at load with isVertical() == true (vertical bar).
	assert(#rendered == 1, "expected one render at load")
	assert(rendered[1].kind == "column",
		"vertical bar must render a column at load, got " .. rendered[1].kind)
	-- isVertical() loses the bar context inside state.watch callbacks and
	-- reports false there; the widget must keep its loaded orientation.
	vertical = false
	for _, callback in pairs(watchers) do callback("value") end
	env.update()
	assert(#rendered >= 3, "expected renders from watchers and update")
	for index, node in ipairs(rendered) do
		assert(node.kind == "column",
			"render " .. index .. " flip-flopped to " .. node.kind .. " on a vertical bar")
	end
	print("ok: widget keeps a steady column layout on vertical bars")
elseif mode == "widget-colors" then
	-- The bar widget must inherit the bar's widget style: no fixed size/fontSize,
	-- and no fixed colour apart from the state cues. The battery's primary colour
	-- is gated on the "Show Charging Fill" setting (enable_charging_animation).
	local device = {
		id = "kdephone", name = "Test phone", type = "phone", source = "kde",
		isPaired = true, isReachable = true, batteryCharge = 45, batteryCharging = true,
	}
	local chargingSetting = true
	local rendered = {}
	local env = setmetatable({
		ui = makeUi(),
		require = makeRequire(),
		barWidget = {
			isVertical = function() return false end,
			render = function(node) table.insert(rendered, node) end,
		},
		noctalia = {
			state = {get = function() return nil end, set = noop, watch = noop},
			getConfig = function(key)
				return ({language = "en", show_device_name = false,
					battery_display = "icon_and_percent",
					enable_charging_animation = chargingSetting})[key]
			end,
			setUpdateInterval = noop,
		},
	}, {__index = _G})
	commonMock.selectedDevice = function() return device end
	assert(loadfile(directory .. "/widget.luau", "t", env))()

	local function glyphsAndLabel()
		local node = rendered[#rendered]
		local glyphs, label = {}, nil
		for _, child in ipairs(node.children) do
			if child.props and child.props.name then
				table.insert(glyphs, child.props)
			elseif child.props and type(child.props.text) == "string"
				and child.props.text:match("%%$") then
				label = child.props
			end
		end
		return glyphs, label
	end

	env.update()
	local glyphs, label = glyphsAndLabel()
	assert(#glyphs == 2, "expected a device glyph and a battery glyph")
	assert(glyphs[1].color == "primary", "device glyph should be primary while charging")
	assert(glyphs[2].color == "primary", "battery glyph should be primary while charging")
	assert(label.color == "primary", "battery label should be primary while charging")
	assert(glyphs[1].size == nil and glyphs[2].size == nil,
		"glyph size must be unset so it inherits the bar style")
	assert(label.fontSize == nil, "label fontSize must be unset so it inherits the bar style")

	chargingSetting = false
	env.update()
	glyphs, label = glyphsAndLabel()
	assert(glyphs[1].color == nil, "device glyph should inherit the bar colour")
	assert(glyphs[2].color == nil, "battery glyph must not use primary with the fill off")
	assert(label.color == nil, "battery label must not use primary with the fill off")

	device.batteryCharge = 12
	env.update()
	glyphs, label = glyphsAndLabel()
	assert(glyphs[2].color == "error", "low battery should stay error with the fill off")
	assert(label.color == "error", "low battery label should stay error with the fill off")

	device.isReachable = false
	env.update()
	glyphs = glyphsAndLabel()
	assert(glyphs[1].color == "on_surface/0.4", "offline device glyph should be dimmed")
	print("ok: widget inherits the bar style and gates the battery colour on the setting")
elseif mode == "panel" then
	local devices = {kdephone = {
		id = "kdephone", name = "Test phone", type = "phone", source = "kde",
		isPaired = true, isReachable = true, batteryCharge = 45, batteryCharging = true,
	}}
	local values = {
		["pc.devices"] = devices,
		["pc.order"] = {"kdephone"},
		["pc.selected"] = "kdephone",
		["pc.backend"] = {available = true, name = "KDE Connect"},
		["pc.running"] = {},
		["pc.imageMap"] = {},
		["pc.aliasMap"] = {},
		["pc.trTable"] = {},
		["pc.recentFiles"] = {},
	}
	local lastTree = nil
	local rendered = 0
	local sentCmds = {}
	local symlinks = {["/mockhome/link"] = "/mnt/photos/album"}
	local fs = {
		["/mockhome"] = {isDir = true, entries = {"Downloads", "Pictures", "BigList", "space dir ", "photo.jpg"}},
		["/mockhome/photo.jpg"] = {isDir = false, size = 111, mtime = 5},
		["/mockhome/Downloads"] = {isDir = true, entries = {"sub"}},
		["/mockhome/Downloads/sub"] = {isDir = true, entries = {}},
		["/mockhome/Pictures"] = {isDir = true, entries = {"avatar.png"}},
		["/mockhome/Pictures/avatar.png"] = {isDir = false, size = 512, mtime = 10},
		["/mockhome/space dir "] = {isDir = true, entries = {"note "}},
		["/mockhome/space dir /note "] = {isDir = false, size = 5, mtime = 10},
		["/mnt"] = {isDir = true, entries = {"photos"}},
		["/mnt/photos"] = {isDir = true, entries = {"album", "photo.jpg"}},
		["/mnt/photos/photo.jpg"] = {isDir = false, size = 999, mtime = 20},
		["/mnt/photos/album"] = {isDir = true, entries = {"inside.jpg"}},
		["/mnt/photos/album/inside.jpg"] = {isDir = false, size = 333, mtime = 21},
	}
	local function resolveMockFs(p)
		if type(p) ~= "string" or p:sub(1, 1) ~= "/" then return p end
		local cur = ""
		for seg in p:gmatch("[^/]+") do
			if seg == ".." then
				cur = cur:match("^(.*)/[^/]+$") or ""
			elseif seg ~= "." then
				cur = cur .. "/" .. seg
				if symlinks[cur] then cur = symlinks[cur] end
			end
		end
		return (cur == "") and "/" or cur
	end
	local bigEntries = {}
	for i = 1, 450 do
		local name = string.format("file_%03d.txt", i)
		bigEntries[i] = name
		fs["/mockhome/BigList/" .. name] = {isDir = false, size = i, mtime = i}
	end
	fs["/mockhome/BigList"] = {isDir = true, entries = bigEntries}
	local listDirCalls = {}
	local fileInfoCalls = {}
	local deferredRuns = {}

	local commonPanelMock = {}
	for k, v in pairs(commonMock) do commonPanelMock[k] = v end
	commonPanelMock.sendCmd = function(cmd) table.insert(sentCmds, cmd) end

	local function findNodes(root, pred, acc)
		acc = acc or {}
		if type(root) ~= "table" then return acc end
		if pred(root) then table.insert(acc, root) end
		if type(root.children) == "table" then
			for _, child in ipairs(root.children) do findNodes(child, pred, acc) end
		end
		return acc
	end
	local function assertMaxChildren(root, limit)
		if type(root) ~= "table" then return end
		if type(root.children) == "table" then
			assert(#root.children <= limit,
				"UI node " .. tostring(root.kind) .. " (" .. tostring(root.props and root.props.key)
				.. ") exceeded " .. tostring(limit) .. " children: " .. tostring(#root.children))
			for _, child in ipairs(root.children) do assertMaxChildren(child, limit) end
		end
	end

	local env = setmetatable({
		ui = makeUi(),
		require = function(path)
			if path:find("common", 1, true) then return commonPanelMock end
			if path:find("persistence", 1, true) then return persistenceMock end
			error("unexpected require: " .. tostring(path))
		end,
		panel = {render = function(tree) rendered = rendered + 1; lastTree = tree end, close = noop},
		noctalia = {
			state = {
				get = function(key) return values[key] end,
				set = function(key, value) values[key] = value end,
				watch = noop,
			},
			getConfig = function(key)
				return ({language = "en", enable_clipboard_action = true,
					panel_placement = "attached", show_device_name = false,
					battery_display = "icon_and_percent",
					file_picker_default_view = "list",
					file_picker_start_dir = "downloads",
					picker_quick_dirs = {"Pictures"}})[key]
			end,
			getenv = function(key) return key == "HOME" and "/mockhome" or nil end,
			expandPath = function(p) return p:gsub("^~", "/mockhome") end,
			listDir = function(dir)
				assert(type(dir) == "string" and dir:sub(1, 1) == "/",
					"listDir called with non-absolute path: " .. tostring(dir))
				table.insert(listDirCalls, dir)
				local entry = fs[resolveMockFs(dir)]
				if not entry or not entry.isDir then return nil, "no such dir" end
				return entry.entries
			end,
			fileInfo = function(p)
				assert(type(p) == "string" and p:sub(1, 1) == "/",
					"fileInfo called with non-absolute path: " .. tostring(p))
				table.insert(fileInfoCalls, p)
				local e = fs[resolveMockFs(p)]
				if not e then return nil end
				return {isDir = e.isDir, size = e.size or 0, mtime = e.mtime or 0}
			end,
			runAsync = function(argv, cb)
				if type(argv) == "table" and argv[1] == "true" then
					table.insert(deferredRuns, cb)
					return true
				end
				return false
			end,
			commandExists = function() return false end,
			mkdirAll = noop,
			pluginDataDir = function() return "/mock" end,
			readFile = function() return nil end,
			fileExists = function() return false end,
			json = {encode = function() return "{}" end},
			log = noop,
			notify = noop,
			notifyError = function(message) error(message) end,
			setUpdateInterval = noop,
		},
	}, {__index = _G})
	assert(loadfile(directory .. "/panel.luau", "t", env))()
	env.render()
	assert(rendered == 1, "panel did not render")

	-- Open picker and verify .. is preserved across symlinks in path bar, parent navigation, and Recents
	local shareBtn = findNodes(lastTree, function(n) return n.kind == "button" and n.props.key == "t-share" end)
	shareBtn[1].props.onClick()
	local pathIn = findNodes(lastTree, function(n) return n.kind == "input" and n.props.key and n.props.key:find("pick-path-", 1, true) end)
	pathIn[1].props.onSubmit("sub")
	assert(listDirCalls[#listDirCalls] == "/mockhome/Downloads/sub",
		"relative child dir must resolve against active directory, got: " .. tostring(listDirCalls[#listDirCalls]))
	pathIn = findNodes(lastTree, function(n) return n.kind == "input" and n.props.key and n.props.key:find("pick-path-", 1, true) end)
	pathIn[1].props.onSubmit("/mockhome/link/../album")
	assert(listDirCalls[#listDirCalls] == "/mockhome/link/../album",
		"must preserve .. across symlinks, got: " .. tostring(listDirCalls[#listDirCalls]))
	assert(#findNodes(lastTree, function(n) return n.kind == "row" and n.props.key and n.props.key:find("inside.jpg", 1, true) end) == 1,
		"symlink traversal must list /mnt/photos/album")
	-- Navigating up from .../album goes to .../link/.., and up again appends /.. rather than descending into /link
	local upBtn = findNodes(lastTree, function(n) return n.kind == "button" and n.props.key == "pick-up" end)
	upBtn[1].props.onClick()
	assert(listDirCalls[#listDirCalls] == "/mockhome/link/..",
		"up from /mockhome/link/../album expected /mockhome/link/.., got: " .. tostring(listDirCalls[#listDirCalls]))
	upBtn = findNodes(lastTree, function(n) return n.kind == "button" and n.props.key == "pick-up" end)
	upBtn[1].props.onClick()
	assert(listDirCalls[#listDirCalls] == "/mockhome/link/../..",
		"up from .../.. must append /.. rather than strip it, got: " .. tostring(listDirCalls[#listDirCalls]))

	-- Recents must keep .. in recent file paths so fileInfo/share target /mnt/photos/photo.jpg instead of /mockhome/photo.jpg
	values["pc.recentFiles"] = {"/mockhome/link/../photo.jpg"}
	local recentsPlace = findNodes(lastTree, function(n)
		return n.kind == "row" and n.props.key and n.props.key:find("__recents__", 1, true)
	end)
	recentsPlace[1].children[1].props.onClick()
	assert(fileInfoCalls[#fileInfoCalls] == "/mockhome/link/../photo.jpg",
		"Recents must preserve .. before fileInfo, got: " .. tostring(fileInfoCalls[#fileInfoCalls]))
	local recentRow = findNodes(lastTree, function(n)
		return n.kind == "row" and n.props.key and n.props.key:find("/mockhome/link/../photo.jpg", 1, true)
	end)
	assert(#recentRow == 1, "expected recent entry with preserved .. path")
	local sizeLabels = findNodes(recentRow[1], function(n)
		return n.kind == "label" and type(n.props.text) == "string" and n.props.text:find("999 B", 1, true) ~= nil
	end)
	assert(#sizeLabels == 1, "Recents must resolve /mockhome/link/../photo.jpg to /mnt/photos/photo.jpg (999 B)")
	recentRow[1].props.onClick()
	local confirmBtn = findNodes(lastTree, function(n) return n.kind == "button" and n.props.key == "pick-confirm" end)
	confirmBtn[1].props.onClick()
	assert(sentCmds[#sentCmds].op == "share_file" and sentCmds[#sentCmds].paths[1] == "/mockhome/link/../photo.jpg")

	-- Reopen picker, navigate via relative path, test >256-row UI chunking + external Load more + trailing spaces
	shareBtn = findNodes(lastTree, function(n) return n.kind == "button" and n.props.key == "t-share" end)
	shareBtn[1].props.onClick()
	pathIn = findNodes(lastTree, function(n) return n.kind == "input" and n.props.key and n.props.key:find("pick-path-", 1, true) end)
	pathIn[1].props.onSubmit("../BigList")
	assert(listDirCalls[#listDirCalls] == "/mockhome/Downloads/../BigList",
		"relative parent traversal must preserve .. cleanly, got: " .. tostring(listDirCalls[#listDirCalls]))
	while #deferredRuns > 0 do table.remove(deferredRuns, 1)({exitCode = 0}) end
	assertMaxChildren(lastTree, 256)
	local scrollNode = findNodes(lastTree, function(n) return n.kind == "scroll" and n.props.key == "pick-scroll" end)
	assert(#scrollNode == 1)
	assert(#findNodes(scrollNode[1], function(n) return n.kind == "row" and n.props.key == "pick-load-more" end) == 0,
		"pick-load-more must sit outside pick-scroll")
	local loadMore = findNodes(lastTree, function(n) return n.kind == "row" and n.props.key == "pick-load-more" end)
	assert(#loadMore == 1, "expected pick-load-more outside pick-scroll")
	assert(#findNodes(lastTree, function(n) return n.kind == "row" and n.props.key and n.props.key:find("pick-file-", 1, true) end) == 400,
		"expected all 400 initial files rendered in list view")
	loadMore[1].props.onClick()
	while #deferredRuns > 0 do table.remove(deferredRuns, 1)({exitCode = 0}) end
	assertMaxChildren(lastTree, 256)
	assert(#findNodes(lastTree, function(n) return n.kind == "row" and n.props.key and n.props.key:find("pick-file-", 1, true) end) == 450,
		"expected all 450 files rendered after Load more")
	local viewBtn = findNodes(lastTree, function(n) return n.kind == "button" and n.props.key == "pick-view" end)
	viewBtn[1].props.onClick()
	assertMaxChildren(lastTree, 256)
	assert(#findNodes(lastTree, function(n) return n.kind == "column" and n.props.key and n.props.key:find("pick-gtile-", 1, true) end) == 450)
	pathIn = findNodes(lastTree, function(n) return n.kind == "input" and n.props.key and n.props.key:find("pick-path-", 1, true) end)
	pathIn[1].props.onSubmit("../space dir ")
	assert(listDirCalls[#listDirCalls] == "/mockhome/Downloads/../BigList/../space dir ",
		"relative path with spaces must resolve cleanly and preserve .., got: " .. tostring(listDirCalls[#listDirCalls]))

	print("ok: panel builds dense UI child lists for connected/charging devices and handles >256 picker items")
elseif mode == "service" then
	local values, watches, asyncCmds, errors = {}, {}, {}, {}
	local diskFiles = {}
	local env
	env = setmetatable({
		os = setmetatable({time = function() return 1000 end}, {__index = os}),
		require = function(p)
			if p:find("adb", 1, true) then
				return {listDevicesAsync = function(cb) cb({}) end, connectAsync = noop, disconnect = noop, usbMode = noop}
			elseif p:find("scrcpy", 1, true) then
				return {isRunning = function(_, cb) cb(false) end, start = function() return true end, stop = noop}
			elseif p:find("persistence", 1, true) then
				return {loadHistory = function() return {} end, loadName = function() return nil end, loadParams = function() return {} end, saveParams = noop, addHistory = noop}
			elseif p:find("shell", 1, true) then
				return assert(loadfile(directory .. "/lib/shell.luau", "t", env))()
			elseif p:find("common", 1, true) then
				return assert(loadfile(directory .. "/lib/common.luau", "t", env))()
			end
			error("unexpected require: " .. p)
		end,
		noctalia = {
			state = {
				get = function(k) return values[k] end,
				set = function(k, v) values[k] = v; if watches[k] then watches[k](v) end end,
				watch = function(k, cb) watches[k] = cb end,
			},
			getConfig = function(k)
				if k == "state_update_interval" then return 30 end
				if k == "poll_interval_ms" then return 3000 end
				return "en"
			end,
			pluginDir = function() return directory end,
			pluginDataDir = function() return "/mock" end,
			readFile = function(p) return diskFiles[p] end,
			writeFile = function(p, c) diskFiles[p] = c end,
			commandExists = function() return true end,
			runAsync = function(cmd, cb)
				table.insert(asyncCmds, cmd)
				if cmd:find("%.devices") then
					if cb then cb({exitCode = 0, stdout = "(['dev1'],)", stderr = ""}) end
				elseif cmd:find("Properties%.GetAll") and cmd:find("org%.kde%.kdeconnect%.device'") then
					if cb then cb({exitCode = 0, stdout = "({'name': <'Phone'>, 'isPaired': <true>, 'isReachable': <true>},)", stderr = ""}) end
				elseif cb then
					cb({exitCode = 0, stdout = "(false,)", stderr = ""})
				end
				return true
			end,
			runStream = function() return true end,
			togglePanel = function() return true end,
			setUpdateInterval = noop,
			notify = noop,
			notifyError = function(title, body) table.insert(errors, {title, body}) end,
			log = noop,
			json = {encode = function() return "{}" end, decode = function() return {} end},
		},
	}, {__index = _G})
	assert(loadfile(directory .. "/service.luau", "t", env))()
	asyncCmds = {}

	watches["pc.cmd"]({op = "share_file", device = "", paths = {"/tmp/trailing ", "/tmp/a#b?c%20d.txt"}, seq = 1})
	assert(#asyncCmds == 1)
	assert(asyncCmds[1] == "kdeconnect-cli --share 'file:///tmp/trailing%20' 'file:///tmp/a%23b%3Fc%2520d.txt' -d 'dev1'",
		"expected encoded file:// URLs, got: " .. tostring(asyncCmds[1]))
	assert(values["pc.recentFiles"][1] == "/tmp/trailing " and values["pc.recentFiles"][2] == "/tmp/a#b?c%20d.txt")

	asyncCmds = {}
	watches["pc.cmd"]({op = "share_file", device = "dev1", paths = {"relative.txt"}, seq = 2})
	assert(#asyncCmds == 0 and #errors == 1, "relative share path must be rejected")

	asyncCmds = {}
	watches["pc.cmd"]({op = "sms_send", device = "dev1", destination = "123", text = "hi", attachment = "/tmp/att #1 ", seq = 3})
	assert(#asyncCmds == 1 and asyncCmds[1]:find("--attachment 'file:///tmp/att%20%231%20'", 1, true) ~= nil,
		"expected encoded attachment URL, got: " .. tostring(asyncCmds[1]))

	asyncCmds = {}
	watches["pc.cmd"]({op = "share_file", device = "dev1", paths = {"/mockhome/link/../photo.jpg"}, seq = 4})
	assert(#asyncCmds == 1 and asyncCmds[1] == "kdeconnect-cli --share 'file:///mockhome/link/../photo.jpg' -d 'dev1'",
		"expected file:// URL preserving .. segments, got: " .. tostring(asyncCmds[1]))

	print("ok: service encodes file:// URLs and rejects relative paths")
else
	error("Unknown test case: " .. tostring(mode))
end
