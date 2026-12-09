-- panel.luau  —  merged UI: device card / media / SMS / toolbar / scrcpy cast
-- adb devices (id prefixed "adb:") show cast/stop, cast params, disconnect in right column.
-- Params read via lib/persistence, write via pc.cmd.
local persistence = require("./lib/persistence.luau")
local common = require("./lib/common.luau")
local t, sendCmd = common.t, common.sendCmd

local function tr(key, fb)
	local v = t(key); if not v or v == key then return fb or key end; return v
end

local smsDrafts, smsFavorites, mediaDragState, deviceNameEdits, favNameEdits = {}, persistence.loadFavorites(), {}, {}, {}
local isConnectMode, castPort, castDebugPort, castCode, connectAddr, smsDestRev = false, "", "", "", "", 0
local pickerState, pickerSessionSeq, lastHandledPickSeq = nil, 0, 0
local openFilePicker -- forward-declared

local function draftFor(id)
	id = id or "default"; if not smsDrafts[id] then smsDrafts[id] = { dest = "", msg = "" } end; return smsDrafts[id]
end

-- Per-device param cache — prevents disk reads from overwriting in-memory slider changes
local paramCache = {}
local function paramsFor(adbId)
	if not paramCache[adbId] then paramCache[adbId] = persistence.loadParams(adbId) end; return paramCache[adbId]
end

local PRESETS = {
	hd = { max_size = 1920, bit_rate = 16, max_fps = 60 },
	perf = { max_size = 1280, bit_rate = 8, max_fps = 60 },
	save = { max_size = 1024, bit_rate = 4, max_fps = 30 },
}

-- Derived from values (not separate state) to be immune to slider onChange echo
local function detectPreset(p)
	for k, v in pairs(PRESETS) do
		if p.max_size == v.max_size and p.bit_rate == v.bit_rate and p.max_fps == v.max_fps then return k end
	end
	return "custom"
end

-- Resolve adb cast target for a device
local function castTarget(d)
	if not d then return { adbId = "device", ip = nil, online = false, transport = "wifi" } end
	local all = noctalia.state.get("pc.devices") or {}
	local adbId = d.source == "adb" and d.adbId or d.adbId or (d.ipv4 and (d.ipv4 .. ":5555")) or (d.id and ("kde:" .. d.id)) or d.id or "device"
	local ad = all["adb:" .. adbId] or all[adbId]
	return { adbId = adbId, ip = ad and ad.ip or (d.source ~= "adb" and d.ipv4) or common.ipFromSerial(adbId),
		online = ad and ad.isReachable == true or false, transport = ad and ad.transport or "wifi" }
end

-- ── Helpers ─────────────────────────────────────────────────────────────────
local function fmtTime(ms)
	if type(ms) ~= "number" or ms <= 0 then return "0:00" end
	local s = math.floor(ms / 1000)
	return string.format("%d:%02d", math.floor(s / 60), s % 60)
end

