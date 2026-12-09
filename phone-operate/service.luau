-- service.luau
-- Combined backend service:
--   1) KDE Connect logic (ported from phone-connect, keeping the pc.* state contract)
--   2) adb/scrcpy casting logic (adb devices merged into pc.devices/pc.order,
--      cast commands via pc.cmd, active state published on pc.running)

-- -- Dependencies (supported since plugin_api 22) -----------------------------
local adb = require("./lib/adb.luau")
local scrcpy = require("./lib/scrcpy.luau")
local persistence = require("./lib/persistence.luau")
local shell = require("./lib/shell.luau")
local common = require("./lib/common.luau")

local t = common.t
local shellQuote = shell.quote

-- ── State contract (read by UI entries) ──────────────────────────────────────
--   noctalia.state "pc.backend"   : { available=bool, name="KDE Connect"|"None" }
--   noctalia.state "pc.devices"   : { [id] = deviceRecord }; id is KDE device id or
--                                   "adb:<serial>"; adb records include source="adb", adbId, transport
--   noctalia.state "pc.order"     : { id, ... } device display order
--   noctalia.state "pc.selected"  : string  currently selected device id
--   noctalia.state "pc.cmd"       : { op, device, [args...], seq }  UI -> service
--   noctalia.state "pc.running"   : { [adbId] = true } active scrcpy sessions
--
-- ── KDE Connect DBus surface ──────────────────────────────────────────────────
--   service   : org.kde.kdeconnect
--   daemon    : /modules/kdeconnect  iface org.kde.kdeconnect.daemon
--   device    : /modules/kdeconnect/devices/<id>  iface org.kde.kdeconnect.device
--   battery   : <dev>/battery  props: charge(i),isCharging(b)
--   mpris     : <dev>/mprisremote iface org.kde.kdeconnect.device.mprisremote

local SVC = "org.kde.kdeconnect"
local DAEMON_PATH = "/modules/kdeconnect"
local DAEMON_IFACE = "org.kde.kdeconnect.daemon"
local DEV_IFACE = "org.kde.kdeconnect.device"
local PROPS_IFACE = "org.freedesktop.DBus.Properties"
local BATTERY_IFACE = "org.kde.kdeconnect.device.battery"
local CONN_IFACE = "org.kde.kdeconnect.device.connectivity_report"
local MPRIS_IFACE = "org.kde.kdeconnect.device.mprisremote"

local function gdbusGetAll(devPath, iface)
	return table.concat({
		"gdbus call --session",
		"--dest", shellQuote(SVC),
		"--object-path", shellQuote(devPath),
		"--method", shellQuote(PROPS_IFACE .. ".GetAll"),
		shellQuote(iface),
	}, " ")
end

-- Parse gdbus output values (ported from phone-connect)
local function parseGdbusValue(raw)
	if raw == nil then return nil end
	raw = raw:gsub("^%s+", ""):gsub("%s+$", "")
	local inner = raw:match("^%(<(.+)>%,?%)?$")
	if inner then
		if inner == "true" then return true end
		if inner == "false" then return false end
		local n = tonumber(inner)
		if n then return n end
		local s = inner:match("^'(.*)'$") or inner:match('^"(.*)"$')
		if s then return s end
		return inner
	end
	local bare = raw:match("^%((.-)%,?%)$")
	if bare == nil then bare = raw end
	bare = bare:gsub("%s+$", ""):gsub(",%s*$", "")
	if bare == "true" then return true end
	if bare == "false" then return false end
	local n = tonumber(bare)
	if n then return n end
	local s = bare:match("^'(.*)'$") or bare:match('^"(.*)"$')
	if s then return s end
	return bare
end

local function parseGdbusStringArray(raw)
	if raw == nil then return {} end
	local arr = raw:match("%[(.-)%]")
	if arr == nil then return {} end
	local out = {}
	for item in arr:gmatch("'([^']*)'") do
		table.insert(out, item)
	end
	return out
end

local function parseVariantInner(v)
	if v == "true" then return true end
	if v == "false" then return false end
	local n = tonumber(v)
	if n then return n end
	local s = v:match("^'(.*)'$") or v:match('^"(.*)"$')
	if s ~= nil then return s end
	if v:sub(1, 1) == "[" then
		local arr = {}
		for item in v:gmatch("'([^']*)'") do table.insert(arr, item) end
		for item in v:gmatch('"([^"]*)"') do table.insert(arr, item) end
		return arr
	end
	return v
end

local function parseGdbusVariantDict(raw)
	local out = {}
	if raw == nil then return out end
	for key, vraw in raw:gmatch("'([^']+)'%s*:%s*(%b<>)") do
		out[key] = parseVariantInner(vraw:sub(2, -2))
	end
	return out
end

-- -- Device model (pc.devices map + pc.order, shared by adb and KDE) ---------
local devices = {}
local deviceOrder = {}
local intervalMs -- forward-declared
local combinedIntervalMs -- forward-declared

-- Wi-Fi serials look like "192.168.1.3:5555"; USB serials carry no IP
local function adbIpOf(serial)
	return serial:match("^(%d+%.%d+%.%d+%.%d+):%d+$")
end