local function truncate(s, limit)
	if not s or s == "" then return "" end
	local len = utf8.len(s)
	if not len then return (#s > limit) and (s:sub(1, limit) .. "…") or s end
	if len <= limit then return s end
	local cut = utf8.offset(s, limit + 1)
	return (cut and s:sub(1, cut - 1) or s) .. "…"
end

local function isDeviceConnected(d)
	return d and d.id ~= "default" and ((d.source == "adb" and d.isReachable == true) or (d.isPaired == true and d.isReachable == true)) or false
end
local function isDeviceOffline(d)
	return d and d.id ~= "default" and not isDeviceConnected(d) and d.source ~= "adb" and d.isPaired == true or false
end

local function currentPanelDevice()
	local devices = noctalia.state.get("pc.devices") or {}
	local order = noctalia.state.get("pc.order") or {}
	local visibleOrder = {}
	for _, id in ipairs(order) do
		local d = devices[id]
		if d and not common.adbCoveredByKde(d, devices) then table.insert(visibleOrder, id) end
	end
	local sel = noctalia.state.get("pc.selected")
	if not sel or not devices[sel] or common.adbCoveredByKde(devices[sel], devices) then sel = visibleOrder[1] end
	local d = (sel and devices[sel]) or { id = "default", name = "Device", source = "kde", isPaired = false, isReachable = false }
	return d, sel, visibleOrder, devices
end

local function resolveShareDeviceId(d, devices)
	if not d or d.id == "default" then return nil end
	if d.source ~= "adb" then return d.id end
	local all = devices or (noctalia.state.get("pc.devices") or {})
	for _, other in pairs(all) do
		if other.source ~= "adb" and other.adbId and other.adbId == d.adbId then
			return other.id
		end
	end
	return nil
end

local function deviceDisplayName(devId, devices)
	if not devId or devId == "" or devId == "default" then return "" end
	local all = devices or (noctalia.state.get("pc.devices") or {})
	local aliasMap = noctalia.state.get("pc.aliasMap") or {}
	local d = all[devId]
	return aliasMap[devId] or (d and d.name) or devId
end

-- Notify with the right error for offline / disconnected; returns true if NOT connected
local function notifyIfDisconnected(d)
	if isDeviceConnected(d) then return false end
	if isDeviceOffline(d) then
		noctalia.notifyError(tr("status.offline", "Offline"), tr("error.device_offline_hint", "Device is offline."))
	else
		noctalia.notifyError(tr("error.no_device", "No device connected"), tr("error.no_device_hint", "Connect a device first."))
	end
	return true
end

-- Themed input — avoids repeating 5 style props on every ui.input call
local function mkInput(p)
	p.controlSize = "sm"; p.paddingH = 4; p.fill = "surface/0.8"
	p.border = "outline_variant/0.3"; p.borderWidth = 1; p.radius = 8
	return ui.input(p)
end

-- Resolve drag-frozen slider value; clears stale drag state as side effect
local function frozenDragValue(stateMap, id, fallback)
	local st = id and stateMap[id] or nil
	if st and st.dragging then
		if (os.clock() - (st.at or 0)) < 2.0 then return st.position, true end
		stateMap[id] = nil
	end
	return fallback, false
end

-- ── Device sidebar ──────────────────────────────────────────────────────────
local function deviceSidebar(visibleOrder, devices, sel)
	local aliasMap = noctalia.state.get("pc.aliasMap") or {}
	local paired, available = {}, {}
	for _, id in ipairs(visibleOrder) do
		local d = devices[id]
		if d then
			local target = paired
			if d.source ~= "adb" and d.isPaired ~= true then target = available end
			table.insert(target, id)
		end
	end

	local items = {}
	for _, id in ipairs(paired) do
		local d = devices[id]
		local isSel = id == sel
		local name = aliasMap[id] or d.name or "Device"
		local reachable = (d.source == "adb" and d.isReachable == true)
			or (d.isPaired == true and d.isReachable == true)
		local status = reachable and tr("status.connected", "Connected")
			or (d.source == "adb" and tr("status.disconnected", "Disconnected")
			or tr("status.offline", "Offline"))
		local isAdb = d.source == "adb"
		local actionBtn = ui.button({ key = "unp-" .. id,
			glyph = isAdb and "plug-off" or "link-off",
			variant = "ghost", controlSize = "sm", glyphSize = 13,
			tooltip = tr(isAdb and "action.disconnect" or "action.unpair", isAdb and "Disconnect" or "Unpair"),
			onClick = function()
				if isAdb then sendCmd({ op = "adb_disconnect", device = d.adbId })
				else sendCmd({ op = "unpair", device = id }) end
			end })
		table.insert(items, ui.row({
			key = "dev-" .. id, gap = 6, paddingH = 8, paddingV = 6, radius = 8, align = "center",
			fill = isSel and "primary/0.12" or "surface/0.8", border = isSel and "primary/0.3" or nil, borderWidth = isSel and 1 or 0,
			onClick = function()
				noctalia.state.set("pc.selected", id)
				sendCmd({ op = "select", device = id })
			end,
		}, {
			ui.column({ gap = 1, flexGrow = 1, minWidth = 0 }, {
				ui.label({ text = name, fontSize = 13, fontWeight = isSel and "bold" or "normal", color = "on_surface", maxLines = 1 }),
				ui.label({ text = status, fontSize = 11, color = reachable and "primary" or "on_surface_variant" }),
			}),
			actionBtn,
		}))
	end

	if #available > 0 then
		table.insert(items, ui.label({ text = tr("panel.available", "AVAILABLE"), fontSize = 11,
			fontWeight = "bold", color = "on_surface_variant", paddingH = 4, paddingV = 4 }))
		for _, id in ipairs(available) do
			local d = devices[id]
			table.insert(items, ui.row({ key = "dev-" .. id, gap = 6, paddingH = 8, paddingV = 6, radius = 8, fill = "surface/0.3", align = "center" }, {
				ui.label({ text = d.name or "Device", fontSize = 13, color = "on_surface_variant", maxLines = 1, flexGrow = 1 }),
				ui.button({ key = "pair-" .. id, glyph = "link", variant = "ghost", controlSize = "sm", glyphSize = 13,
					tooltip = tr("action.pair", "Pair"), onClick = function() sendCmd({ op = "pair", device = id }) end }),
			}))
		end
	end

	local kids = {
		ui.row({ align = "center", justify = "space_between", paddingH = 5, paddingV = 0 }, {
			ui.label({ text = tr("panel.devices", "DEVICES"), fontSize = 14, fontWeight = "bold", color = "on_surface" }),
			ui.button({ glyph = "refresh", variant = "ghost", controlSize = "sm",
				tooltip = tr("action.refresh", "Refresh"),
				onClick = function() sendCmd({ op = "refresh" }) end }),
		}),
	}
	if #items > 0 then
		table.insert(kids, ui.scroll({ key = "dev-scroll", flexGrow = 1, gap = 4 }, items))
	else
		table.insert(kids, ui.column({ flexGrow = 1, align = "center", justify = "center" }, {
			ui.label({ text = tr("panel.empty", "No devices found. Pair a device in KDE Connect."),
				fontSize = 12, color = "on_surface_variant", textAlign = "center" }),
		}))
	end
	return ui.column({ key = "sidebar", gap = 6, flexGrow = 1,
		fill = "surface_container/0.8", radius = 12, padding = 6 }, kids)
end

-- ── Tools card ──────────────────────────────────────────────────────────────
local function toolsCard(d)
	local defs = {
		{ "t-ring", "bell-ringing", "action.ring", "Ring", "ring" },
		{ "t-ping", "message", "action.ping", "Ping", "ping" },
		{ "t-browse", "folder", "action.browse", "Browse", "browse" },
		{ "t-share", "share", "action.share", "Share", "pick_share" },
	}
	if noctalia.getConfig("enable_clipboard_action") then table.insert(defs, 3, { "t-clip", "clipboard", "action.clipboard", "Clipboard", "clipboard" }) end
	local btns = {}
	for _, def in ipairs(defs) do
		table.insert(btns, ui.button({
			key = def[1], glyph = def[2], variant = "ghost", controlSize = "sm", glyphSize = 18, width = 36, height = 36,
			tooltip = tr(def[3], def[4]),
			onClick = function()
				if not notifyIfDisconnected(d) then
					if def[5] == "pick_share" then
						local targetId = resolveShareDeviceId(d)
						if not targetId then
							noctalia.notifyError(tr("error.share_failed", "Failed to share"),
								"Pair this device in KDE Connect to share files.")
							return
						end
						openFilePicker("share", targetId)
					else
						sendCmd({ op = def[5], device = d.id })
					end
				end
			end,
		}))
	end
	return ui.row({ key = "tools-card", gap = 2, paddingH = 5, paddingV = 5, radius = 12, fill = "surface_container/0.8", align = "center", justify = "space_between" }, btns)
end

-- ── Dashboard card ──────────────────────────────────────────────────────────
local function dashboardCard(d)
	local connected, offline = isDeviceConnected(d), isDeviceOffline(d)
	local isKde = d.source ~= "adb"
	local devId = isKde and (d.id or "device") or (d.adbId and ("adb:" .. d.adbId) or (d.id or "device"))
	local aliasMap = noctalia.state.get("pc.aliasMap") or {}
	local name = aliasMap[devId] or d.name or "Device"
	local imgMap = noctalia.state.get("pc.imageMap") or {}
	local imgPath = isKde and imgMap[d.id] or nil
	if imgPath and imgPath ~= "" and not noctalia.fileExists(imgPath) then imgPath = nil end
	local glyph = isKde and common.deviceGlyph(d) or (d.transport == "wifi" and "wifi" or "usb")

	local function pickImage()
		if connected and isKde then openFilePicker("image", d.id) end
	end
	local function commitName(v)
		local n = (v or ""):gsub("^%s+", ""):gsub("%s+$", "")
		deviceNameEdits[devId] = nil
		if connected and isKde then sendCmd({ op = "set_alias", device = d.id, alias = n }) end
		render()
	end

	-- Profile picture
	local pfp
	if connected and imgPath then
		pfp = ui.image({ path = imgPath, width = 54, height = 54, radius = 10, fit = "cover", onClick = pickImage })
	elseif connected then
		pfp = ui.column({ width = 54, height = 54, radius = 10, fill = "primary/0.15",
			align = "center", justify = "center", onClick = pickImage },
			{ ui.glyph({ name = glyph, size = 30, color = "primary" }) })
	elseif offline and imgPath then
		pfp = ui.image({ path = imgPath, width = 54, height = 54, radius = 10, fit = "cover", opacity = 0.45 })
	else -- offline without image, or fully disconnected
		pfp = ui.column({ width = 54, height = 54, radius = 10, fill = "surface/0.8",
			border = "outline_variant/0.2", borderWidth = 1, align = "center", justify = "center" },
			{ ui.glyph({ name = offline and glyph or "device-mobile-off",
				size = offline and 30 or 26, color = "on_surface_variant" }) })
	end

	-- Device name
	local nameEl
	if connected and deviceNameEdits[devId] then
		nameEl = mkInput({ key = "name-edit", value = name, placeholder = name, width = 120, onSubmit = commitName })
	elseif connected then
		nameEl = ui.row({ gap = 4, align = "center", flexGrow = 1, minWidth = 0,
			onClick = function() deviceNameEdits[devId] = true; render() end }, {
			ui.label({ text = name, fontSize = 14, fontWeight = "bold", color = "on_surface", maxLines = 1 }),
			ui.glyph({ name = "pencil", size = 11, color = "on_surface_variant" }),
		})
	else
		nameEl = ui.label({ text = offline and name or tr("status.disconnected", "Disconnected"),
			fontSize = 14, fontWeight = "bold", flexGrow = 1, maxLines = 1,
			color = offline and "on_surface" or "on_surface_variant" })
	end

	-- Battery (connected KDE only)
	local battEl = nil
	if connected and isKde then
		local charge, hasCharge = d.batteryCharge, type(d.batteryCharge) == "number" and d.batteryCharge >= 0
		local charging = d.batteryCharging == true
		local cc = hasCharge and charge <= 20 and "error" or "on_surface"
		battEl = ui.row({ gap = 3, align = "center" }, {
			ui.glyph({ name = common.batteryGlyph(charge, charging), size = 16, color = cc }),
			ui.label({ text = hasCharge and (tostring(charge) .. "%") or "--", fontSize = 13, fontWeight = "medium", color = cc }),
		})
	end

	-- Status row
	local statusRow = nil
	if connected then
		local wg, ipText
		if isKde then
			local s = d.networkStrength
			local tiers = { "wifi-0", "wifi-1", "wifi-2", "wifi-3", "wifi" }
			wg = (type(s) == "number" and s >= 0) and tiers[math.min(5, s > 4 and math.floor(s/20)+1 or s+1)] or "wifi"
			ipText = d.ipv4 or "--"
			if d.ipv6 then ipText = ipText .. " | " .. d.ipv6 end
		else
			wg = d.transport == "usb" and "usb" or "wifi"; ipText = d.adbId or "--"
		end
		statusRow = ui.row({ gap = 4, align = "center" }, {
			ui.glyph({ name = wg, size = 15, color = "primary" }),
			ui.label({ text = ipText, fontSize = 12, color = "on_surface_variant", maxLines = 1 }),
		})
	elseif offline then
		statusRow = ui.row({ gap = 4, align = "center" }, {
			ui.glyph({ name = "wifi-off", size = 15, color = "on_surface_variant" }),
			ui.label({ text = tr("status.offline", "Offline"), fontSize = 12, color = "on_surface_variant", maxLines = 1 }),
		})
	end

	local infoKids = { ui.row({ gap = 4, align = "center", justify = "space_between" }, { nameEl, battEl }) }
	if statusRow then table.insert(infoKids, statusRow) end

	return ui.column({ key = "dashboard", gap = 4, paddingV = 6, paddingH = 10, radius = 12,
		fill = "surface_container/0.8" }, {
		ui.row({ gap = 6, align = "center" }, {
			pfp, ui.column({ gap = 2, flexGrow = 1, minWidth = 0, justify = "center" }, infoKids),
		}),
	})
end

-- ── Cast & connect card ─────────────────────────────────────────────────────
local function castCard(d)
	local target = castTarget(d)
	if not target then return nil end
	local adbId, params = target.adbId, paramsFor(target.adbId)
	local casting = (noctalia.state.get("pc.running") or {})[adbId] == true

	local function commit(saveCust)
		persistence.saveParams(adbId, params)
		if saveCust then persistence.saveCustom(adbId, params) end
		sendCmd({ op = "restart_params", device = adbId, params = params })
	end
	local function startCast()
		if target.online then sendCmd({ op = "cast", device = adbId, params = params }); return end
		if target.ip then
			local dbg = castDebugPort ~= "" and castDebugPort
				or (connectAddr ~= "" and (connectAddr:match(":(%d+)$") or connectAddr)) or "5555"
			if castPort ~= "" and castCode ~= "" then
				local port = castPort:match(":(%d+)$") or castPort
				local ip = castPort:match("^(%d+%.%d+%.%d+%.%d+)") or target.ip
				sendCmd({ op = "pair_and_cast", address = ip, port = port,
					debugPort = dbg, code = castCode, params = params })
			else
				sendCmd({ op = "pair_and_cast", address = target.ip, port = "",
					debugPort = dbg, code = "", params = params })
			end
			return
		end
		noctalia.notifyError(tr("error.cast_failed", "Cast failed"),
			tr("panel.cast_offline_hint", "Device is not reachable by adb. Check the USB cable / wireless debugging, then retry."))
	end

	local cur = detectPreset(params)
	local children = {}

	-- Preset buttons
	local function presetBtn(key, label, p)
		return ui.button({ key = "pre-" .. key, text = label,
			variant = cur == key and "secondary" or "ghost", controlSize = "sm",
			onClick = function()
				if key == "custom" then
					local c = persistence.loadCustom(adbId)
					if c then for k, v in pairs(c) do params[k] = v end; commit(false) end
				else
					for k, v in pairs(p) do params[k] = v end; commit(false)
				end
				render()
			end })
	end

	local modeLabel = isConnectMode and tr("action.connect", "Connect") or tr("action.pair", "Pair")
	table.insert(children, ui.row({ align = "center", justify = "space_between", paddingV = 1 }, {
		ui.row({ gap = 6, align = "center" }, {
			ui.toggle({ key = "pair-mode-toggle", checked = isConnectMode, tooltip = modeLabel,
				onChange = function(v) isConnectMode = (v == true or v == "true"); render() end }),
			ui.label({ text = modeLabel, fontSize = 12, fontWeight = "medium", color = "on_surface" }),
		}),
		ui.row({ gap = 2, padding = 2, radius = 8, fill = "surface/0.8", align = "center" }, {
			presetBtn("hd", tr("panel.preset_hd", "HD"), PRESETS.hd),
			presetBtn("perf", tr("panel.preset_perf", "Bal"), PRESETS.perf),
			presetBtn("save", tr("panel.preset_save", "Save"), PRESETS.save),
			presetBtn("custom", tr("panel.preset_custom", "Cust"), nil),
		}),
	}))

	-- Connection / pairing controls
	if target.online then
		table.insert(children, ui.row({ gap = 6, align = "center", padding = 5, radius = 8, fill = "surface/0.8" }, {
			ui.glyph({ name = target.transport == "usb" and "usb" or "wifi", size = 14, color = "primary" }),
			ui.label({ text = string.format("%s (%s)", target.ip or adbId, tr("status.connected", "Connected")),
				fontSize = 11, color = "on_surface", flexGrow = 1 }),
			ui.button({ glyph = "plug-off", tooltip = tr("action.disconnect", "Disconnect"), variant = "ghost",
				controlSize = "sm", glyphSize = 15, width = 36, height = 32,
				onClick = function() sendCmd({ op = "adb_disconnect", device = adbId }) end }),
		}))
	elseif isConnectMode then
		local ph = (target.ip and (target.ip .. ":debugport")) or "ip:debugport"
		local function doConnect()
			local trimmed = (connectAddr or ""):gsub("^%s+", ""):gsub("%s+$", "")
			local full = trimmed:find(":") and trimmed or nil
			if not full then
				local ip = target.ip or common.ipFromSerial(adbId)
				if ip then full = ip .. ":" .. (trimmed ~= "" and trimmed or "5555") end
			end
			if full then sendCmd({ op = "adb_connect", address = full })
			else noctalia.notifyError(tr("error.conn_failed", "Wireless connection failed"),
				tr("error.conn_hint", "Could not connect to the debug port.")) end
		end
		table.insert(children, ui.row({ gap = 4, align = "center" }, {
			mkInput({ key = "connect-addr-input", placeholder = ph, value = connectAddr,
				fontSize = 12, flexGrow = 1, tooltip = tr("action.connect", "Connect") .. " (ip:debugport)",
				onChange = function(v) connectAddr = v end, onSubmit = doConnect }),
			ui.button({ key = "conn-btn", glyph = "plug", tooltip = tr("action.connect", "Connect"),
				variant = "primary", controlSize = "sm", glyphSize = 16, width = 36, height = 32,
				onClick = doConnect }),
		}))
	else
		local function doPair()
			local full = castPort:find(":") and castPort or ((target.ip or "") .. ":" .. castPort)
			if full ~= "" and castCode ~= "" then
				sendCmd({ op = "adb_pair", address = full, code = castCode })
				isConnectMode = true
				if castDebugPort ~= "" then
					local ip = castPort:match("^(%d+%.%d+%.%d+%.%d+)") or target.ip or common.ipFromSerial(adbId)
					if ip then
						sendCmd({ op = "adb_connect",
							address = castDebugPort:find(":") and castDebugPort or (ip .. ":" .. castDebugPort) })
					end
				end
				render()
			else
				noctalia.notifyError(tr("error.pair_failed", "Pairing failed"),
					tr("panel.pair_missing", "Enter both the pairing port and code first."))
			end
		end
		table.insert(children, ui.row({ gap = 4, align = "center" }, {
			mkInput({ key = "pair-port-input", placeholder = tr("panel.pair_port_placeholder", "Pair port"),
				value = castPort, fontSize = 12, flexGrow = 1,
				tooltip = tr("panel.pair_port_placeholder", "Pair port") .. " (5 digits)",
				onChange = function(v) castPort = v end, onSubmit = doPair }),
			mkInput({ key = "pair-debug-input", placeholder = tr("panel.debug_port_placeholder", "Debug port"),
				value = castDebugPort, fontSize = 12, width = 120,
				tooltip = tr("panel.debug_port_placeholder", "Debug port") .. " (5 digits)",
				onChange = function(v) castDebugPort = v end, onSubmit = doPair }),
			mkInput({ key = "pair-code-input", placeholder = "PIN", value = castCode,
				fontSize = 12, width = 80,
				tooltip = tr("panel.pair_code_placeholder", "Pairing code (6 digits)"),
				onChange = function(v) castCode = v end, onSubmit = doPair }),
			ui.button({ key = "pair-btn", glyph = "link", tooltip = tr("action.pair", "Pair"),
				variant = "primary", controlSize = "sm", glyphSize = 16, width = 36, height = 32,
				onClick = doPair }),
		}))
	end

	-- Slider rows: RES / BIT / FPS
	local rows = {}
	for _, s in ipairs({
		{ tr("panel.max_size","RES"), "s-res", "max_size", 256, 3840, 64, 1920, "p" },
		{ tr("panel.bit_rate","BIT"), "s-br",  "bit_rate", 1,   30,   1,  8,    "M" },
		{ tr("panel.max_fps","FPS"),  "s-fps", "max_fps",  1,   240,  1,  60,   "fps" },
	}) do
		local val = params[s[3]] or s[7]
		table.insert(rows, ui.row({ key = "row-" .. s[3], gap = 6, align = "center" }, {
			ui.label({ text = s[1], fontSize = 12, fontWeight = "bold", color = "on_surface_variant", width = 32 }),
			ui.slider({ key = s[2], min = s[4], max = s[5], step = s[6], value = val, controlSize = "sm", flexGrow = 1,
				onChange = function(v) params[s[3]] = tonumber(v); render() end, onDragEnd = function() commit(true); render() end }),
			ui.label({ text = tostring(val) .. s[8], fontSize = 11, textAlign = "end", color = "on_surface", width = 44 }),
		}))
	end

	table.insert(children, ui.row({ gap = 8, align = "center" }, {
		ui.column({ gap = 6, flexGrow = 1, minWidth = 0 }, rows),
		ui.column({ gap = 6, width = 105 }, {
			ui.button({ key = "rec-tog", glyph = "circle", text = tr("panel.record", "Record"),
				variant = params.record and "secondary" or "ghost", controlSize = "sm", width = 105, selected = params.record == true,
				tooltip = tr("panel.record_desc", "Record the mirror to a file"),
				onClick = function() params.record = not params.record; commit(true); render() end }),
			ui.button({ key = "scr-off", glyph = "device-mobile-off", text = tr("panel.turn_screen_off", "Screen Off"),
				variant = params.turn_screen_off and "secondary" or "ghost", controlSize = "sm", width = 105, selected = params.turn_screen_off == true,
				tooltip = tr("panel.turn_screen_off_desc", "Phone screen off while mirroring"),
				onClick = function() params.turn_screen_off = not params.turn_screen_off; commit(true); render() end }),
			ui.button({ key = "cast-btn", text = casting and tr("action.stop", "Stop") or tr("action.cast", "Cast"),
				glyph = casting and "player-stop" or "player-play", variant = casting and "destructive" or "primary", controlSize = "sm", width = 105,
				tooltip = casting and tr("action.stop", "Stop") or tr("action.cast", "Cast"),
				onClick = function() if casting then sendCmd({ op = "stop_cast", device = adbId }) else startCast() end end }),
		}),
	}))

	return ui.column({ key = "cast-card", gap = 6, padding = 8, radius = 12,
		fill = "surface_container/0.8" }, children)
end

-- ── Messages card ───────────────────────────────────────────────────────────
local function messagesCard(d)
	local draft = draftFor(d.id)
	local query = (draft.dest or ""):lower():gsub("^%s+", ""):gsub("%s+$", "")
	local isFav = false
	for _, f in ipairs(smsFavorites) do
		if f.number == draft.dest or (f.name ~= "" and f.name:lower() == query) then isFav = true; break end
	end

	local favItems = {}
	for _, fav in ipairs(smsFavorites) do
		local nMatch = fav.name ~= "" and fav.name:lower():find(query, 1, true) ~= nil
		local numMatch = fav.number:lower():find(query, 1, true) ~= nil
		if query == "" or nMatch or numMatch then
			local num = fav.number
			local sel = function() draftFor(d.id).dest = num; smsDestRev = smsDestRev + 1; render() end
			if favNameEdits[num] then
				local curName = fav.name
				local function commit(v)
					local val = (type(v) == "string" and v ~= "") and v or curName
					fav.name = (val or ""):gsub("^%s+", ""):gsub("%s+$", "")
					favNameEdits[num] = nil; persistence.saveFavorites(smsFavorites); render()
				end
				table.insert(favItems, ui.row({ key = "fav-edit-" .. num, gap = 4, paddingH = 6, paddingV = 2, radius = 6, fill = "surface", align = "center" }, {
					mkInput({ key = "fav-name-in-" .. num, value = curName, placeholder = tr("panel.contact_name", "Contact name"), flexGrow = 1, focus = true, onChange = function(v) curName = v end, onSubmit = commit }),
					ui.button({ glyph = "check", variant = "ghost", controlSize = "sm", glyphSize = 12, onClick = commit }),
					ui.button({ glyph = "x", variant = "ghost", controlSize = "sm", glyphSize = 10, onClick = function() favNameEdits[num] = nil; render() end }),
				}))
			else
				-- Name may be empty: build a dense child list with no nil holes (Noctalia indexes children sequentially)
				local nameKids = {}
				if fav.name ~= "" then
					table.insert(nameKids, ui.label({ text = fav.name, fontSize = 11, fontWeight = "bold", color = "on_surface", maxLines = 1 }))
				end
				table.insert(nameKids, ui.label({ text = num, fontSize = fav.name ~= "" and 10 or 11, color = fav.name ~= "" and "on_surface_variant" or "on_surface", maxLines = 1 }))
				table.insert(favItems, ui.row({ key = "fav-" .. num, gap = 6, paddingH = 6, paddingV = 3, radius = 6, fill = "surface", align = "center", onClick = sel }, {
					ui.glyph({ name = "star-filled", size = 11, color = "primary" }),
					ui.column({ gap = 0, flexGrow = 1, minWidth = 0, onClick = sel }, nameKids),
					ui.button({ key = "fav-ren-" .. num, glyph = "pencil", variant = "ghost", controlSize = "sm", glyphSize = 10, tooltip = tr("panel.edit_name", "Edit contact name"), onClick = function() favNameEdits[num] = true; render() end }),
					ui.button({ key = "fav-rm-" .. num, glyph = "x", variant = "ghost", controlSize = "sm", glyphSize = 10, onClick = function()
						for i, f in ipairs(smsFavorites) do if f.number == num then table.remove(smsFavorites, i); break end end
						persistence.saveFavorites(smsFavorites); render()
					end }),
				}))
			end
		end
	end

	local function doSend()
		if notifyIfDisconnected(d) then return end
		local df = draftFor(d.id)
		if df.dest ~= "" and df.msg ~= "" then
			local destNum = df.dest
			for _, f in ipairs(smsFavorites) do
				if f.name ~= "" and f.name:lower() == df.dest:lower() then destNum = f.number; break end
			end
			sendCmd({ op = "sms_send", device = d.id, destination = destNum, text = df.msg })
			df.msg = ""; render()
		end
	end

	-- Omit clear button when dest is empty to avoid nil holes (Noctalia indexes children sequentially)
	local destKids = {
		mkInput({ key = "sms-dest-" .. d.id .. "-" .. tostring(smsDestRev), placeholder = tr("panel.phone_placeholder", "1234567890"),
			tooltip = tr("panel.sms_dest", "Phone number"), value = draft.dest, flexGrow = 1, onChange = function(v) draftFor(d.id).dest = v; render() end,
			onSubmit = function(v)
				local q = (v or draft.dest or ""):lower():gsub("^%s+", ""):gsub("%s+$", "")
				for _, f in ipairs(smsFavorites) do
					if q ~= "" and f.name ~= "" and (f.name:lower() == q or f.name:lower():find(q, 1, true)) then
						draftFor(d.id).dest = f.number; smsDestRev = smsDestRev + 1; render(); return
					end
				end
			end }),
	}
	if draft.dest ~= "" then
		table.insert(destKids, ui.button({ key = "sms-clear", glyph = "x", variant = "ghost", controlSize = "sm", glyphSize = 12,
			tooltip = tr("panel.clear", "Clear"), onClick = function() draftFor(d.id).dest = ""; smsDestRev = smsDestRev + 1; render() end }))
	end
	table.insert(destKids, ui.button({ key = "fav-btn", glyph = isFav and "star-filled" or "star", variant = isFav and "secondary" or "ghost", controlSize = "sm", glyphSize = 14,
		tooltip = tr("panel.fav_add_tooltip", "Favorite this number"), onClick = function()
			local dest = draft.dest:gsub("^%s+", ""):gsub("%s+$", "")
			if dest == "" then return end
			for i, f in ipairs(smsFavorites) do
				if f.number == dest or (f.name ~= "" and f.name:lower() == dest:lower()) then
					table.remove(smsFavorites, i); persistence.saveFavorites(smsFavorites); render(); return
				end
			end
			table.insert(smsFavorites, { number = dest, name = "" })
			favNameEdits[dest] = true; persistence.saveFavorites(smsFavorites); render()
		end }))

	return ui.column({ key = "msgs", gap = 4, padding = 8, radius = 12, fill = "surface_container/0.8", flexGrow = 1 }, {
		ui.row({ gap = 4, align = "center" }, destKids),
		ui.scroll({ key = "fav-scroll", flexGrow = 1, gap = 2 }, #favItems > 0 and favItems or {
			ui.row({ align = "center", justify = "center", paddingV = 16, flexGrow = 1 }, {
				ui.label({ text = query ~= "" and tr("panel.no_matches", "No matching contacts") or tr("panel.fav_empty", "No favorite numbers yet"),
					fontSize = 11, color = "on_surface_variant", textAlign = "center" }),
			}),
		}),
		ui.row({ gap = 4, align = "center" }, {
			mkInput({ key = "sms-msg-" .. d.id, placeholder = tr("panel.sms_msg", "Message"), tooltip = tr("panel.sms_msg", "Message"),
				value = draft.msg, flexGrow = 1, onChange = function(v) draftFor(d.id).msg = v end, onSubmit = doSend }),
			ui.button({ key = "sms-send", glyph = "send", variant = "primary", controlSize = "sm", tooltip = tr("panel.sms_send", "Send"), onClick = doSend }),
		}),
	})
end

-- ── Media playback bar ──────────────────────────────────────────────────────
local function mediaBar(d)
	local connected = isDeviceConnected(d)
	local title = connected and d.mediatitle or nil
	local artist = connected and (d.mediaartist or "") or ""
	local playing = connected and (d.mediaisPlaying == true) or false
	local length = connected and (tonumber(d.medialength) or 0) or 0
	local position = connected and (tonumber(d.mediaposition) or 0) or 0
	local canSeek = connected and (d.mediacanSeek == true) or false
	local artUrl = connected and d.mediaArtPath or nil
	if artUrl and artUrl ~= "" and not noctalia.fileExists(artUrl) then artUrl = nil end

	if not connected or not title or title == "" then
		return ui.row({ key = "media-bar", gap = 6, paddingV = 6, paddingH = 6, radius = 12,
			fill = "surface_container/0.8", align = "center" }, {
			ui.glyph({ name = "music-off", size = 18, color = "on_surface_variant" }),
			ui.label({ text = tr("panel.no_media", "No media playing"), fontSize = 12,
				color = "on_surface_variant", flexGrow = 1 }),
		})
	end

	-- Transport buttons
	local function mediaBtn(action) sendCmd({ op = "media", device = d.id, action = action }); sendCmd({ op = "refresh" }) end
	local transport = ui.row({ gap = 2, align = "center" }, {
		ui.button({ glyph = "player-skip-back", variant = "ghost", controlSize = "sm", tooltip = tr("media.previous", "Previous"), onClick = function() mediaBtn("Previous") end }),
		ui.button({ glyph = playing and "player-pause" or "player-play", variant = "primary", controlSize = "sm",
			tooltip = tr(playing and "media.pause" or "media.play", playing and "Pause" or "Play"),
			onClick = function() d.mediaisPlaying = not playing; noctalia.setUpdateInterval(d.mediaisPlaying and 500 or 3000); render(); mediaBtn("PlayPause") end }),
		ui.button({ glyph = "player-skip-forward", variant = "ghost", controlSize = "sm", tooltip = tr("media.next", "Next"), onClick = function() mediaBtn("Next") end }),
	})

	-- Seek bar
	local seekEl = nil
	if canSeek and length > 0 then
		local sv = frozenDragValue(mediaDragState, d.id, position)
		seekEl = ui.row({ gap = 4, align = "center", flexGrow = 1, minWidth = 0 }, {
			ui.label({ text = fmtTime(sv), fontSize = 9, color = "on_surface_variant", width = 30, textAlign = "end" }),
			ui.slider({ key = "seek", min = 0, max = length, step = 1000,
				value = sv, controlSize = "sm", flexGrow = 1,
				onChange = function(v)
					mediaDragState[d.id] = { dragging = true, position = tonumber(v) or position, at = os.clock() }
				end,
				onDragEnd = function()
					local s = mediaDragState[d.id]; local tgt = (s and s.position) or position
					mediaDragState[d.id] = nil
					sendCmd({ op = "media_seek", device = d.id, offset = tostring(tgt) })
				end }),
			ui.label({ text = fmtTime(length), fontSize = 9, color = "on_surface_variant", width = 30 }),
		})
	end

	local dispTitle = truncate(title, 40)
	local dispArtist = artist ~= "" and truncate(artist, 20) or ""

	local kids = {}
	if artUrl then table.insert(kids, ui.image({ path = artUrl, width = 60, height = 60, radius = 8, fit = "cover" })) end
	table.insert(kids, ui.column({ gap = 5, flexGrow = 1, minWidth = 0 }, {
		ui.row({ gap = 6, align = "center", minWidth = 0 }, {
			ui.label({ text = dispTitle, fontSize = 14, fontWeight = "bold", color = "on_surface", maxLines = 1 }),
			dispArtist ~= "" and ui.label({ text = " • " .. dispArtist, fontSize = 12, color = "on_surface_variant", maxLines = 1 }) or nil,
		}),
		ui.row({ gap = 8, align = "center" }, { transport, seekEl }),
	}))
	return ui.row({ key = "media-bar", gap = 15, paddingV = 8, paddingH = 8, radius = 12,
		fill = "surface_container/0.8", align = "center" }, kids)