-- Match adb devices to KDE Connect devices by LAN IP and populate adbId so
-- KDE device cards can launch casting directly.
-- Single-device fallback applies only when both adb and KDE have one device
-- (USB-connected phones have no IP in adb devices -l). Disabled when multiple
-- KDE devices exist to avoid mapping every card to the same adb target.
local function matchKdeToAdb()
	local ipToAdb = {}
	local adbIds = {}
	local kdeIds = {}
	for _, id in ipairs(deviceOrder) do
		local d = devices[id]
		if d then
			if d.source == "adb" then
				if d.ip then ipToAdb[d.ip] = d.adbId end
				adbIds[#adbIds + 1] = d.adbId
			else
				kdeIds[#kdeIds + 1] = id
			end
		end
	end
	local singleAdb = (#adbIds == 1) and adbIds[1] or nil
	local singleKde = (#kdeIds == 1) and kdeIds[1] or nil
	for _, id in ipairs(deviceOrder) do
		local d = devices[id]
		if d and d.source ~= "adb" then
			local match = d.ipv4 and ipToAdb[d.ipv4] or nil
			if not match and singleAdb and singleKde == id and d.isReachable == true then
				match = singleAdb
			end
			if d.adbId ~= match then
				d.adbId = match
				devices[id] = d
			end
		end
	end
end

local function snapshotDevices()
	local snap = {}
	for _, id in ipairs(deviceOrder) do
		local d = devices[id]
		if d then snap[id] = d end
	end
	return snap
end

local function publishDevices()
	matchKdeToAdb()
	noctalia.state.set("pc.devices", snapshotDevices())
	noctalia.state.set("pc.order", deviceOrder)
end

-- -- Persistent state (selected / imageMap / aliasMap) ----------------------
local DATA_FILE

local function dataPath()
	if DATA_FILE then return DATA_FILE end
	local dir = noctalia.pluginDataDir()
	if not dir then return nil end
	DATA_FILE = dir .. "/state.json"
	return DATA_FILE
end

local function loadData()
	local p = dataPath()
	if not p then return {} end
	local raw = noctalia.readFile(p)
	if not raw then return {} end
	local ok, data = pcall(noctalia.json.decode, raw)
	if ok and type(data) == "table" then return data end
	return {}
end

local function saveData(data)
	local p = dataPath()
	if not p then return end
	local ok, encoded = pcall(noctalia.json.encode, data)
	if ok and encoded then noctalia.writeFile(p, encoded) end
end

-- Persist a single field merged into state.json
local function persistField(key, value)
	local data = loadData()
	data[key] = value
	saveData(data)
end

local function filterAbsPaths(tbl)
	if type(tbl) ~= "table" then return {} end
	local out = {}
	for _, p in ipairs(tbl) do
		if type(p) == "string" and p:sub(1, 1) == "/" then
			table.insert(out, p)
		end
	end
	return out
end

do
	local saved = loadData()
	if saved.selected and type(saved.selected) == "string" and saved.selected ~= "" then
		noctalia.state.set("pc.selected", saved.selected)
	end
	noctalia.state.set("pc.imageMap", saved.imageMap or {})
	noctalia.state.set("pc.aliasMap", saved.aliasMap or {})
	noctalia.state.set("pc.pinnedDirs", filterAbsPaths(saved.pinnedDirs))
	noctalia.state.set("pc.recentFiles", filterAbsPaths(saved.recentFiles))
	noctalia.state.set("pc.showHidden", saved.showHidden == true)
	if type(saved.lastPickerDir) == "string"
		and (saved.lastPickerDir == "__recents__" or saved.lastPickerDir:sub(1, 1) == "/") then
		noctalia.state.set("pc.lastPickerDir", saved.lastPickerDir)
	end
end

-- -- Translations (flatten nested JSON to dotted keys in pc.trTable) ----------
local function flattenTable(tbl, prefix)
	local out = {}
	for k, v in pairs(tbl) do
		local full = prefix and (prefix .. "." .. k) or k
		if type(v) == "table" then
			local sub = flattenTable(v, full)
			for sk, sv in pairs(sub) do out[sk] = sv end
		else
			out[full] = v
		end
	end
	return out
end

local function loadTranslations(lang)
	local dir = noctalia.pluginDir()
	if not dir then return {} end
	local raw = noctalia.readFile(dir .. "/translations/" .. lang .. ".json")
	if not raw then return {} end
	local ok, data = pcall(noctalia.json.decode, raw)
	if ok and type(data) == "table" then return flattenTable(data) end
	return {}
end

local function publishTranslations(lang)
	local tbl = loadTranslations(lang or "en")
	noctalia.state.set("pc.trTable", tbl)
	noctalia.state.set("pc.lang", lang)
end

publishTranslations(noctalia.getConfig("language") or "en")

-- -- Backend availability ---------------------------------------------------
local function detectBackend()
	local hasGdbus = noctalia.commandExists("gdbus")
	local hasCli = noctalia.commandExists("kdeconnect-cli")
	local available = noctalia.commandExists("kdeconnectd") or hasGdbus or hasCli
	if hasGdbus then
		noctalia.runAsync(
			"gdbus call --session --dest org.freedesktop.DBus "
				.. "--object-path /org/freedesktop/DBus "
				.. "--method org.freedesktop.DBus.NameHasOwner "
				.. shellQuote(SVC),
			function(res)
				local owned = false
				if res and res.exitCode == 0 then
					owned = parseGdbusValue(res.stdout or "") == true
				end
				noctalia.state.set("pc.backend", {
					available = owned,
					name = owned and "KDE Connect" or "None",
					hasGdbus = hasGdbus,
					hasCli = hasCli,
				})
			end
		)
	else
		noctalia.state.set("pc.backend", {
			available = available,
			name = available and "KDE Connect" or "None",
			hasGdbus = false,
			hasCli = hasCli,
		})
	end
end

-- -- KDE device property queries --------------------------------------------
local function fetchDeviceProps(id, cb)
	local devPath = DAEMON_PATH .. "/devices/" .. id
	noctalia.runAsync(gdbusGetAll(devPath, DEV_IFACE), function(res)
		local d = devices[id] or { id = id }
			if res and res.exitCode == 0 then
				local p = parseGdbusVariantDict(res.stdout or "")
				d.name = p.name
				d.type = p.type
				d.isReachable = p.isReachable
				d.isPaired = p.isPaired
				local v4, v6
			if type(p.reachableAddresses) == "table" then
				for _, a in ipairs(p.reachableAddresses) do
					if type(a) == "string" then
						if not v4 and a:find(".", 1, true) then v4 = a end
						if not v6 and a:find(":", 1, true) then v6 = a end
					end
				end
			end
			d.ipv4 = v4
			d.ipv6 = v6
		else
			d.isReachable = false
		end
		devices[id] = d
		publishDevices()
		if cb then cb() end
	end)
end

local function fetchMpris(id, cb)
	local d = devices[id]
	if not d then
		if cb then cb() end
		return
	end
	local devPath = DAEMON_PATH .. "/devices/" .. id
	noctalia.runAsync(gdbusGetAll(devPath .. "/mprisremote", MPRIS_IFACE), function(res)
		local d2 = devices[id]
		if d2 and res and res.exitCode == 0 then
			local p = parseGdbusVariantDict(res.stdout or "")
			d2.mediaisPlaying = p.isPlaying
			d2.mediatitle = p.title
			d2.mediaartist = p.artist
			d2.mediaalbum = p.album
			d2.medialocalAlbumArtUrl = p.localAlbumArtUrl
			d2.medialength = p.length
			d2.mediaposition = p.position
			d2.mediacanSeek = p.canSeek
			local art = d2.medialocalAlbumArtUrl
			if art and art ~= "" then
				if art:sub(1, 7) == "file://" then art = art:sub(8) end
				d2.mediaArtPath = art
			end
			devices[id] = d2
		end
		publishDevices()
		noctalia.setUpdateInterval(combinedIntervalMs())
		if cb then cb() end
	end)
end

local function runCli(args, cb)
	noctalia.runAsync("kdeconnect-cli " .. args, function(res)
		if res and res.exitCode ~= 0 then
			noctalia.log("[phone-operate] kdeconnect-cli failed: " .. (res.stderr or ""))
		end
		if cb then cb(res) end
	end)
end

local function fetchBattery(id)
	local d = devices[id]
	if not d or not (d.isPaired and d.isReachable) then return end
	local devPath = DAEMON_PATH .. "/devices/" .. id
	noctalia.runAsync(gdbusGetAll(devPath .. "/battery", BATTERY_IFACE), function(res)
		if res and res.exitCode == 0 then
			local d2 = devices[id]
			if d2 then
				local p = parseGdbusVariantDict(res.stdout or "")
				d2.batteryCharge = p.charge
				d2.batteryCharging = p.isCharging
				devices[id] = d2
				publishDevices()
			end
		end
	end)
end

local function fetchDeviceExtras(id)
	local d = devices[id]
	if not d then return end
	if not (d.isPaired and d.isReachable) then return end
	local devPath = DAEMON_PATH .. "/devices/" .. id
	fetchBattery(id)
	noctalia.runAsync(gdbusGetAll(devPath .. "/connectivity_report", CONN_IFACE),
		function(res)
			if res and res.exitCode == 0 then
				local d2 = devices[id]
				if d2 then
					local p = parseGdbusVariantDict(res.stdout or "")
					d2.networkType = p.cellularNetworkType
					d2.networkStrength = p.cellularNetworkStrength
					devices[id] = d2
					publishDevices()
					if (type(d2.networkType) ~= "string" or d2.networkType == "")
						and d2.networkStrength == -1 then
						local now = os.time()
						local last = d2._netRefreshAt or 0
						if now - last > 120 then
							d2._netRefreshAt = now
							devices[id] = d2
							runCli("--refresh -d " .. shellQuote(id))
						end
					end
				end
			end
		end)
	fetchMpris(id)
end

-- -- KDE full refresh -------------------------------------------------------
local refreshing = false
local refreshLockedAt = 0
local ensureMonitors -- forward-declared

local function refreshDevices()
	if refreshing then
		if os.clock() - refreshLockedAt > 3.0 then
			refreshing = false
			noctalia.log("[phone-operate] refresh lock stale; reset")
		else
			return
		end
	end
	refreshing = true
	refreshLockedAt = os.clock()
	noctalia.runAsync(
		"gdbus call --session --dest " .. SVC
			.. " --object-path " .. DAEMON_PATH
			.. " --method " .. DAEMON_IFACE .. ".devices false false",
		function(res)
			refreshing = false
			if not res or res.exitCode ~= 0 then
				noctalia.log("[phone-operate] devices() failed: " .. (res and res.stderr or "nil"))
				return
			end
			local ids = parseGdbusStringArray(res.stdout or "")
			local seen = {}
			for _, id in ipairs(ids) do seen[id] = true end
			-- Remove disappeared KDE devices while preserving "adb:" entries
			for i = #deviceOrder, 1, -1 do
				local oid = deviceOrder[i]
				if oid:sub(1, 4) ~= "adb:" and not seen[oid] then
					devices[oid] = nil
					table.remove(deviceOrder, i)
				end
			end
			for _, id in ipairs(ids) do
				if not devices[id] then
					table.insert(deviceOrder, id)
					devices[id] = { id = id }
				end
			end
			local idx = 1
			local function fetchNext()
				if idx > #deviceOrder then
					publishDevices()
					for _, id2 in ipairs(deviceOrder) do
						if id2:sub(1, 4) ~= "adb:" then fetchDeviceExtras(id2) end
					end
					ensureMonitors()
					return
				end
				local id = deviceOrder[idx]
				idx = idx + 1
				if id:sub(1, 4) == "adb:" then
					fetchNext()
				else
					fetchDeviceProps(id, fetchNext)
				end
			end
			fetchNext()
		end)
end

-- -- Real-time media and battery sync (gdbus monitor, best-effort) ----------
local monitors = {}
local batteryMonitors = {}
local daemonMonitorActive = false
local lastDaemonEventAt = 0
local lastMediaEventAt = {}
local lastBatteryEventAt = {}

ensureMonitors = function()
	if not daemonMonitorActive then
		local ok = noctalia.runStream(
			"gdbus monitor --session --dest " .. SVC
				.. " --object-path " .. shellQuote(DAEMON_PATH),
			function(line)
				if line == nil or line == "" then return end
				local now = os.clock()
				if now - lastDaemonEventAt > 0.5 then
					lastDaemonEventAt = now
					refreshDevices()
				end
			end)
		if ok then daemonMonitorActive = true end
	end
	for _, id in ipairs(deviceOrder) do
		local d = devices[id]
		if not monitors[id] and d and d.source ~= "adb" and d.isPaired and d.isReachable then
			local ok = noctalia.runStream(
				"gdbus monitor --session --dest " .. SVC
					.. " --object-path " .. shellQuote(DAEMON_PATH .. "/devices/" .. id .. "/mprisremote"),
				function(line)
					if line == nil or line == "" then return end
					if not line:lower():find("propertieschanged") then return end
					local now = os.clock()
					local last = lastMediaEventAt[id] or 0
					if now - last > 0.25 then
						lastMediaEventAt[id] = now
						fetchMpris(id)
					end
				end)
			if ok then monitors[id] = true end
		end
		if not batteryMonitors[id] and d and d.source ~= "adb" and d.isPaired and d.isReachable then
			local ok = noctalia.runStream(
				"gdbus monitor --session --dest " .. SVC
					.. " --object-path " .. shellQuote(DAEMON_PATH .. "/devices/" .. id .. "/battery"),
				function(line)
					if line == nil or line == "" then return end
					local l = line:lower()
					if not (l:find("refreshed") or l:find("propertieschanged")) then return end
					local now = os.clock()
					local last = lastBatteryEventAt[id] or 0
					if now - last > 1.0 then
						lastBatteryEventAt[id] = now
						fetchBattery(id)
					end
				end)
			if ok then batteryMonitors[id] = true end
		end
	end
	for id in pairs(monitors) do
		if not devices[id] then monitors[id] = nil end
	end
	for id in pairs(batteryMonitors) do
		if not devices[id] then batteryMonitors[id] = nil end
	end
end

-- -- Native file picker request state ---------------------------------------
local pendingPick = nil
local pickSeq = 0

local function clearPendingPick()
	pendingPick = nil
	noctalia.state.set("pc.pickRequest", nil)
end


-- -- gdbus sub-interface helpers --------------------------------------------
local function gdbusDeviceMethod(id, method, cb)
	local path = DAEMON_PATH .. "/devices/" .. id
	noctalia.runAsync(
		"gdbus call --session --dest " .. SVC
			.. " --object-path " .. path
			.. " --method " .. DEV_IFACE .. "." .. method,
		function(res)
			if res and res.exitCode ~= 0 then
				noctalia.log("[phone-operate] " .. method .. " failed: " .. (res.stderr or ""))
			end
			if cb then cb(res) end
		end)
end

local function gdbusSubMethod(id, sub, method, extraArgs, cb)
	local path = DAEMON_PATH .. "/devices/" .. id .. "/" .. sub
	local iface = "org.kde.kdeconnect.device." .. sub
	local cmd = "gdbus call --session --dest " .. SVC
		.. " --object-path " .. shellQuote(path)
		.. " --method " .. shellQuote(iface .. "." .. method)
	if extraArgs and extraArgs ~= "" then cmd = cmd .. " " .. extraArgs end
	noctalia.runAsync(cmd, function(res)
		if res and res.exitCode ~= 0 then
			noctalia.log("[phone-operate] " .. sub .. "." .. method .. " failed: " .. (res.stderr or ""))
		end
		if cb then cb(res) end
	end)
end

local function gdbusSubMethodValue(id, sub, method, cb)
	gdbusSubMethod(id, sub, method, "", function(res)
		if not res or res.exitCode ~= 0 then cb(nil); return end
		cb(parseGdbusValue(res.stdout or ""))
	end)
end

-- -- scrcpy state and adb polling -------------------------------------------
local scrcpyRunning = {}
local lastRunningJson = nil

local function publishRunning()
	local json = noctalia.json.encode(scrcpyRunning)
	if json ~= lastRunningJson then
		lastRunningJson = json
		noctalia.state.set("pc.running", scrcpyRunning)
	end
end

local function refreshAdbDevices()
	adb.listDevicesAsync(function(adbList)
		if adbList == nil then
			-- Preserve the previous device list if adb fails so cards do not flicker
			return
		end
		for id in pairs(devices) do
			if id:sub(1, 4) == "adb:" then devices[id] = nil end
		end
		for i = #deviceOrder, 1, -1 do
			if deviceOrder[i]:sub(1, 4) == "adb:" then table.remove(deviceOrder, i) end
		end
		for _, ad in ipairs(adbList) do
			local customName = persistence.loadName(ad.id)
			local label = customName or ad.model or ad.id
			local ip = adbIpOf(ad.id)
			devices["adb:" .. ad.id] = {
				id = "adb:" .. ad.id,
				adbId = ad.id,
				source = "adb",
				name = label,
				type = "phone",
				isPaired = true,
				isReachable = ad.online == true,
				transport = ad.transport,
				model = ad.model,
				ip = ip,
			}
			table.insert(deviceOrder, "adb:" .. ad.id)
		end
		publishDevices()
		-- USB devices have no IP in adb devices -l: query Wi-Fi IP asynchronously
		-- (cached) to match against KDE Connect. Wi-Fi serials already include IP.
		local now = os.time()
		for _, ad in ipairs(adbList) do
			if not adbIpOf(ad.id) and ad.online == true then
				local d = devices["adb:" .. ad.id]
				if d and (not d.ip or now - (d._ipFetchedAt or 0) > 60) then
					d._ipFetchedAt = now
					devices["adb:" .. ad.id] = d
					adb.deviceIpAsync(ad.id, function(ip)
						local d2 = devices["adb:" .. ad.id]
						if d2 and ip and ip ~= "" then
							d2.ip = ip
							devices["adb:" .. ad.id] = d2
							publishDevices()
						end
					end)
				end
			end
		end
	end)
end

local function cleanupRecordings()
	local maxFiles = noctalia.getConfig("record_max_files") or 10
	local dir = noctalia.pluginDataDir()
	noctalia.runAsync(string.format(
		"ls -1t %s/rec_*.mp4 2>/dev/null | tail -n +%d | xargs -r rm -f",
		shellQuote(dir), maxFiles + 1
	), function() end)
end

local function pruneRunning()
	local pending = {}
	for adbId, _ in pairs(scrcpyRunning) do
		pending[#pending + 1] = adbId
	end
	if #pending == 0 then
		publishRunning()
		return
	end
	local done = 0
	for _, adbId in ipairs(pending) do
		scrcpy.isRunning(adbId, function(alive)
			if not alive then scrcpyRunning[adbId] = nil end
			done = done + 1
			if done >= #pending then publishRunning() end
		end)
	end
end

-- -- Command execution (pc.cmd channel) -------------------------------------
-- Most ops are sent by the UI via pc.cmd; these are also kept for external IPC
-- (noctalia msg ...): share_text, share_file, accept, reject, launch_sms_app,
-- stop_all_cast, adb_connect, and usb_mode.
local MAX_RECENT_FILES = 20

-- Encode absolute local paths as percent-encoded file:// URLs so kdeconnect-cli /
-- QUrl::fromUserInput cannot trim trailing spaces, resolve relative paths, or split #/?
local function pathToFileUrl(path)
	if type(path) ~= "string" or path:sub(1, 1) ~= "/" then return nil end
	local encoded = path:gsub("([^A-Za-z0-9._~/-])", function(c)
		return string.format("%%%02X", c:byte())
	end)
	return "file://" .. encoded
end

local function shareArgToUrl(raw)
	if type(raw) ~= "string" or raw == "" then return nil, false end
	if raw:sub(1, 1) == "/" then
		return pathToFileUrl(raw), true
	end
	if raw:match("^file://") or raw:match("^https?://") then
		return raw, false
	end
	return nil, false
end

local function resolveTargetDevice(dev)
	local function kdeForAdb(serial)
		for _, id in ipairs(deviceOrder) do
			local d = devices[id]
			if d and d.source ~= "adb" and d.adbId == serial then return id end
		end
		return nil
	end
	if type(dev) == "string" and dev ~= "" then
		if dev:sub(1, 4) == "adb:" then
			return kdeForAdb(dev:sub(5)) or dev
		end
		return dev
	end
	local sel = noctalia.state.get("pc.selected")
	if type(sel) == "string" and sel ~= "" then
		if sel:sub(1, 4) == "adb:" then
			local matched = kdeForAdb(sel:sub(5))
			if matched then return matched end
		elseif devices[sel] then
			return sel
		end
	end
	for _, id in ipairs(deviceOrder) do
		local d = devices[id]
		if d and d.source ~= "adb" and d.isPaired and d.isReachable then return id end
	end
	for _, id in ipairs(deviceOrder) do
		local d = devices[id]
		if d and d.source ~= "adb" then return id end
	end
	return ""
end

local function recordRecentFiles(paths)
	if type(paths) ~= "table" or #paths == 0 then return end
	local existing = noctalia.state.get("pc.recentFiles") or {}
	local nextList, seen = {}, {}
	local function add(p)
		if type(p) == "string" and p:sub(1, 1) == "/" and not seen[p] and #nextList < MAX_RECENT_FILES then
			seen[p] = true
			table.insert(nextList, p)
		end
	end
	for _, p in ipairs(paths) do add(p) end
	for _, p in ipairs(existing) do add(p) end
	noctalia.state.set("pc.recentFiles", nextList)
	persistField("recentFiles", nextList)
end

local function handleCommand(cmd)
	if type(cmd) ~= "table" then return end
	local op = cmd.op
	local dev = cmd.device or ""
	local function mutating(fn)
		fn(function() refreshDevices() end)
	end
	if op == "refresh" then
		refreshDevices()
		refreshAdbDevices()
	elseif op == "select" then
		noctalia.state.set("pc.selected", dev)
		persistField("selected", dev)
	elseif op == "ring" then
		runCli("--ring -d " .. shellQuote(dev))
	elseif op == "ping" then
		local msg = cmd.message or ""
		if msg ~= "" then
			runCli("--ping-msg " .. shellQuote(msg) .. " -d " .. shellQuote(dev))
		else
			runCli("--ping -d " .. shellQuote(dev))
		end
	elseif op == "clipboard" then
		runCli("--send-clipboard -d " .. shellQuote(dev))
	elseif op == "share_text" then
		runCli("--share-text " .. shellQuote(cmd.text or "") .. " -d " .. shellQuote(dev))
	elseif op == "share_file" then
		clearPendingPick()
		local targetDev = resolveTargetDevice(dev)
		if targetDev == "" then
			noctalia.notifyError(t("error.no_device"), t("error.no_device_hint"))
			return
		end
		local rawPaths = cmd.paths or (cmd.path and { cmd.path }) or {}
		local displayItems, localFiles, shareUrls, rejected = {}, {}, {}, {}
		for _, p in ipairs(rawPaths) do
			if type(p) == "string" and p ~= "" then
				local url, isLocal = shareArgToUrl(p)
				if url then
					table.insert(displayItems, p)
					table.insert(shareUrls, url)
					if isLocal then table.insert(localFiles, p) end
				else
					table.insert(rejected, p)
				end
			end
		end
		if #rejected > 0 then
			noctalia.log("[phone-operate] rejected non-absolute share path: " .. table.concat(rejected, ", "))
			if #shareUrls == 0 then
				noctalia.notifyError(t("error.share_failed"), "Path must be an absolute local path: " .. rejected[1])
				return
			end
		end
		if #shareUrls > 0 then
			local quoted = {}
			for _, url in ipairs(shareUrls) do
				table.insert(quoted, shellQuote(url))
			end
			noctalia.runAsync(
				"kdeconnect-cli --share " .. table.concat(quoted, " ")
					.. " -d " .. shellQuote(targetDev),
				function(res)
					if res and res.exitCode ~= 0 then
						noctalia.notifyError(t("error.share_failed"), res.stderr or "")
					end
				end)
			recordRecentFiles(localFiles)
			local detail
			if #displayItems == 1 then
				detail = displayItems[1]
			elseif #displayItems <= 3 then
				detail = table.concat(displayItems, ", ")
			else
				detail = tostring(#displayItems) .. " files (" .. displayItems[1] .. ", " .. displayItems[2] .. ", ...)"
			end
			local aliasMap = noctalia.state.get("pc.aliasMap") or {}
			local devRec = devices[targetDev]
			local devLabel = aliasMap[targetDev] or (devRec and devRec.name)
			local body = (type(devLabel) == "string" and devLabel ~= "")
				and (devLabel .. " — " .. detail) or detail
			noctalia.notify(t("notify.file_shared"), body)
		end
	elseif op == "set_image" then
		clearPendingPick()
		local targetDev = resolveTargetDevice(dev)
		local p = cmd.path
		if targetDev ~= "" and type(p) == "string" and p:sub(1, 1) == "/" then
			local map = noctalia.state.get("pc.imageMap") or {}
			map[targetDev] = p
			noctalia.state.set("pc.imageMap", map)
			persistField("imageMap", map)
			recordRecentFiles({ p })
			noctalia.log("[phone-operate] picked image for " .. targetDev .. ": " .. p)
		end
	elseif op == "set_show_hidden" then
		local show = cmd.show == true
		noctalia.state.set("pc.showHidden", show)
		persistField("showHidden", show)
	elseif op == "set_last_picker_dir" then
		local dir = cmd.path
		if type(dir) == "string" and (dir == "__recents__" or dir:sub(1, 1) == "/") then
			noctalia.state.set("pc.lastPickerDir", dir)
			persistField("lastPickerDir", dir)
		end
	elseif op == "add_pinned_dir" then
		local dir = cmd.path
		if type(dir) == "string" and dir:sub(1, 1) == "/" then
			local list = noctalia.state.get("pc.pinnedDirs") or {}
			local nextList, seen = {}, {}
			for _, p in ipairs(list) do
				if type(p) == "string" and p ~= "" and not seen[p] then
					seen[p] = true
					table.insert(nextList, p)
				end
			end
			if not seen[dir] then table.insert(nextList, dir) end
			noctalia.state.set("pc.pinnedDirs", nextList)
			persistField("pinnedDirs", nextList)
		end
	elseif op == "remove_pinned_dir" then
		local dir = cmd.path
		if type(dir) == "string" and dir ~= "" then
			local list = noctalia.state.get("pc.pinnedDirs") or {}
			local nextList = {}
			for _, p in ipairs(list) do
				if type(p) == "string" and p ~= "" and p ~= dir then
					table.insert(nextList, p)
				end
			end
			noctalia.state.set("pc.pinnedDirs", nextList)
			persistField("pinnedDirs", nextList)
		end
	elseif op == "set_alias" then
		local map = noctalia.state.get("pc.aliasMap") or {}
		local alias = cmd.alias or ""
		if alias == "" then map[dev] = nil else map[dev] = alias end
		noctalia.state.set("pc.aliasMap", map)
		persistField("aliasMap", map)
	elseif op == "pick_image" or op == "pick_share" then
		if pendingPick and os.time() - pendingPick.started <= 120 then
			noctalia.notifyError(t("error.pick_in_progress"))
		else
			local targetDev = resolveTargetDevice(dev)
			local purpose = (op == "pick_share") and "share" or "image"
			local started = os.time()
			pickSeq = pickSeq + 1
			pendingPick = {
				device = targetDev,
				started = started,
				purpose = purpose,
			}
			noctalia.state.set("pc.pickRequest", {
				device = targetDev,
				purpose = purpose,
				started = started,
				seq = pickSeq,
			})
			if not noctalia.state.get("pc.panelOpen") then
				if type(noctalia.togglePanel) ~= "function" then
					clearPendingPick()
					noctalia.notifyError(t("error.pick_failed"), "panel API unavailable")
					return
				end
				local ok, toggled = pcall(noctalia.togglePanel, common.panelId())
				if not ok or toggled == false then
					clearPendingPick()
					noctalia.notifyError(t("error.pick_failed"), tostring(toggled or "togglePanel failed"))
					return
				end
			end
		end
	elseif op == "pick_cancel" then
		clearPendingPick()
	elseif op == "pair" then
		mutating(function(cb) gdbusDeviceMethod(dev, "requestPairing", cb) end)
	elseif op == "accept" then
		mutating(function(cb) gdbusDeviceMethod(dev, "acceptPairing", cb) end)
	elseif op == "reject" then
		mutating(function(cb) gdbusDeviceMethod(dev, "cancelPairing", cb) end)
	elseif op == "unpair" then
		mutating(function(cb) gdbusDeviceMethod(dev, "unpair", cb) end)
	elseif op == "browse" then
		local function tryOpen()
			gdbusSubMethodValue(dev, "sftp", "mountPoint", function(mp)
				if not mp or mp == "" then
					noctalia.notifyError(t("error.browse_failed"), "no mount point")
					return
				end
				local path = DAEMON_PATH .. "/devices/" .. dev .. "/sftp"
				local cmd2 = "gdbus call --session --dest " .. SVC
					.. " --object-path " .. shellQuote(path)
					.. " --method org.kde.kdeconnect.device.sftp.getDirectories"
				noctalia.runAsync(cmd2, function(res)
					local dirPath = mp
					if res and res.exitCode == 0 then
						local first = (res.stdout or ""):match("'([^']+)'")
						if first then dirPath = first end
					end
					noctalia.runAsync("xdg-open " .. shellQuote(dirPath))
					noctalia.notify(t("notify.opening_browser"), dirPath)
				end)
			end)
		end
		gdbusSubMethodValue(dev, "sftp", "isMounted", function(mounted)
			if mounted then
				tryOpen()
			else
				gdbusSubMethodValue(dev, "sftp", "mountAndWait", function(ok)
					if ok then
						tryOpen()
					else
						gdbusSubMethodValue(dev, "sftp", "getMountError", function(errMsg)
							noctalia.notifyError(t("error.browse_failed"),
								errMsg or "mount failed (sshfs installed?)")
						end)
					end
				end)
			end
		end)
	elseif op == "sms_send" then
		local args = "--send-sms " .. shellQuote(cmd.text or "")
			.. " --destination " .. shellQuote(cmd.destination or "")
			.. " -d " .. shellQuote(dev)
		if cmd.attachment and cmd.attachment ~= "" then
			local attUrl = shareArgToUrl(cmd.attachment)
			if not attUrl then
				noctalia.notifyError(t("error.cli_failed"), "Attachment path must be an absolute local path")
				return
			end
			args = args .. " --attachment " .. shellQuote(attUrl)
		end
		runCli(args, function(res)
			if res and res.exitCode == 0 then
				noctalia.notify(t("notify.sms_sent"), cmd.destination or "")
			end
		end)
	elseif op == "launch_sms_app" then
		gdbusSubMethod(dev, "sms", "launchApp", "", nil)
	elseif op == "media" then
		local action = cmd.action or "PlayPause"
		gdbusSubMethod(dev, "mprisremote", "sendAction",
			shellQuote(action), function()
				noctalia.runAsync("sleep 0.6", function() refreshDevices() end)
			end)
	elseif op == "media_seek" then
		local offset = tonumber(cmd.offset) or 0
		local path = DAEMON_PATH .. "/devices/" .. dev .. "/mprisremote"
		noctalia.runAsync(
			"gdbus call --session --dest " .. SVC
				.. " --object-path " .. shellQuote(path)
				.. " --method " .. shellQuote(PROPS_IFACE .. ".Set")
				.. " " .. MPRIS_IFACE .. " position "
				.. shellQuote("<int32 " .. tostring(offset) .. ">"),
			function()
				noctalia.runAsync("sleep 0.3", function() refreshDevices() end)
			end)
		-- -- scrcpy operations (source="adb" devices) --
		elseif op == "cast" then
			local adbId = cmd.device
			local params = cmd.params or persistence.loadParams(adbId)
			persistence.saveParams(adbId, params)
			local devRec = devices["adb:" .. adbId]
			noctalia.log("[phone-operate] cast: " .. tostring(adbId)
				.. " inList=" .. tostring(devRec ~= nil)
				.. " online=" .. tostring(devRec and devRec.isReachable))
			if not devRec or devRec.isReachable ~= true then
				-- Not in adb list or offline: stale snapshot, notify clearly
				noctalia.notifyError(t("error.cast_failed"),
					t("panel.cast_offline_hint") .. " (" .. tostring(adbId) .. ")")
				return
			end
			local ok = scrcpy.start({ id = adbId }, params)
			noctalia.log("[phone-operate] scrcpy.start returned: " .. tostring(ok))
			if ok == false then
				noctalia.notifyError(t("error.cast_failed"), "scrcpy launch failed")
				return
			end
			scrcpyRunning[adbId] = true
			publishRunning()
			if params.record then cleanupRecordings() end
			noctalia.notify(t("notify.started"):gsub("{name}", devRec.name or adbId))
		elseif op == "pair_and_cast" then
			-- Wireless casting: try direct connect first (paired devices work directly;
			-- pairing codes are single-use), and fall back to adb pair on failure.
			local ip = cmd.address or ""
			local port = tostring(cmd.port or "")
			local debugPort = tostring(cmd.debugPort or "")
			local code = tostring(cmd.code or "")
			local params = cmd.params or persistence.loadParams(ip .. ":5555")
			noctalia.log("[phone-operate] pair_and_cast: " .. tostring(ip) .. ":" .. tostring(port)
				.. " debugPort=" .. tostring(debugPort))
			if ip == "" then
				noctalia.log("[phone-operate] pair_and_cast: missing address")
				noctalia.notifyError(t("error.pair_failed"), "missing address")
				return
			end
			-- Candidate debug ports: user-provided -> 5555. Do not try the pairing port
			-- here because it is one-time and expires right after pairing.
			local candidates = { debugPort, "5555" }

			local function finishCast(serial)
				persistence.addHistory(serial, ip, "wifi")
				persistence.saveParams(serial, params)
				scrcpyRunning[serial] = true
				local ok = scrcpy.start({ id = serial }, params)
				noctalia.log("[phone-operate] scrcpy.start -> " .. tostring(ok))
				publishRunning()
				if params.record then cleanupRecordings() end
				refreshAdbDevices()
				noctalia.notify(t("notify.started"):gsub("{name}", ip))
			end

			local function tryConnect(candidatesLeft, onAllFail, offlineSeen)
				local tried = {}
				local function next()
					local target
					for _, c in ipairs(candidatesLeft) do
						if c and c ~= "" and not tried[c] then
							tried[c] = true
							target = c
							break
						end
					end
					if not target then
						if offlineSeen then
							-- Connected earlier but went offline: Wi-Fi issue, pairing will not help
							noctalia.notifyError(t("error.device_offline"), ip)
						else
							onAllFail()
						end
						return
					end
					local trySerial = ip .. ":" .. target
					adb.connectAsync(trySerial, function(connOk, connOut)
						noctalia.log("[phone-operate] adb connect -> " .. tostring(connOk)
							.. " (" .. tostring(trySerial) .. ")"
							.. (connOut and (" | " .. connOut:gsub("[\r\n]+", " ")) or ""))
						if connOk then
							-- connect may return "already connected" while the device is offline
							-- (common after sleep); verify actual state before casting
							adb.deviceStateAsync(trySerial, function(state)
								noctalia.log("[phone-operate] device state (" .. trySerial .. ") = "
									.. tostring(state))
								if state == "device" then
									finishCast(trySerial)
								elseif state == "offline" then
									-- Disconnect stale offline link before trying next port
									adb.disconnect(trySerial)
									next(true)
								else
									-- Missing or unauthorized: try next port
									next(false)
								end
							end)
							return
						end
						next(false)
					end)
				end
				next(false)
			end

			-- Step 1: try direct connect first
			tryConnect(candidates, function()
				-- All connect attempts failed: pair using the one-time pairing code
				if port == "" or code == "" then
					noctalia.notifyError(t("error.conn_failed"), t("error.conn_hint"))
					return
				end
				adb.pairAsync(ip .. ":" .. port, code, function(pairOk, pairOut)
					noctalia.log("[phone-operate] adb pair -> " .. tostring(pairOk)
						.. (pairOut and (" | " .. pairOut:gsub("[\r\n]+", " ")) or ""))
					if not pairOk then
						noctalia.notifyError(t("error.pair_failed"), pairOut or "")
						return
					end
					noctalia.notify(t("notify.pair_success"))
					-- Disconnect any leftover offline connection on the pairing port
					-- before connecting to the debug port
					adb.disconnect(ip .. ":" .. port)
					adb.disconnect(ip .. ":" .. debugPort)
					adb.disconnect(ip .. ":5555")
					-- Allow adb time to settle pairing state
					noctalia.runAsync("sleep 1", function()
						-- Retry connect after pairing (debug port + 5555 only)
						tryConnect(candidates, function()
							noctalia.notifyError(t("error.conn_failed"), t("error.conn_hint"))
						end)
					end)
				end)
			end)
		elseif op == "stop_cast" then
			scrcpy.stop(cmd.device)
			scrcpyRunning[cmd.device] = nil
			publishRunning()
			local d = devices["adb:" .. cmd.device]
			noctalia.notify(t("notify.stopped"):gsub("{name}", d and d.name or cmd.device))
		elseif op == "restart_params" then
			local adbId = cmd.device
			local wasRunning = scrcpyRunning[adbId] ~= nil
			if wasRunning then scrcpy.stop(adbId) end
			local params = cmd.params or persistence.loadParams(adbId)
			persistence.saveParams(adbId, params)
			if wasRunning then scrcpy.start({ id = adbId }, params) end
			publishRunning()
		elseif op == "stop_all_cast" then
			for adbId, _ in pairs(scrcpyRunning) do
				scrcpy.stop(adbId)
			end
			scrcpyRunning = {}
			publishRunning()
		elseif op == "adb_pair" then
		adb.pairAsync(cmd.address, cmd.code, function(ok)
			if ok then
				noctalia.notify(t("notify.pair_success"))
			end
		end)
	elseif op == "adb_connect" then
		adb.connectAsync(cmd.address, function(ok)
			if ok then
				persistence.addHistory(cmd.address, cmd.address, "wifi")
				refreshAdbDevices()
			end
		end)
	elseif op == "adb_disconnect" then
		adb.disconnect(cmd.device)
		scrcpyRunning[cmd.device] = nil
		publishRunning()
		refreshAdbDevices()
	elseif op == "usb_mode" then
		adb.usbMode(cmd.device)
	else
		noctalia.log("[phone-operate] unknown cmd op: " .. tostring(op))
	end
end

-- -- Poll interval merging (faster of KDE Connect and adb) -----------------
intervalMs = function()
	local secs = tonumber(noctalia.getConfig("state_update_interval")) or 30
	if secs <= 0 then return 3600000 end
	for _, d in pairs(devices) do
		if d.mediaisPlaying == true then return 1000 end
	end
	return secs * 1000
end

combinedIntervalMs = function()
	local poll = tonumber(noctalia.getConfig("poll_interval_ms")) or 3000
	local k = intervalMs()
	if k < poll then return k end
	return poll
end

-- -- Lifecycle ---------------------------------------------------------------
local reapCounter = 0

function update()
	local secs = tonumber(noctalia.getConfig("state_update_interval")) or 30
	noctalia.setUpdateInterval(combinedIntervalMs())
	if pendingPick and os.time() - pendingPick.started > 120 then
		clearPendingPick()
	end
	refreshAdbDevices()
	if secs <= 0 then
		-- KDE auto-refresh disabled; adb still polls
	else
		detectBackend()
		refreshDevices()
	end
	reapCounter = reapCounter + 1
	if reapCounter >= 5 then
		reapCounter = 0
		pruneRunning()
	end
end

function onConfigChanged()
	noctalia.setUpdateInterval(combinedIntervalMs())
	local lang = noctalia.getConfig("language") or "en"
	if lang ~= noctalia.state.get("pc.lang") then
		publishTranslations(lang)
	end
end

function onIpc(event, payload)
	if event == "refresh" then
		refreshDevices()
		refreshAdbDevices()
	elseif event == "cmd" and payload then
		local ok, cmd = pcall(noctalia.json.decode, payload)
		if ok and type(cmd) == "table" then
			handleCommand(cmd)
		else
			noctalia.log("[phone-operate] onIpc cmd: invalid json payload")
		end
	end
end

-- Top-level initialization (runs once on load)
detectBackend()
refreshDevices()
refreshAdbDevices()

-- Auto-connect historical wireless adb devices on startup (single attempt)
do
	local history = persistence.loadHistory()
	for _, entry in ipairs(history) do
		if entry.transport == "wifi" then
			adb.connectAsync(entry.id, function(ok)
				if ok then refreshAdbDevices() end
			end)
		end
	end
end

local lastCmdSeq = 0
noctalia.state.watch("pc.cmd", function(cmd)
	if type(cmd) ~= "table" then return end
	local seq = tonumber(cmd.seq) or 0
	if seq <= lastCmdSeq then return end
	lastCmdSeq = seq
	cmd.seq = nil
	handleCommand(cmd)
end)