end

-- ── Native file picker ──────────────────────────────────────────────────────
local RECENTS_VIEW = "__recents__"
local PICKER_BATCH_SIZE = 60
local PICKER_AUTO_LIMIT = 400
local PICKER_LOAD_STEP = 400
local PICKER_UI_CHUNK = 100
local PICKER_RECENTS_STAT = 80
local PICKER_RECENTS_LIMIT = 40
local PICKER_TILE_W = 152
local PICKER_THUMB_W = 142
local PICKER_THUMB_H = 88
local THUMB_GEN_W = 192
local THUMB_GEN_H = 128
local THUMB_MAX_JOBS = 3
local DIRECT_IMAGE_MAX_BYTES = 1048576

local IMAGE_EXTS = { png = true, jpg = true, jpeg = true, webp = true, gif = true, bmp = true, svg = true, avif = true }
local RASTER_EXTS = { png = true, jpg = true, jpeg = true, webp = true, gif = true, bmp = true }
local VIDEO_EXTS = { mp4 = true, mkv = true, webm = true, mov = true, avi = true, m4v = true }
local AUDIO_EXTS = { mp3 = true, flac = true, ogg = true, opus = true, wav = true, m4a = true, aac = true }
local DOC_EXTS = { pdf = true, txt = true, md = true, doc = true, docx = true, csv = true, json = true, log = true }
local ARCHIVE_EXTS = { zip = true, tar = true, gz = true, xz = true, bz2 = true, zst = true, ["7z"] = true, rar = true }

local function fileExt(name)
	local ext = type(name) == "string" and name:match("%.([^./]+)$") or nil
	return ext and ext:lower() or ""
end

local function isImageName(name) return IMAGE_EXTS[fileExt(name)] == true end
local function isVideoName(name) return VIDEO_EXTS[fileExt(name)] == true end

local function fileGlyph(name)
	local ext = fileExt(name)
	if IMAGE_EXTS[ext] then return "photo" end
	if VIDEO_EXTS[ext] then return "video" end
	if AUDIO_EXTS[ext] then return "music" end
	if ARCHIVE_EXTS[ext] then return "file-zip" end
	if DOC_EXTS[ext] then return "file-text" end
	return "file"
end

-- ── Async thumbnail cache & worker queue ────────────────────────────────────
local thumbCache, thumbPending, thumbFailed, thumbQueue = {}, {}, {}, {}
local thumbActive, thumbDirReady = 0, false
local thumbToolChecked, imageThumbTool, hasFfmpeg = false, nil, false

local function detectThumbTools()
	if thumbToolChecked then return imageThumbTool, hasFfmpeg end
	thumbToolChecked = true
	if type(noctalia.commandExists) ~= "function" then return nil, false end
	for _, cmd in ipairs({ "magick", "convert", "vipsthumbnail", "ffmpeg" }) do
		if noctalia.commandExists(cmd) then
			if not imageThumbTool then imageThumbTool = cmd end
			if cmd == "ffmpeg" then hasFfmpeg = true end
		end
	end
	return imageThumbTool, hasFfmpeg
end

local function thumbDirPath()
	local d = type(noctalia.pluginDataDir) == "function" and noctalia.pluginDataDir() or nil
	if type(d) ~= "string" or d == "" then return nil end
	return d .. "/thumbs"
end

local function thumbHash(s)
	local h = 5381
	for i = 1, #s do
		h = (h * 33 + s:byte(i)) % 4294967296
	end
	return string.format("%08x", h)
end

local function thumbCacheKey(entry)
	return entry.path .. ":" .. tostring(entry.mtime or 0) .. ":" .. tostring(entry.size or 0)
end

local function thumbDestFor(key)
	local dir = thumbDirPath()
	if not dir then return nil end
	return dir .. "/" .. thumbHash(key) .. ".jpg"
end

local function buildThumbArgv(entry, dest)
	local imgTool, ffmpegOk = detectThumbTools()
	if isVideoName(entry.name) then
		if not ffmpegOk then return nil end
		return {
			"ffmpeg", "-y", "-loglevel", "error", "-i", entry.path,
			"-vf", string.format("scale=%d:%d:force_original_aspect_ratio=increase,crop=%d:%d",
				THUMB_GEN_W, THUMB_GEN_H, THUMB_GEN_W, THUMB_GEN_H),
			"-frames:v", "1", dest,
		}
	end
	if not isImageName(entry.name) or not imgTool then return nil end
	local size = string.format("%dx%d", THUMB_GEN_W, THUMB_GEN_H)
	if imgTool == "magick" or imgTool == "convert" then
		local srcArg = (fileExt(entry.name) == "gif") and (entry.path .. "[0]") or entry.path
		return {
			imgTool, srcArg, "-auto-orient", "-thumbnail", size .. "^",
			"-gravity", "center", "-extent", size, "-quality", "82", dest,
		}
	elseif imgTool == "vipsthumbnail" then
		return { "vipsthumbnail", entry.path, "-s", size, "-o", dest }
	elseif imgTool == "ffmpeg" then
		return {
			"ffmpeg", "-y", "-loglevel", "error", "-i", entry.path,
			"-vf", string.format("scale=%d:%d:force_original_aspect_ratio=increase,crop=%d:%d",
				THUMB_GEN_W, THUMB_GEN_H, THUMB_GEN_W, THUMB_GEN_H),
			"-frames:v", "1", dest,
		}
	end
	return nil
end

local function pumpThumbs()
	if type(noctalia.runAsync) ~= "function" then return end
	while thumbActive < THUMB_MAX_JOBS and #thumbQueue > 0 do
		local job = table.remove(thumbQueue, 1)
		local key, dest = job.key, job.dest
		if thumbCache[key] == nil and not thumbPending[key] and not thumbFailed[key] then
			local argv = buildThumbArgv(job.entry, dest)
			if argv == nil then
				thumbFailed[key] = true
			else
				thumbPending[key] = true
				thumbActive = thumbActive + 1
				local started = noctalia.runAsync(argv, function(res)
					thumbActive = thumbActive - 1
					thumbPending[key] = nil
					if res and res.exitCode == 0 and noctalia.fileExists(dest) then
						thumbCache[key] = dest
					else
						thumbFailed[key] = true
					end
					if pickerState and pickerState.entryByPath and pickerState.entryByPath[job.entry.path] then
						render()
					end
					pumpThumbs()
				end, 15000)
				if not started then
					thumbActive = thumbActive - 1
					thumbPending[key] = nil
					thumbFailed[key] = true
				end
			end
		end
	end
end

local function ensureThumbsForEntries(entries)
	if not pickerState or type(entries) ~= "table" or #entries == 0 then return end
	local imgTool, ffmpegOk = detectThumbTools()
	if not imgTool and not ffmpegOk then return end
	local dir = thumbDirPath()
	if not dir then return end
	if not thumbDirReady then
		thumbDirReady = true
		if type(noctalia.mkdirAll) == "function" then noctalia.mkdirAll(dir) end
	end
	for _, entry in ipairs(entries) do
		if not entry.isDir and (isImageName(entry.name) or (ffmpegOk and isVideoName(entry.name))) then
			local key = thumbCacheKey(entry)
			if thumbCache[key] == nil and not thumbPending[key] and not thumbFailed[key] then
				local dest = thumbDestFor(key)
				if dest then
					if type(noctalia.fileExists) == "function" and noctalia.fileExists(dest) then
						thumbCache[key] = dest
					else
						table.insert(thumbQueue, { entry = entry, key = key, dest = dest })
					end
				end
			end
		end
	end
	pumpThumbs()
end

local function previewImageFor(entry)
	if not entry or entry.isDir then return nil end
	local key = thumbCacheKey(entry)
	if thumbCache[key] then return thumbCache[key] end
	local imgTool = detectThumbTools()
	if not imgTool and RASTER_EXTS[fileExt(entry.name)]
		and type(entry.size) == "number" and entry.size > 0 and entry.size <= DIRECT_IMAGE_MAX_BYTES then
		return entry.path
	end
	return nil
end

-- Collapse repeated slashes, "." segments, and trailing slashes while preserving ".."
-- after non-root segments so symlinks resolve through the filesystem.
local function normalizeAbsPath(path)
	if type(path) ~= "string" or path:sub(1, 1) ~= "/" then return nil end
	local parts = {}
	for seg in path:gmatch("[^/]+") do
		if seg == ".." then
			if #parts > 0 then table.insert(parts, "..") end
		elseif seg ~= "." then
			table.insert(parts, seg)
		end
	end
	return "/" .. table.concat(parts, "/")
end

local function homeDir()
	local h = (noctalia.getenv and noctalia.getenv("HOME"))
		or (noctalia.expandPath and noctalia.expandPath("~")) or "/"
	return normalizeAbsPath(h) or "/"
end

local function isReadableDir(path)
	if type(path) ~= "string" or path:sub(1, 1) ~= "/" then return false end
	if type(noctalia.fileInfo) ~= "function" then return true end
	local info = noctalia.fileInfo(path)
	return info ~= nil and info.isDir == true
end

local function toAbsLocalPath(path, baseDir)
	if type(path) ~= "string" or path == "" then return nil end
	local home = homeDir()
	if path == "~" then return home end
	if path:sub(1, 2) == "~/" then
		return normalizeAbsPath(home .. "/" .. path:sub(3))
	end
	if path:sub(1, 1) == "/" then
		return normalizeAbsPath(path)
	end
	local base = (type(baseDir) == "string" and baseDir:sub(1, 1) == "/")
		and normalizeAbsPath(baseDir) or home
	return normalizeAbsPath((base == "/" and "" or base) .. "/" .. path)
end

local function parentDir(dir)
	if not dir or dir == "" or dir == "/" then return "" end
	local last = dir:match("([^/]+)$")
	if last == ".." then
		return dir .. "/.."
	end
	local p = dir:match("^(.*)/[^/]+$")
	if p == nil or p == "" then return "/" end
	return p
end

local function joinPath(dir, name)
	return (dir == "/" and "" or dir) .. "/" .. name
end

local function resolveInputDir(raw, baseDir)
	local home = homeDir()
	if type(raw) ~= "string" then return home end
	local s = raw:gsub("^%s+", ""):gsub("%s+$", "")
	if s == "" then return home end
	if s ~= raw then
		local exact = toAbsLocalPath(raw, baseDir)
		if exact and isReadableDir(exact) then
			return exact
		end
	end
	return toAbsLocalPath(s, baseDir) or home
end

local function formatSize(bytes)
	if type(bytes) ~= "number" or bytes < 0 then return "" end
	if bytes < 1024 then return tostring(bytes) .. " B" end
	if bytes < 1048576 then return string.format("%.1f KB", bytes / 1024) end
	if bytes < 1073741824 then return string.format("%.1f MB", bytes / 1048576) end
	return string.format("%.1f GB", bytes / 1073741824)
end

local function unescapeXml(s)
	return (s:gsub("&lt;", "<"):gsub("&gt;", ">"):gsub("&quot;", '"')
		:gsub("&apos;", "'"):gsub("&#(%d+);", function(n)
			local c = tonumber(n)
			return (c and c >= 0 and c <= 255) and string.char(c) or ""
		end):gsub("&amp;", "&"))
end

local function decodeFileUri(href)
	local unescaped = unescapeXml(href or "")
	return (unescaped:gsub("%%(%x%x)", function(h)
		return string.char(tonumber(h, 16))
	end))
end

local function xbelRecents(home)
	if type(noctalia.readFile) ~= "function" then return {} end
	local dataHome = (noctalia.getenv and noctalia.getenv("XDG_DATA_HOME")) or ""
	if dataHome == "" then dataHome = home .. "/.local/share" end
	local xbelPath = dataHome .. "/recently-used.xbel"
	if type(noctalia.fileInfo) == "function" then
		local info = noctalia.fileInfo(xbelPath)
		if not info or info.isDir or (info.size or 0) <= 0 or info.size > 1048576 then
			return {}
		end
	end
	local raw = noctalia.readFile(xbelPath)
	if type(raw) ~= "string" or raw == "" then return {} end

	local items = {}
	for attrs in raw:gmatch("<bookmark%s+([^>]+)>") do
		local href = attrs:match('href="file://([^"]+)"') or attrs:match("href='file://([^']+)'")
		if href and href ~= "" then
			local path = decodeFileUri(href)
			local ts = attrs:match('modified="([^"]*)"')
				or attrs:match('visited="([^"]*)"')
				or attrs:match('added="([^"]*)"') or ""
			if path:sub(1, 1) == "/" then
				table.insert(items, { path = path, ts = ts })
				if #items >= 300 then break end
			end
		end
	end
	table.sort(items, function(a, b) return a.ts > b.ts end)
	local paths = {}
	for _, it in ipairs(items) do table.insert(paths, it.path) end
	return paths
end

local function shortenHome(dir, home)
	if dir == home then return "~" end
	if home ~= "/" and dir:sub(1, #home + 1) == (home .. "/") then
		return "~" .. dir:sub(#home + 1)
	end
	return dir
end

local scanToken = 0
local scanInFlight = false
local scanPickerBatch -- forward-declared

local function hasMoreAutoScan(p)
	return p ~= nil and p.dir ~= RECENTS_VIEW and type(p.candidates) == "table"
		and p.scanOffset < math.min(#p.candidates, p.scanCap)
end

local function scheduleNextScanBatch()
	if scanInFlight or not hasMoreAutoScan(pickerState) then return end
	if type(noctalia.runAsync) ~= "function" then return end
	local myToken = scanToken
	scanInFlight = true
	local started = noctalia.runAsync({ "true" }, function()
		scanInFlight = false
		if myToken ~= scanToken or not hasMoreAutoScan(pickerState) then return end
		scanPickerBatch(pickerState)
		render()
		scheduleNextScanBatch()
	end, 5000)
	if not started then
		scanInFlight = false
	end
end

scanPickerBatch = function(p)
	if not p or type(p.candidates) ~= "table" then return false end
	local targetEnd = math.min(#p.candidates, p.scanCap, p.scanOffset + PICKER_BATCH_SIZE)
	if targetEnd <= p.scanOffset then return false end

	local added = {}
	for i = p.scanOffset + 1, targetEnd do
		local name = p.candidates[i]
		local full = joinPath(p.dir, name)
		local info = (type(noctalia.fileInfo) == "function") and noctalia.fileInfo(full) or nil
		local isDir = info ~= nil and info.isDir == true
		local showEntry = isDir
			or p.purpose ~= "image"
			or not p.imagesOnly
			or isImageName(name)
		if showEntry then
			local entry = {
				name = name,
				path = full,
				isDir = isDir,
				size = (not isDir and info) and info.size or nil,
				mtime = (not isDir and info) and info.mtime or nil,
			}
			table.insert(p.entries, entry)
			p.entryByPath[full] = entry
			table.insert(added, entry)
		end
	end
	p.scanOffset = targetEnd
	table.sort(p.entries, function(a, b)
		if a.isDir ~= b.isDir then return a.isDir end
		return a.name:lower() < b.name:lower()
	end)
	ensureThumbsForEntries(added)
	return true
end

local function rememberShareDir(dir)
	if not pickerState or pickerState.purpose ~= "share" then return end
	if type(dir) ~= "string" or dir == "" then return end
	if noctalia.state.get("pc.lastPickerDir") ~= dir then
		noctalia.state.set("pc.lastPickerDir", dir)
		sendCmd({ op = "set_last_picker_dir", path = dir })
	end
end

local function resolveShareStartDir(home)
	local startPref = noctalia.getConfig("file_picker_start_dir")
	if startPref == "home" then return home end
	if startPref == "last_used" then
		local last = noctalia.state.get("pc.lastPickerDir")
		if last == RECENTS_VIEW then return last end
		if type(last) == "string" and last:sub(1, 1) == "/" then
			local norm = normalizeAbsPath(last)
			if norm and isReadableDir(norm) then return norm end
		end
	end
	local downloads = home .. "/Downloads"
	return isReadableDir(downloads) and downloads or home
end

local function loadRecents(keepPathRev)
	if not pickerState then return false end
	local home = homeDir()
	local q = (pickerState.filter or ""):lower()
	local seen, candidates = {}, {}
	local function addCandidate(p)
		if type(p) ~= "string" or p:sub(1, 1) ~= "/" then return end
		p = normalizeAbsPath(p) or p
		if seen[p] then return end
		seen[p] = true
		local name = p:match("([^/]+)$") or p
		local hidden = name:sub(1, 1) == "."
		if (pickerState.showHidden or not hidden)
			and (pickerState.purpose ~= "image" or not pickerState.imagesOnly or isImageName(name))
			and (q == "" or name:lower():find(q, 1, true) ~= nil) then
			table.insert(candidates, { path = p, name = name })
		end
	end

	local appRecents = noctalia.state.get("pc.recentFiles")
	if type(appRecents) == "table" then
		for _, p in ipairs(appRecents) do addCandidate(p) end
	end
	for _, p in ipairs(xbelRecents(home)) do addCandidate(p) end

	local entries = {}
	local limit = math.min(#candidates, PICKER_RECENTS_STAT)
	for i = 1, limit do
		local c = candidates[i]
		local info = (type(noctalia.fileInfo) == "function") and noctalia.fileInfo(c.path) or nil
		if info and info.isDir == false then
			local parent = parentDir(c.path)
			table.insert(entries, {
				name = c.name,
				path = c.path,
				isDir = false,
				size = info.size,
				mtime = info.mtime,
				folderHint = (parent ~= "") and shortenHome(parent, home) or "",
			})
			if #entries >= PICKER_RECENTS_LIMIT then break end
		end
	end

	scanToken = scanToken + 1
	scanInFlight = false
	thumbQueue = {}
	pickerState.dir = RECENTS_VIEW
	pickerState.pathDraft = ""
	if not keepPathRev then pickerState.pathRev = pickerState.pathRev + 1 end
	pickerState.candidates = {}
	pickerState.scanOffset = 0
	pickerState.scanCap = 0
	pickerState.entries = entries
	pickerState.entryByPath = {}
	for _, e in ipairs(entries) do pickerState.entryByPath[e.path] = e end
	pickerState.error = nil
	rememberShareDir(RECENTS_VIEW)
	ensureThumbsForEntries(entries)
	return true
end

local function loadPickerDir(dir, keepPathRev)
	if not pickerState then return false end
	if dir == RECENTS_VIEW then return loadRecents(keepPathRev) end
	local base = (pickerState.dir ~= RECENTS_VIEW) and pickerState.dir or homeDir()
	dir = toAbsLocalPath(dir, base)
	if not dir or dir:sub(1, 1) ~= "/" then
		pickerState.error = "Directory path must be absolute"
		return false
	end
	if type(noctalia.listDir) ~= "function" then
		pickerState.error = "Directory listing unavailable"
		return false
	end
	if type(noctalia.fileInfo) == "function" then
		local dirInfo = noctalia.fileInfo(dir)
		if dirInfo and dirInfo.isDir == false then
			pickerState.error = "Not a directory: " .. dir
			return false
		end
	end
	local rawNames, err = noctalia.listDir(dir)
	if type(rawNames) ~= "table" then
		pickerState.error = err or ("Cannot open directory: " .. dir)
		return false
	end

	local q = (pickerState.filter or ""):lower()
	local candidates = {}
	for _, name in ipairs(rawNames) do
		if type(name) == "string" and name ~= "" and name ~= "." and name ~= ".." and not name:find("/", 1, true) then
			local hidden = name:sub(1, 1) == "."
			if (pickerState.showHidden or not hidden)
				and (q == "" or name:lower():find(q, 1, true) ~= nil) then
				table.insert(candidates, name)
			end
		end
	end
	table.sort(candidates, function(a, b) return a:lower() < b:lower() end)

	scanToken = scanToken + 1
	scanInFlight = false
	thumbQueue = {}
	pickerState.dir = dir
	pickerState.pathDraft = dir
	if not keepPathRev then pickerState.pathRev = pickerState.pathRev + 1 end
	pickerState.candidates = candidates
	pickerState.scanOffset = 0
	pickerState.scanCap = PICKER_AUTO_LIMIT
	pickerState.entries = {}
	pickerState.entryByPath = {}
	pickerState.error = nil
	rememberShareDir(dir)
	scanPickerBatch(pickerState)
	scheduleNextScanBatch()
	return true
end

openFilePicker = function(purpose, deviceId)
	local curDev, _, _, devices = currentPanelDevice()
	local resolvedId = deviceId
	if type(resolvedId) ~= "string" or resolvedId == "" or resolvedId == "default" then
		resolvedId = (purpose == "share") and (resolveShareDeviceId(curDev, devices) or curDev.id) or curDev.id
	elseif purpose == "share" and resolvedId:sub(1, 4) == "adb:" then
		resolvedId = resolveShareDeviceId(devices[resolvedId], devices) or resolvedId
	end
	local devName = deviceDisplayName(resolvedId, devices)

	local home = homeDir()
	local startDir = home
	if purpose == "image" then
		local pic = home .. "/Pictures"
		if isReadableDir(pic) then startDir = pic end
	else
		startDir = resolveShareStartDir(home)
	end
	local cfgView = noctalia.getConfig("file_picker_default_view")
	local defaultView = (purpose == "image") and "grid" or ((cfgView == "grid") and "grid" or "list")

	pickerSessionSeq = pickerSessionSeq + 1
	pickerState = {
		purpose = purpose,
		device = resolvedId,
		deviceName = devName,
		dir = startDir,
		pathDraft = startDir,
		pathRev = 1,
		sessionRev = pickerSessionSeq,
		viewMode = defaultView,
		filter = "",
		showHidden = (noctalia.state.get("pc.showHidden") == true),
		imagesOnly = (purpose == "image"),
		candidates = {},
		scanOffset = 0,
		scanCap = PICKER_AUTO_LIMIT,
		entries = {},
		entryByPath = {},
		selected = {},
		selectedSet = {},
		error = nil,
	}
	if not loadPickerDir(startDir, false) and startDir ~= home then
		loadPickerDir(home, false)
	end
	render()
end

local function closePicker()
	local hadPicker = pickerState ~= nil
	scanToken = scanToken + 1
	scanInFlight = false
	pickerState = nil
	thumbQueue = {}
	if hadPicker then
		noctalia.state.set("pc.pickRequest", nil)
		sendCmd({ op = "pick_cancel" })
	end
	render()
end

local function setFileSelected(path, wantSelected)
	if not pickerState then return end
	if pickerState.purpose == "image" then
		if wantSelected then
			pickerState.selected = { path }
			pickerState.selectedSet = { [path] = true }
		else
			pickerState.selected = {}
			pickerState.selectedSet = {}
		end
	else
		if wantSelected then
			if not pickerState.selectedSet[path] then
				pickerState.selectedSet[path] = true
				table.insert(pickerState.selected, path)
			end
		else
			pickerState.selectedSet[path] = nil
			for i, p in ipairs(pickerState.selected) do
				if p == path then table.remove(pickerState.selected, i); break end
			end
		end
	end
	render()
end

local function confirmPicker()
	if not pickerState or #pickerState.selected == 0 then return end
	local curDev, _, _, devices = currentPanelDevice()
	local dev = pickerState.device
	if type(dev) ~= "string" or dev == "" or dev == "default" then
		dev = (pickerState.purpose == "share") and (resolveShareDeviceId(curDev, devices) or curDev.id) or curDev.id
	end
	local purpose = pickerState.purpose
	local paths = {}
	for _, p in ipairs(pickerState.selected) do table.insert(paths, p) end
	scanToken = scanToken + 1
	scanInFlight = false
	pickerState = nil
	thumbQueue = {}
	noctalia.state.set("pc.pickRequest", nil)
	if purpose == "share" then
		sendCmd({ op = "share_file", device = dev, paths = paths })
	else
		sendCmd({ op = "set_image", device = dev, path = paths[1] })
	end
	render()
end

local function pinSidebarDir(dir)
	if type(dir) ~= "string" or dir == "" or dir == RECENTS_VIEW then return end
	dir = toAbsLocalPath(dir, homeDir())
	if not dir then return end
	local list = noctalia.state.get("pc.pinnedDirs") or {}
	local nextList, seen = {}, {}
	for _, p in ipairs(list) do
		if type(p) == "string" and p ~= "" and not seen[p] then
			seen[p] = true
			table.insert(nextList, p)
		end
	end
	if not seen[dir] then
		table.insert(nextList, dir)
		noctalia.state.set("pc.pinnedDirs", nextList)
		sendCmd({ op = "add_pinned_dir", path = dir })
	end
	render()
end

local function unpinSidebarDir(dir)
	if type(dir) ~= "string" or dir == "" then return end
	local list = noctalia.state.get("pc.pinnedDirs") or {}
	local nextList = {}
	for _, p in ipairs(list) do
		if type(p) == "string" and p ~= "" and p ~= dir then
			table.insert(nextList, p)
		end
	end
	noctalia.state.set("pc.pinnedDirs", nextList)
	sendCmd({ op = "remove_pinned_dir", path = dir })
	render()
end

local function buildSidebarPlaces(home)
	local places, seen = {}, {}
	local function addPlace(label, glyph, target, removable)
		if not target or target == "" or seen[target] then return end
		seen[target] = true
		table.insert(places, {
			label = label, glyph = glyph, target = target, removable = removable == true,
		})
	end

	addPlace("Recents", "clock", RECENTS_VIEW, false)
	for _, spec in ipairs({
		{ "Home", "home", "" },
		{ "Downloads", "download", "Downloads" },
		{ "Pictures", "photo", "Pictures" },
		{ "Documents", "file-text", "Documents" },
		{ "Desktop", "device-desktop", "Desktop" },
		{ "Videos", "video", "Videos" },
	}) do
		local target = (spec[3] == "") and home or (home .. "/" .. spec[3])
		addPlace(spec[1], spec[2], target, false)
	end

	local cfgDirs = noctalia.getConfig("picker_quick_dirs")
	if type(cfgDirs) == "table" then
		for _, raw in ipairs(cfgDirs) do
			if type(raw) == "string" and raw:gsub("%s+", "") ~= "" then
				local resolved = resolveInputDir(raw, home)
				local label = (resolved == "/") and "/" or (resolved:match("([^/]+)$") or resolved)
				addPlace(label, "folder", resolved, false)
			end
		end
	end

	local pinned = noctalia.state.get("pc.pinnedDirs")
	if type(pinned) == "table" then
		for _, raw in ipairs(pinned) do
			if type(raw) == "string" and raw ~= "" then
				local resolved = toAbsLocalPath(raw, home)
				if resolved then
					local label = (resolved == "/") and "/" or (resolved:match("([^/]+)$") or resolved)
					addPlace(label, "pin", resolved, true)
				end
			end
		end
	end
	return places, seen
end

local function gridTileRow(items, gap)
	return ui.row({ gap = gap, align = "start" }, items)
end

-- Keep every UI node strictly below Noctalia's 256-child truncation cap
local function groupUiChildren(items, keyPrefix, gap)
	if type(items) ~= "table" or #items <= PICKER_UI_CHUNK then
		return items
	end
	local level = items
	local depth = 0
	while #level > PICKER_UI_CHUNK do
		depth = depth + 1
		local grouped = {}
		for i = 1, #level, PICKER_UI_CHUNK do
			local chunk = {}
			local last = math.min(i + PICKER_UI_CHUNK - 1, #level)
			for j = i, last do
				table.insert(chunk, level[j])
			end
			table.insert(grouped, ui.column({
				key = keyPrefix .. "-" .. tostring(depth) .. "-" .. tostring(#grouped + 1),
				gap = gap or 6,
				align = "stretch",
			}, chunk))
		end
		level = grouped
	end
	return level
end

local function renderGridContent(p, visibleEntries, parent)
	local dirCards, fileCards = {}, {}
	if parent ~= "" and p.filter == "" then
		table.insert(dirCards, ui.row({
			key = "pick-parent", width = PICKER_TILE_W, gap = 6, paddingH = 8, paddingV = 7,
			radius = 9, fill = "surface/0.8", border = "outline_variant/0.2", borderWidth = 1,
			align = "center", onClick = function() loadPickerDir(parent, false); render() end,
		}, {
			ui.glyph({ name = "arrow-left", size = 15, color = "primary" }),
			ui.label({ text = "..", fontSize = 12, fontWeight = "medium", color = "on_surface", flexGrow = 1 }),
		}))
	end

	for i, entry in ipairs(visibleEntries) do
		if entry.isDir then
			table.insert(dirCards, ui.row({
				key = "pick-gdir-" .. tostring(i) .. "-" .. entry.path,
				width = PICKER_TILE_W, gap = 6, paddingH = 8, paddingV = 7, radius = 9,
				fill = "surface/0.8", border = "outline_variant/0.2", borderWidth = 1,
				align = "center", onClick = function() loadPickerDir(entry.path, false); render() end,
			}, {
				ui.glyph({ name = "folder", size = 16, color = "primary" }),
				ui.label({ text = entry.name, fontSize = 12, color = "on_surface", maxLines = 1, flexGrow = 1 }),
			}))
		else
			local isSel = p.selectedSet[entry.path] == true
			local thumb = previewImageFor(entry)
			local previewBox
			if thumb then
				previewBox = ui.image({ path = thumb, width = PICKER_THUMB_W, height = PICKER_THUMB_H, radius = 7, fit = "cover" })
			else
				local ext = fileExt(entry.name):upper()
				local previewKids = { ui.glyph({ name = fileGlyph(entry.name), size = 26, color = isSel and "primary" or "on_surface_variant" }) }
				if ext ~= "" then
					table.insert(previewKids, ui.label({ text = ext, fontSize = 10, fontWeight = "bold", color = "on_surface_variant" }))
				end
				previewBox = ui.column({
					width = PICKER_THUMB_W, height = PICKER_THUMB_H, radius = 7,
					fill = "surface_container", align = "center", justify = "center", gap = 2,
				}, previewKids)
			end
			local checkGlyph = (p.purpose == "share") and (isSel and "square-check" or "square") or (isSel and "check" or nil)
			local capKids = {}
			if checkGlyph then
				table.insert(capKids, ui.glyph({ name = checkGlyph, size = 14, color = isSel and "primary" or "on_surface_variant" }))
			end
			table.insert(capKids, ui.label({
				text = entry.name, fontSize = 11, maxLines = 1, flexGrow = 1,
				fontWeight = isSel and "bold" or "normal",
				color = isSel and "primary" or "on_surface",
			}))
			table.insert(fileCards, ui.column({
				key = "pick-gtile-" .. tostring(i) .. "-" .. entry.path,
				width = PICKER_TILE_W, gap = 4, padding = 5, radius = 10, align = "stretch",
				fill = isSel and "primary/0.14" or "surface/0.8",
				border = isSel and "primary" or "outline_variant/0.2",
				borderWidth = isSel and 2 or 1,
				onClick = function() setFileSelected(entry.path, not isSel) end,
			}, {
				previewBox,
				ui.row({ gap = 4, align = "center", paddingH = 2 }, capKids),
			}))
		end
	end

	local sections = {}
	local function packRows(cards)
		local row = {}
		for _, card in ipairs(cards) do
			table.insert(row, card)
			if #row == 3 then
				table.insert(sections, gridTileRow(row, 8))
				row = {}
			end
		end
		if #row > 0 then table.insert(sections, gridTileRow(row, 8)) end
	end
	packRows(dirCards)
	packRows(fileCards)
	return sections
end

local function renderListContent(p, visibleEntries, parent)
	local rows = {}
	if parent ~= "" and p.filter == "" then
		table.insert(rows, ui.row({
			key = "pick-parent", gap = 8, paddingH = 8, paddingV = 5, radius = 9,
			fill = "surface/0.8", border = "outline_variant/0.15", borderWidth = 1,
			align = "center", onClick = function() loadPickerDir(parent, false); render() end,
		}, {
			ui.column({ width = 36, height = 36, radius = 7, fill = "primary/0.12", align = "center", justify = "center" }, {
				ui.glyph({ name = "arrow-left", size = 16, color = "primary" }),
			}),
			ui.column({ gap = 1, flexGrow = 1, minWidth = 0 }, {
				ui.label({ text = "..", fontSize = 13, fontWeight = "medium", color = "on_surface" }),
				ui.label({ text = "Parent folder", fontSize = 10, color = "on_surface_variant" }),
			}),
		}))
	end

	for i, entry in ipairs(visibleEntries) do
		if entry.isDir then
			table.insert(rows, ui.row({
				key = "pick-dir-" .. tostring(i) .. "-" .. entry.path,
				gap = 8, paddingH = 8, paddingV = 5, radius = 9,
				fill = "surface/0.8", border = "outline_variant/0.15", borderWidth = 1,
				align = "center", onClick = function() loadPickerDir(entry.path, false); render() end,
			}, {
				ui.column({ width = 36, height = 36, radius = 7, fill = "primary/0.12", align = "center", justify = "center" }, {
					ui.glyph({ name = "folder", size = 18, color = "primary" }),
				}),
				ui.column({ gap = 1, flexGrow = 1, minWidth = 0 }, {
					ui.label({ text = entry.name, fontSize = 13, fontWeight = "medium", color = "on_surface", maxLines = 1 }),
					ui.label({ text = "Folder", fontSize = 10, color = "on_surface_variant" }),
				}),
				ui.glyph({ name = "chevron-right", size = 14, color = "on_surface_variant" }),
			}))
		else
			local isSel = p.selectedSet[entry.path] == true
			local thumb = previewImageFor(entry)
			local iconEl
			if thumb then
				iconEl = ui.image({ path = thumb, width = 36, height = 36, radius = 7, fit = "cover" })
			else
				iconEl = ui.column({
					width = 36, height = 36, radius = 7,
					fill = isSel and "primary/0.18" or "surface_container",
					align = "center", justify = "center",
				}, {
					ui.glyph({ name = fileGlyph(entry.name), size = 18, color = isSel and "primary" or "on_surface_variant" }),
				})
			end
			local ext = fileExt(entry.name):upper()
			local sizeText = formatSize(entry.size)
			local meta = (ext ~= "" and sizeText ~= "") and (ext .. " · " .. sizeText) or (sizeText ~= "" and sizeText or (ext ~= "" and ext or "File"))
			if entry.folderHint and entry.folderHint ~= "" then
				meta = meta .. " · " .. entry.folderHint
			end
			local rowKids = {
				iconEl,
				ui.column({ gap = 1, flexGrow = 1, minWidth = 0 }, {
					ui.label({ text = entry.name, fontSize = 13, maxLines = 1,
						fontWeight = isSel and "bold" or "normal",
						color = isSel and "primary" or "on_surface" }),
					ui.label({ text = meta, fontSize = 10, color = "on_surface_variant", maxLines = 1 }),
				}),
			}
			if p.purpose == "share" then
				table.insert(rowKids, ui.glyph({ name = isSel and "square-check" or "square", size = 17,
					color = isSel and "primary" or "on_surface_variant" }))
			elseif isSel then
				table.insert(rowKids, ui.glyph({ name = "check", size = 16, color = "primary" }))
			end
			table.insert(rows, ui.row({
				key = "pick-file-" .. tostring(i) .. "-" .. entry.path,
				gap = 8, paddingH = 8, paddingV = 5, radius = 9, align = "center",
				fill = isSel and "primary/0.12" or "surface/0.6",
				border = isSel and "primary/0.4" or "outline_variant/0.15", borderWidth = 1,
				onClick = function() setFileSelected(entry.path, not isSel) end,
			}, rowKids))
		end
	end
	return rows
end

local function filePickerView()
	local p = pickerState
	local home = homeDir()
	local isRecents = (p.dir == RECENTS_VIEW)
	local parent = isRecents and "" or parentDir(p.dir)
	local visibleEntries = p.entries

	local places, placeSeen = buildSidebarPlaces(home)
	local canPinCur = (not isRecents) and (p.dir ~= "") and (not placeSeen[p.dir])
	local placesHeaderKids = {
		ui.label({ text = "PLACES", fontSize = 11, fontWeight = "bold", color = "on_surface_variant", flexGrow = 1 }),
	}
	if canPinCur then
		table.insert(placesHeaderKids, ui.button({
			key = "pick-pin-cur", glyph = "plus", variant = "ghost", controlSize = "sm", glyphSize = 13,
			tooltip = "Pin current folder to sidebar",
			onClick = function() pinSidebarDir(p.dir) end,
		}))
	end

	local placeRows = {}
	for idx, spec in ipairs(places) do
		local active = p.dir == spec.target
		local rowKids = {
			ui.row({ gap = 7, align = "center", flexGrow = 1, minWidth = 0,
				onClick = function() loadPickerDir(spec.target, false); render() end }, {
				ui.glyph({ name = spec.glyph, size = 15, color = active and "primary" or "on_surface_variant" }),
				ui.label({ text = spec.label, fontSize = 12, fontWeight = active and "bold" or "normal",
					color = active and "primary" or "on_surface", maxLines = 1, flexGrow = 1 }),
			}),
		}
		if spec.removable then
			table.insert(rowKids, ui.button({
				key = "pick-unpin-" .. tostring(idx), glyph = "x", variant = "ghost",
				controlSize = "sm", glyphSize = 10, tooltip = "Remove from sidebar",
				onClick = function() unpinSidebarDir(spec.target) end,
			}))
		end
		table.insert(placeRows, ui.row({
			key = "pick-place-" .. tostring(idx) .. "-" .. spec.target,
			gap = 4, paddingH = 7, paddingV = 5, radius = 8, align = "center",
			fill = active and "primary/0.14" or "surface/0.7",
			border = active and "primary/0.35" or nil, borderWidth = active and 1 or 0,
		}, rowKids))
	end

	local placeItems = {
		ui.row({ gap = 4, align = "center", paddingH = 4 }, placesHeaderKids),
		ui.scroll({ key = "pick-places-scroll", flexGrow = 1, gap = 4 }, groupUiChildren(placeRows, "pick-place-chunk", 4)),
	}

	local count = #p.selected
	if count > 0 then
		table.insert(placeItems, ui.column({
			gap = 4, padding = 8, radius = 9, fill = "primary/0.10",
			border = "primary/0.25", borderWidth = 1,
		}, {
			ui.label({ text = tostring(count) .. (count == 1 and " item selected" or " items selected"),
				fontSize = 11, fontWeight = "medium", color = "primary" }),
			ui.button({ key = "pick-side-clear", text = tr("panel.clear", "Clear"), variant = "ghost",
				controlSize = "sm", onClick = function() p.selected = {}; p.selectedSet = {}; render() end }),
		}))
	end

	local headerRight = {
		ui.button({
			key = "pick-view",
			glyph = (p.viewMode == "grid") and "list" or "layout-grid",
			variant = "ghost", controlSize = "sm",
			tooltip = (p.viewMode == "grid") and "List view" or "Grid view",
			onClick = function()
				p.viewMode = (p.viewMode == "grid") and "list" or "grid"
				render()
			end,
		}),
		ui.button({
			key = "pick-hidden",
			glyph = p.showHidden and "eye" or "eye-off",
			variant = p.showHidden and "secondary" or "ghost", controlSize = "sm",
			tooltip = p.showHidden and "Hide Hidden items" or "Show Hidden items",
			onClick = function()
				local nextShow = not p.showHidden
				p.showHidden = nextShow
				noctalia.state.set("pc.showHidden", nextShow)
				sendCmd({ op = "set_show_hidden", show = nextShow })
				loadPickerDir(p.dir, true)
				render()
			end,
		}),
	}
	if p.purpose == "image" then
		table.insert(headerRight, ui.button({
			key = "pick-img-only", glyph = "photo",
			variant = p.imagesOnly and "secondary" or "ghost", controlSize = "sm",
			tooltip = p.imagesOnly and "Showing images only" or "Showing all files",
			onClick = function() p.imagesOnly = not p.imagesOnly; loadPickerDir(p.dir, true); render() end,
		}))
	end
	table.insert(headerRight, ui.button({
		key = "pick-close", glyph = "x", variant = "ghost", controlSize = "sm",
		tooltip = tr("panel.close", "Close"), onClick = closePicker,
	}))

	local scrollItems = (p.viewMode == "grid")
		and renderGridContent(p, visibleEntries, parent)
		or renderListContent(p, visibleEntries, parent)
	local pagingControl = nil
	if hasMoreAutoScan(p) then
		pagingControl = ui.row({ key = "pick-loading-more", paddingV = 6, justify = "center" }, {
			ui.label({
				text = string.format("Loading items (%d / %d)...", p.scanOffset, math.min(#p.candidates, p.scanCap)),
				fontSize = 11, color = "on_surface_variant",
			}),
		})
	elseif type(p.candidates) == "table" and p.scanOffset < #p.candidates then
		local remaining = #p.candidates - p.scanOffset
		pagingControl = ui.row({
			key = "pick-load-more", paddingV = 6, paddingH = 12, radius = 9,
			fill = "surface/0.8", border = "outline_variant/0.25", borderWidth = 1,
			justify = "center", align = "center",
			onClick = function()
				p.scanCap = p.scanCap + PICKER_LOAD_STEP
				scanPickerBatch(p)
				scheduleNextScanBatch()
				render()
			end,
		}, {
			ui.label({
				text = string.format("Load more (%d remaining)", remaining),
				fontSize = 12, fontWeight = "medium", color = "primary",
			}),
		})
	end
	if #scrollItems == 0 and not hasMoreAutoScan(p) then
		table.insert(scrollItems, ui.column({ paddingV = 36, align = "center", justify = "center", flexGrow = 1, gap = 6 }, {
			ui.glyph({ name = "folder-open", size = 28, color = "on_surface_variant" }),
			ui.label({ text = tr("panel.no_matches", "No matching files"), fontSize = 12, color = "on_surface_variant" }),
		}))
	end

	local browserKids = {
		ui.row({ gap = 6, align = "center" }, {
			ui.button({ key = "pick-up", glyph = "arrow-up", variant = "ghost", controlSize = "sm",
				enabled = parent ~= "", tooltip = "Parent folder",
				onClick = function() if parent ~= "" then loadPickerDir(parent, false); render() end end }),
			mkInput({ key = "pick-path-" .. tostring(p.pathRev), value = p.pathDraft,
				placeholder = isRecents and "Recents (type path to open)" or "/path/to/folder",
				flexGrow = 1, onChange = function(v) p.pathDraft = v or "" end,
				onSubmit = function(v)
					loadPickerDir(resolveInputDir(v or p.pathDraft, isRecents and home or p.dir), false)
					render()
				end }),
			mkInput({ key = "pick-filter-" .. tostring(p.sessionRev), value = p.filter,
				placeholder = "Filter...", width = 145,
				onChange = function(v) p.filter = v or ""; loadPickerDir(p.dir, true); render() end }),
		}),
	}
	if p.error then
		table.insert(browserKids, ui.label({ text = p.error, fontSize = 11, color = "error", maxLines = 2 }))
	end
	table.insert(browserKids, ui.scroll({ key = "pick-scroll", flexGrow = 1, gap = 6 }, groupUiChildren(scrollItems, "pick-chunk", 6)))
	if pagingControl then
		table.insert(browserKids, pagingControl)
	end

	local footerLeft = {}
	if count == 1 then
		local selPath = p.selected[1]
		local selEntry = p.entryByPath and p.entryByPath[selPath] or nil
		local thumb = selEntry and previewImageFor(selEntry) or nil
		if thumb then
			table.insert(footerLeft, ui.image({ path = thumb, width = 24, height = 24, radius = 5, fit = "cover" }))
		end
		table.insert(footerLeft, ui.label({ text = selPath, fontSize = 11, color = "on_surface", maxLines = 1, flexGrow = 1 }))
	else
		local msg = count == 0 and (p.purpose == "image" and "Select an image" or "Select files to share")
			or (tostring(count) .. " files selected")
		table.insert(footerLeft, ui.label({ text = msg, fontSize = 11, color = "on_surface_variant", maxLines = 1, flexGrow = 1 }))
	end

	local confirmLabel = (p.purpose == "share")
		and (count > 0 and (tr("action.share", "Share") .. " (" .. tostring(count) .. ")") or tr("action.share", "Share"))
		or tr("panel.confirm", "OK")

	local dirName = isRecents and "Recents" or (p.dir:match("([^/]+)$") or p.dir)
	local subtitle = (type(p.deviceName) == "string" and p.deviceName ~= "")
		and (p.deviceName .. " · " .. dirName) or dirName
	local confirmTooltip = (p.purpose == "share" and type(p.deviceName) == "string" and p.deviceName ~= "")
		and ("Share to " .. p.deviceName) or nil
	return ui.column({ key = "file-picker", gap = 6, padding = 7, flexGrow = 1, align = "stretch" }, {
		ui.row({ gap = 8, paddingH = 10, paddingV = 7, radius = 12, fill = "surface_container/0.8", align = "center" }, {
			ui.button({ key = "pick-back", glyph = "arrow-left", variant = "ghost", controlSize = "sm",
				tooltip = tr("panel.cancel", "Cancel"), onClick = closePicker }),
			ui.column({ width = 30, height = 30, radius = 8, fill = "primary/0.15", align = "center", justify = "center" }, {
				ui.glyph({ name = p.purpose == "image" and "photo" or "share", size = 16, color = "primary" }),
			}),
			ui.column({ gap = 0, flexGrow = 1, minWidth = 0 }, {
				ui.label({ text = p.purpose == "image" and "Choose Device Image" or "Share Files",
					fontSize = 14, fontWeight = "bold", color = "on_surface" }),
				ui.label({ text = subtitle, fontSize = 11, color = "on_surface_variant", maxLines = 1 }),
			}),
			ui.row({ gap = 4, align = "center" }, headerRight),
		}),
		ui.row({ gap = 6, flexGrow = 1, align = "stretch" }, {
			ui.column({ width = 156, gap = 4, padding = 6, radius = 12, fill = "surface_container/0.8", align = "stretch" }, placeItems),
			ui.column({ flexGrow = 1, minWidth = 0, gap = 6, padding = 8, radius = 12, fill = "surface_container/0.8", align = "stretch" }, browserKids),
		}),
		ui.row({ gap = 8, paddingH = 10, paddingV = 7, radius = 12, fill = "surface_container/0.8", align = "center" }, {
			ui.row({ gap = 6, align = "center", flexGrow = 1, minWidth = 0 }, footerLeft),
			ui.button({ key = "pick-cancel", text = tr("panel.cancel", "Cancel"), variant = "ghost", controlSize = "sm",
				onClick = closePicker }),
			ui.button({ key = "pick-confirm", text = confirmLabel, variant = "primary", controlSize = "sm",
				tooltip = confirmTooltip, enabled = count > 0, onClick = confirmPicker }),
		}),
	})
end

-- ── Main render ─────────────────────────────────────────────────────────────
function render()
	if pickerState then
		panel.render(filePickerView())
		return
	end
	local d, sel, visibleOrder, devices = currentPanelDevice()

	local upperKids = { dashboardCard(d) }
	local cast = castCard(d)
	if cast then table.insert(upperKids, cast) end
	table.insert(upperKids, messagesCard(d))

	panel.render(ui.column({ gap = 6, padding = 7, flexGrow = 1, align = "stretch" }, {
		ui.row({ gap = 6, flexGrow = 1, align = "stretch" }, {
			ui.column({ width = 220, gap = 6, align = "stretch" }, { deviceSidebar(visibleOrder, devices, sel), toolsCard(d) }),
			ui.column({ flexGrow = 1, minWidth = 0, gap = 6 }, upperKids),
		}),
		mediaBar(d),
	}))
end

-- ── Lifecycle ───────────────────────────────────────────────────────────────
local lastMediaSync = 0
function update()
	if pickerState and hasMoreAutoScan(pickerState) then
		scanPickerBatch(pickerState)
		render()
		scheduleNextScanBatch()
		return
	end
	local sel = noctalia.state.get("pc.selected")
	local d = sel and (noctalia.state.get("pc.devices") or {})[sel]
	if d and isDeviceConnected(d) and d.mediaisPlaying == true then
		noctalia.setUpdateInterval(500)
		local len, pos = tonumber(d.medialength) or 0, tonumber(d.mediaposition) or 0
		local st = mediaDragState[d.id]
		if not (st and st.dragging) and len > 0 then d.mediaposition = math.min(len, pos + 500); render() end
		local now = os.clock()
		if now - lastMediaSync >= 1.5 then lastMediaSync = now; sendCmd({ op = "refresh" }) end
	else
		noctalia.setUpdateInterval(3000)
	end
end

local function consumePickRequest(req)
	if type(req) ~= "table" or type(req.device) ~= "string" then return false end
	if req.purpose ~= "share" and req.purpose ~= "image" then return false end
	if req.seq ~= nil and req.seq == lastHandledPickSeq then return false end
	lastHandledPickSeq = req.seq or 0
	noctalia.state.set("pc.pickRequest", nil)
	openFilePicker(req.purpose, req.device)
	return true
end

function onOpen()
	noctalia.state.set("pc.panelOpen", true)
	local sel = noctalia.state.get("pc.selected")
	local d = sel and (noctalia.state.get("pc.devices") or {})[sel]
	noctalia.setUpdateInterval((d and d.mediaisPlaying == true) and 500 or 3000)
	if not consumePickRequest(noctalia.state.get("pc.pickRequest")) then
		render()
	end
end

function onClose()
	noctalia.state.set("pc.panelOpen", false)
	if pickerState then
		scanToken = scanToken + 1
		scanInFlight = false
		pickerState = nil
		thumbQueue = {}
		noctalia.state.set("pc.pickRequest", nil)
		sendCmd({ op = "pick_cancel" })
	end
	noctalia.setUpdateInterval(3000)
end

local function renderIfPicker()
	if pickerState then render() end
end

noctalia.state.watch("pc.devices", render)
noctalia.state.watch("pc.order", render)
noctalia.state.watch("pc.selected", render)
noctalia.state.watch("pc.backend", render)
noctalia.state.watch("pc.imageMap", render)
noctalia.state.watch("pc.trTable", render)
noctalia.state.watch("pc.aliasMap", render)
noctalia.state.watch("pc.running", render)
noctalia.state.watch("pc.pinnedDirs", renderIfPicker)
noctalia.state.watch("pc.recentFiles", renderIfPicker)
noctalia.state.watch("pc.pickRequest", consumePickRequest)
