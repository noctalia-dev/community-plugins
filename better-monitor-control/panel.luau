local logic = require("./logic.luau")

local CONFIG_PATH = noctalia.expandPath("~/.config/umbriel/config.toml")
local TMP_CONFIG_PATH = noctalia.expandPath("~/.config/umbriel/.config.toml.tmp")

local monitors = {}
local modesMap = {} -- connector -> { res = "1920x1080", currentHz = 144, rates = { ... } }
local ddcBusMap = {} -- connector -> i2c bus number string
local selectedName = nil
local openOutput = nil
local preserveSelectionOnOpen = false
local outputSubId = nil
local ignoreFirstSnapshot = false
local brightnessMap = {} -- connector -> 0..100
local ddcAvailable = false
local mirrorAvailable = false
local mirrorActive = false
local mirrorSource = nil
local ddcInFlight = false
local ddcPendingConnector = nil
local ddcPendingVal = nil
local busy = false
local statusMsg = ""
local lastBrightnessPush = 0

local function scaledRadius(base)
	local s = tonumber(noctalia.getSetting("shell.corner_radius_scale"))
	if not s then s = 1 end
	return math.floor(base * s + 0.5)
end

local function isInternal(name)
	return name:match("^eDP") ~= nil or name:match("^LVDS") ~= nil
end

local function findMonitor(name)
	for _, m in ipairs(monitors) do
		if m.name == name then return m end
	end
	return monitors[1]
end

local function readInternalBrightness()
	local entries = noctalia.listDir("/sys/class/backlight")
	if not entries then return nil end
	for _, dev in ipairs(entries) do
		local cur = tonumber(noctalia.readFile("/sys/class/backlight/" .. dev .. "/actual_brightness") or "")
		local max = tonumber(noctalia.readFile("/sys/class/backlight/" .. dev .. "/max_brightness") or "")
		if cur and max and max > 0 then
			return math.floor((cur / max) * 100 + 0.5)
		end
	end
	return nil
end

local render

local function probeExternalBrightness(connector)
	if not ddcAvailable or brightnessMap[connector] ~= nil then return end
	local bus = ddcBusMap[connector]
	local argv = bus
		and { "ddcutil", "--bus", bus, "getvcp", "10", "--brief" }
		or { "ddcutil", "getvcp", "10", "--brief" }
	noctalia.runAsync(argv, function(res)
		if res.exitCode == 0 and res.stdout then
			local cur, max = res.stdout:match("C%s+(%d+)%s+(%d+)")
			cur, max = tonumber(cur), tonumber(max)
			if cur and max and max > 0 then
				brightnessMap[connector] = math.floor((cur / max) * 100 + 0.5)
				render()
			end
		end
	end)
end

local function detectDdcBuses()
	if not ddcAvailable then return end
	noctalia.runAsync({ "ddcutil", "detect", "--brief" }, function(res)
		if res.exitCode == 0 and res.stdout then
			ddcBusMap = logic.parseDdcBuses(res.stdout)
		end
		for _, m in ipairs(monitors) do
			if not isInternal(m.name) then
				probeExternalBrightness(m.name)
			end
		end
	end)
end

local function flushExternalBrightness()
	if ddcInFlight or ddcPendingVal == nil or not ddcPendingConnector then return end
	local connector = ddcPendingConnector
	local val = ddcPendingVal
	ddcPendingConnector = nil
	ddcPendingVal = nil
	ddcInFlight = true
	local bus = ddcBusMap[connector]
	local argv = bus
		and { "ddcutil", "--bus", bus, "setvcp", "10", tostring(val), "--noverify" }
		or { "ddcutil", "setvcp", "10", tostring(val), "--noverify" }
	noctalia.runAsync(argv, function(res)
		ddcInFlight = false
		if res.exitCode ~= 0 then
			statusMsg = "DDC/CI error"
			noctalia.log("ddcutil setvcp failed: " .. tostring(res.stderr))
			render()
		end
		if ddcPendingVal ~= nil then
			flushExternalBrightness()
		end
	end)
end

local function refreshOutputs(autoSelectFocused)
	local raw = noctalia.outputs() or {}
	monitors = {}
	local focusedName = (noctalia.focusedOutputName and noctalia.focusedOutputName()) or nil
	local hasExternal = false
	for _, o in ipairs(raw) do
		local m = {
			name = o.name,
			width = o.width or 1920,
			height = o.height or 1080,
			pixelWidth = o.pixelWidth or 0,
			pixelHeight = o.pixelHeight or 0,
			x = o.x or 0,
			y = o.y or 0,
			scale = o.scale or 1,
			scaleFactor = o.scaleFactor or o.scale or 1,
			focused = o.focused == true,
		}
		table.insert(monitors, m)
		if not focusedName and m.focused then focusedName = m.name end
		if isInternal(m.name) then
			local b = readInternalBrightness()
			if b then brightnessMap[m.name] = b end
		else
			hasExternal = true
		end
	end
	if hasExternal then
		detectDdcBuses()
	end

	table.sort(monitors, function(a, b)
		if a.x ~= b.x then return a.x < b.x end
		if a.y ~= b.y then return a.y < b.y end
		return a.name < b.name
	end)

	openOutput = focusedName or openOutput
	if autoSelectFocused and focusedName and findMonitor(focusedName) then
		selectedName = focusedName
	elseif not selectedName or not findMonitor(selectedName) then
		selectedName = focusedName or (monitors[1] and monitors[1].name)
	end

	noctalia.runAsync({ "umbriel", "outputs" }, function(res)
		if res.exitCode == 0 and res.stdout then
			modesMap = logic.parseOutputRates(res.stdout)
			render()
		end
	end)

	noctalia.runAsync({ "pgrep", "-ax", "wl-mirror" }, function(res)
		if res.exitCode == 0 and res.stdout and res.stdout ~= "" then
			mirrorActive = true
			mirrorSource = res.stdout:match("(%S+)%s*$")
		else
			mirrorActive = false
			mirrorSource = nil
		end
		render()
	end)
end

local function cloneMonitors()
	local copy = {}
	for i, m in ipairs(monitors) do
		local c = {}
		for k, v in pairs(m) do c[k] = v end
		copy[i] = c
	end
	return copy
end

local function saveConfig(updates, rollbackMonitors, recenter)
	local content, err = noctalia.readFile(CONFIG_PATH)
	if not content then
		noctalia.notifyError("Better Monitor Control", "Failed to read config.toml: " .. tostring(err))
		if rollbackMonitors then monitors = rollbackMonitors end
		render()
		return
	end

	local nextContent = logic.patchUmbrielConfig(content, updates)
	local ok, werr = noctalia.writeFile(TMP_CONFIG_PATH, nextContent)
	if not ok then
		noctalia.notifyError("Better Monitor Control", "Failed to write temp config: " .. tostring(werr))
		if rollbackMonitors then monitors = rollbackMonitors end
		render()
		return
	end

	busy = true
	statusMsg = "Applying..."
	render()

	noctalia.runAsync({ "umbriel", "config", "validate", "-c", TMP_CONFIG_PATH }, function(res)
		busy = false
		if res.exitCode == 0 then
			local rok, rerr = noctalia.renameFile(TMP_CONFIG_PATH, CONFIG_PATH)
			if rok then
				statusMsg = "Saved"
				-- Trigger reload explicitly in case atomic rename replaced the watched inode.
				noctalia.umbriel.action({ action = "config-reload" })
				if recenter then
					preserveSelectionOnOpen = true
					-- Re-open after compositor applies new logical size so floating panel re-centers.
					noctalia.runAsync({ "sh", "-c", "sleep 0.15 && noctalia msg panel-close 1kaye/better-monitor-control:panel && noctalia msg panel-open 1kaye/better-monitor-control:panel" })
				end
			else
				noctalia.removeFile(TMP_CONFIG_PATH)
				if rollbackMonitors then monitors = rollbackMonitors end
				statusMsg = "Save failed"
				noctalia.notifyError("Better Monitor Control", "Failed to replace config.toml: " .. tostring(rerr))
			end
		else
			noctalia.removeFile(TMP_CONFIG_PATH)
			if rollbackMonitors then monitors = rollbackMonitors end
			statusMsg = "Config rejected"
			noctalia.notifyError("Better Monitor Control", (res.stderr ~= "" and res.stderr) or "Config validation failed")
		end
		render()
	end)
end

local function applyScale(scale)
	local mon = findMonitor(selectedName)
	if not mon or busy then return end
	local snapshot = cloneMonitors()
	mon.scaleFactor = scale
	logic.repackAfterScale(monitors)

	local updates = {}
	for _, m in ipairs(monitors) do
		updates[m.name] = {
			scale = (m.name == mon.name) and scale or nil,
			position = { m.x, m.y },
		}
	end
	saveConfig(updates, snapshot, mon.name == openOutput)
end

local function applyRefreshRate(hz)
	local mon = findMonitor(selectedName)
	local info = mon and modesMap[mon.name]
	if not mon or not info or busy then return end
	local prevHz = info.currentHz
	info.currentHz = hz
	local modeStr = string.format("%s@%d", info.res, hz)
	saveConfig({ [mon.name] = { mode = modeStr } }, nil)
	-- Keep local state synced; if config fails, next refresh corrects it.
	if not prevHz then return end
end

local function pushBrightness(connector, val, isFinal)
	val = math.max(0, math.min(100, math.floor(val + 0.5)))
	brightnessMap[connector] = val
	render()

	if isInternal(connector) then
		if not isFinal then
			local now = os.clock()
			if now - lastBrightnessPush < 0.06 then return end
			lastBrightnessPush = now
		end
		noctalia.runAsync({ "noctalia", "msg", "brightness-set", connector, tostring(val) })
	else
		-- Coalesce DDC/CI writes: at most one ddcutil process in flight, always flushes latest value.
		ddcPendingConnector = connector
		ddcPendingVal = val
		flushExternalBrightness()
	end
end

local function restoreMirrorPositions(cb)
	local cmds = {}
	for _, m in ipairs(monitors) do
		table.insert(cmds, "umbriel config unset output." .. m.name .. ".position 2>/dev/null || true")
	end
	if #cmds == 0 then
		if cb then cb() end
		return
	end
	noctalia.runAsync({ "sh", "-c", table.concat(cmds, "; ") }, function()
		if cb then cb() end
	end)
end

local function buildFocusWarpCmd(srcName, monitorCount)
	-- Wait for wl-mirror to map, then temporarily enable cursor.follows_focus and cycle focus
	-- so BOTH keyboard focus and the physical mouse cursor warp onto srcName (never left trapped on target).
	local maxSteps = tostring(math.max(2, monitorCount + 1))
	return table.concat({
		"for i in 1 2 3 4 5 6 7 8 9 10 11 12; do umbriel windows | grep -q 'at.yrlf.wl_mirror' && break; sleep 0.1; done",
		"sleep 0.1",
		"umbriel config set input.cursor.follows_focus true",
		"umbriel msg output-focus-next",
		"for s in $(seq 1 " .. maxSteps .. "); do umbriel outputs | awk -v o='" .. srcName .. "' '$1==o{f=1;next} f && /Focused: yes/{exit 0} f && /Focused: no/{exit 1}' && break; umbriel msg output-focus-next; sleep 0.05; done",
		"sleep 0.05",
		"umbriel config unset input.cursor.follows_focus",
	}, "; ")
end

local function setDisplayMode(mode, explicitSource)
	if #monitors < 2 then return end
	if mode == "extend" then
		if not mirrorActive then return end
		mirrorActive = false
		mirrorSource = nil
		statusMsg = ""
		render()
		noctalia.runAsync({ "pkill", "-x", "wl-mirror" })
		restoreMirrorPositions(function()
			for _, m in ipairs(monitors) do
				noctalia.runAsync({ "umbriel", "msg", "workspace-switch", "--index", "1", "--output", m.name })
			end
		end)
		return
	end
	if mirrorActive and (not explicitSource or explicitSource == mirrorSource) then
		return
	end
	if not mirrorAvailable then
		noctalia.notifyError("Better Monitor Control", "wl-mirror is not installed")
		return
	end
	local src = findMonitor(explicitSource or selectedName)
	if not src then return end
	local targets = {}
	for _, m in ipairs(monitors) do
		if m.name ~= src.name then
			table.insert(targets, m.name)
		end
	end
	if #targets == 0 then return end

	mirrorActive = true
	mirrorSource = src.name
	statusMsg = ""
	render()
	panel.close()
	noctalia.runAsync({ "pkill", "-x", "wl-mirror" }, function()
		restoreMirrorPositions(function()
			local pending = #targets
			local monCount = #monitors
			for i, target in ipairs(targets) do
				local offset = tostring(10000 * i)
				-- Isolate mirrored target in logical space, switch it to its last workspace, then launch wl-mirror.
				noctalia.runAsync(
					{ "umbriel", "config", "set", "output." .. target .. ".position", "[" .. offset .. ", " .. offset .. "]" },
					function()
						noctalia.runAsync({ "umbriel", "msg", "workspace-switch", "--index", "5", "--output", target }, function()
							noctalia.runAsync({ "wl-mirror", "--fullscreen-output", target, src.name })
							pending = pending - 1
							if pending == 0 then
								noctalia.runAsync({ "sh", "-c", buildFocusWarpCmd(src.name, monCount) })
							end
						end)
					end
				)
			end
		end)
	end)
end

local function applyDrop(dragName, target)
	if busy or #monitors < 2 then return end
	local dir, anchorName = target:match("^([^|]+)|(.+)$")
	if not dir then return end

	if anchorName == "auto" then
		for _, m in ipairs(monitors) do
			if m.name ~= dragName then
				anchorName = m.name
				break
			end
		end
	end
	if not anchorName or anchorName == dragName then return end

	local snapshot = cloneMonitors()
	local keepMon = openOutput and findMonitor(openOutput)
	local keepX = keepMon and keepMon.x or nil
	local keepY = keepMon and keepMon.y or nil

	if not logic.placeRelative(monitors, dragName, anchorName, dir) then return end

	-- Keep the monitor holding this panel at its current global (x, y) so the cursor never jumps away.
	if keepMon and keepX and keepY then
		local dx = keepX - keepMon.x
		local dy = keepY - keepMon.y
		for _, m in ipairs(monitors) do
			m.x = m.x + dx
			m.y = m.y + dy
		end
	end

	local updates = {}
	for _, m in ipairs(monitors) do
		updates[m.name] = { position = { m.x, m.y } }
	end
	selectedName = dragName
	saveConfig(updates, snapshot, false)
end

-- Clean rectangular drop zone; `accepts` restricts drops to monitors that aren't already in that slot.
local function edgeDropZone(dir, horizontal, isVerticalLayout, acceptsList, rad)
	local w = horizontal and 124 or (isVerticalLayout and 76 or 44)
	local h = horizontal and 38 or 58
	return ui.dropZone({
		key = "edge-" .. dir,
		accepts = acceptsList,
		value = dir .. "|auto",
		onDrop = function(payload, val) applyDrop(payload, val) end,
		enabled = not busy and #acceptsList > 0,
		hitSlop = 28,
		radius = rad,
		width = w,
		height = h,
		minWidth = w,
		minHeight = h,
	}, {
		ui.spacer({ width = w, height = h }),
	})
end

local function buildMonitorTile(mon, otherDragTypes, rad)
	local isSel = (mon.name == selectedName)
	local lw, lh = logic.logicalSize(mon)

	local card = ui.dragSource({
		key = "drag-" .. mon.name,
		dragType = "mon-" .. mon.name,
		payload = mon.name,
		enabled = not busy and #monitors >= 2,
		liftFromLayout = true,
		grabCursor = #monitors >= 2,
		onClick = function()
			selectedName = mon.name
			render()
		end,
	}, {
		ui.column({
			width = 124,
			height = 58,
			padding = 6,
			gap = 2,
			radius = rad,
			fill = isSel and "primary_container" or "surface_container_highest",
			border = isSel and "primary" or "outline_variant",
			borderWidth = isSel and 2 or 1,
			align = "center",
			justify = "center",
		}, {
			ui.row({ gap = 5, align = "center" }, {
				ui.glyph({
					name = isInternal(mon.name) and "device-laptop" or "device-desktop",
					size = 14,
					color = isSel and "on_primary_container" or "on_surface",
				}),
				ui.label({
					text = mon.name,
					fontSize = 12,
					fontWeight = "bold",
					color = isSel and "on_primary_container" or "on_surface",
				}),
			}),
			ui.label({
				text = string.format("%dx%d · %gx", lw, lh, mon.scaleFactor),
				fontSize = 10,
				color = isSel and "on_primary_container" or "on_surface_variant",
			}),
		}),
	})

	return ui.dropZone({
		key = "swap-" .. mon.name,
		accepts = otherDragTypes,
		value = "swap|" .. mon.name,
		onDrop = function(payload, val) applyDrop(payload, val) end,
		enabled = not busy and #otherDragTypes > 0,
		radius = rad,
	}, { card })
end

render = function()
	local mon = findMonitor(selectedName)
	if not mon then
		panel.render(ui.column({ padding = 16, gap = 8 }, {
			ui.label({ text = "No monitors detected.", fontWeight = "bold" }),
		}))
		return
	end

	local tileRadius = scaledRadius(10)
	local canvasRadius = scaledRadius(12)

	-- 1. Monitor selector
	local monButtons = {}
	for _, m in ipairs(monitors) do
		local active = (m.name == mon.name)
		table.insert(monButtons, ui.button({
			key = "sel-" .. m.name,
			text = m.name,
			glyph = isInternal(m.name) and "device-laptop" or "device-desktop",
			glyphSize = 14,
			variant = active and "primary" or "outline",
			controlSize = "sm",
			flexGrow = 1,
			onClick = function()
				selectedName = m.name
				render()
			end,
		}))
	end

	-- 2. Scaling presets (5 buttons in 1 row)
	local scaleButtons = {}
	for _, s in ipairs(logic.SCALES) do
		local active = math.abs((mon.scaleFactor or 1) - s) < 0.02
		table.insert(scaleButtons, ui.button({
			key = "scale-" .. tostring(s),
			text = tostring(s) .. "x",
			variant = active and "primary" or "outline",
			controlSize = "sm",
			flexGrow = 1,
			enabled = not busy,
			onClick = function() applyScale(s) end,
		}))
	end

	-- 2b. Refresh rate presets (1 row matching scaling style)
	local rateInfo = modesMap[mon.name]
	local rateButtons = {}
	if rateInfo and #rateInfo.rates > 0 then
		for _, hz in ipairs(rateInfo.rates) do
			local active = (rateInfo.currentHz == hz)
			table.insert(rateButtons, ui.button({
				key = "hz-" .. mon.name .. "-" .. tostring(hz),
				text = tostring(hz) .. "Hz",
				variant = active and "primary" or "outline",
				controlSize = "sm",
				flexGrow = 1,
				enabled = not busy,
				onClick = function() applyRefreshRate(hz) end,
			}))
		end
	else
		table.insert(rateButtons, ui.label({
			text = "Loading refresh rates...",
			fontSize = 11,
			color = "on_surface_variant",
		}))
	end

	-- 3. Brightness slider
	local bVal = brightnessMap[mon.name] or 50
	local extMissingDdc = (not isInternal(mon.name)) and (not ddcAvailable)
	local brightnessChildren = {
		ui.row({ gap = 8, align = "center" }, {
			ui.glyph({ name = "sun", size = 15, color = "primary" }),
			ui.label({ text = "Brightness", fontSize = 12, fontWeight = "semibold" }),
			ui.spacer({ flexGrow = 1 }),
			ui.label({
				text = extMissingDdc and "Requires ddcutil" or (tostring(bVal) .. "%"),
				fontSize = 11,
				color = extMissingDdc and "error" or "on_surface_variant",
			}),
		}),
		ui.slider({
			key = "bright-" .. mon.name,
			min = 0,
			max = 100,
			step = 1,
			value = bVal,
			controlSize = "sm",
			enabled = not extMissingDdc,
			onChange = function(v)
				local n = tonumber(v)
				if n then pushBrightness(mon.name, n, false) end
			end,
			onDragEnd = function(v)
				local n = tonumber(v) or brightnessMap[mon.name]
				if n then pushBrightness(mon.name, n, true) end
			end,
		}),
	}

	-- 4. Adaptive layout canvas (interactive drag-and-drop in Extend, visual source->target link in Mirror)
	local layoutSubtitle
	local canvasChildren
	if mirrorActive and #monitors >= 2 then
		local srcMon = findMonitor(mirrorSource or mon.name)
		layoutSubtitle = "Mirroring " .. srcMon.name
		local lw, lh = logic.logicalSize(srcMon)
		local mirrorRow = {
			ui.column({
				key = "mirror-src-" .. srcMon.name,
				width = 128,
				height = 66,
				padding = 6,
				gap = 2,
				radius = tileRadius,
				fill = "primary_container",
				border = "primary",
				borderWidth = 2,
				align = "center",
				justify = "center",
				onClick = function()
					selectedName = srcMon.name
					render()
				end,
			}, {
				ui.row({ gap = 4, align = "center" }, {
					ui.glyph({
						name = isInternal(srcMon.name) and "device-laptop" or "device-desktop",
						size = 14,
						color = "on_primary_container",
					}),
					ui.label({
						text = srcMon.name,
						fontSize = 12,
						fontWeight = "bold",
						color = "on_primary_container",
					}),
				}),
				ui.label({
					text = string.format("%dx%d · %gx", lw, lh, srcMon.scaleFactor),
					fontSize = 10,
					color = "on_primary_container",
				}),
				ui.label({ text = "Source", fontSize = 9, color = "on_primary_container" }),
			}),
			ui.glyph({ name = "arrow-right", size = 18, color = "primary" }),
		}
		for _, m in ipairs(monitors) do
			if m.name ~= srcMon.name then
				table.insert(mirrorRow, ui.column({
					key = "mirror-dst-" .. m.name,
					width = 128,
					height = 66,
					padding = 6,
					gap = 2,
					radius = tileRadius,
					fill = "surface_container_highest",
					border = "primary",
					borderWidth = 1,
					align = "center",
					justify = "center",
					tooltip = "Click to mirror " .. m.name .. " instead",
					onClick = function()
						selectedName = m.name
						setDisplayMode("mirror", m.name)
					end,
				}, {
					ui.row({ gap = 4, align = "center" }, {
						ui.glyph({
							name = isInternal(m.name) and "device-laptop" or "device-desktop",
							size = 14,
							color = "on_surface",
						}),
						ui.label({
							text = m.name,
							fontSize = 12,
							fontWeight = "bold",
							color = "on_surface",
						}),
					}),
					ui.label({ text = "Mirrored", fontSize = 10, color = "primary" }),
				}))
			end
		end
		canvasChildren = {
			ui.row({ gap = 10, align = "center", justify = "center" }, mirrorRow),
		}
	else
		layoutSubtitle = #monitors >= 2 and "Drag a monitor to arrange" or "1 active monitor"
		local axis = logic.layoutAxis(monitors)
		local ordered = {}
		for i, m in ipairs(monitors) do ordered[i] = m end
		if axis == "vertical" then
			table.sort(ordered, function(a, b) return a.y < b.y end)
		else
			table.sort(ordered, function(a, b) return a.x < b.x end)
		end

		local tiles = {}
		local allTypes = {}
		for _, m in ipairs(ordered) do
			table.insert(allTypes, "mon-" .. m.name)
		end
		for _, m in ipairs(ordered) do
			local others = {}
			for _, o in ipairs(ordered) do
				if o.name ~= m.name then
					table.insert(others, "mon-" .. o.name)
				end
			end
			table.insert(tiles, buildMonitorTile(m, others, tileRadius))
		end
		local isVert = (axis == "vertical")
		local centerArrangement = isVert
			and ui.column({ gap = 6, align = "center" }, tiles)
			or ui.row({ gap = 6, align = "center" }, tiles)

		-- Only allow dropping into directions that actually change the dragged monitor's position.
		local firstType = ordered[1] and ("mon-" .. ordered[1].name)
		local lastType = ordered[#ordered] and ("mon-" .. ordered[#ordered].name)
		local topAccepts = isVert and (lastType and { lastType } or {}) or allTypes
		local bottomAccepts = isVert and (firstType and { firstType } or {}) or allTypes
		local leftAccepts = (not isVert) and (lastType and { lastType } or {}) or allTypes
		local rightAccepts = (not isVert) and (firstType and { firstType } or {}) or allTypes

		canvasChildren = (#monitors >= 2) and {
			edgeDropZone("top", true, isVert, topAccepts, tileRadius),
			ui.row({ gap = 6, align = "center", justify = "center" }, {
				edgeDropZone("left", false, isVert, leftAccepts, tileRadius),
				centerArrangement,
				edgeDropZone("right", false, isVert, rightAccepts, tileRadius),
			}),
			edgeDropZone("bottom", true, isVert, bottomAccepts, tileRadius),
		} or { centerArrangement }
	end

	panel.render(ui.column({ padding = 12, gap = 9 }, {
		ui.row({ align = "center", gap = 8 }, {
			ui.glyph({ name = "device-desktop", size = 16, color = "primary" }),
			ui.label({ text = "Better Monitor Control", fontSize = 14, fontWeight = "bold" }),
			ui.spacer({ flexGrow = 1 }),
			ui.label({ text = statusMsg, fontSize = 11, color = "on_surface_variant" }),
		}),

		ui.row({ gap = 6 }, monButtons),

		ui.column({ gap = 6 }, {
			ui.row({ align = "center" }, {
				ui.label({ text = "Scaling", fontSize = 12, fontWeight = "semibold" }),
				ui.spacer({ flexGrow = 1 }),
				ui.label({
					text = string.format("%s · %gx", mon.name, mon.scaleFactor),
					fontSize = 11,
					color = "on_surface_variant",
				}),
			}),
			ui.row({ gap = 6 }, scaleButtons),
		}),

		ui.column({ gap = 6 }, {
			ui.row({ align = "center" }, {
				ui.label({ text = "Refresh Rate", fontSize = 12, fontWeight = "semibold" }),
				ui.spacer({ flexGrow = 1 }),
				ui.label({
					text = rateInfo and string.format("%s · %dHz", mon.name, rateInfo.currentHz) or mon.name,
					fontSize = 11,
					color = "on_surface_variant",
				}),
			}),
			ui.row({ gap = 6 }, rateButtons),
		}),

		ui.separator({ thickness = 1 }),

		ui.column({ gap = 4 }, brightnessChildren),

		ui.separator({ thickness = 1 }),

		ui.column({ gap = 6 }, {
			ui.row({ align = "center" }, {
				ui.label({ text = "Layout", fontSize = 12, fontWeight = "semibold" }),
				ui.spacer({ flexGrow = 1 }),
				ui.label({
					text = layoutSubtitle,
					fontSize = 11,
					color = mirrorActive and "primary" or "on_surface_variant",
				}),
			}),
			ui.column({
				padding = 10,
				minHeight = mirrorActive and 116 or 196,
				gap = 6,
				radius = canvasRadius,
				fill = "surface_container",
				border = "outline_variant",
				borderWidth = 1,
				align = "center",
				justify = "center",
			}, canvasChildren),
			#monitors >= 2 and ui.row({ gap = 6 }, {
				ui.button({
					key = "mode-extend",
					text = "Extend",
					glyph = "columns",
					glyphSize = 14,
					variant = (not mirrorActive) and "primary" or "outline",
					controlSize = "sm",
					flexGrow = 1,
					onClick = function() setDisplayMode("extend") end,
				}),
				ui.button({
					key = "mode-mirror",
					text = "Mirror",
					glyph = "copy",
					glyphSize = 14,
					variant = mirrorActive and "primary" or "outline",
					controlSize = "sm",
					flexGrow = 1,
					enabled = mirrorAvailable,
					tooltip = "Mirror " .. mon.name .. " to other displays",
					onClick = function() setDisplayMode("mirror") end,
				}),
			}) or ui.spacer({ height = 1 }),
		}),
	}))
end

function onOpen()
	ddcAvailable = noctalia.commandExists("ddcutil")
	mirrorAvailable = noctalia.commandExists("wl-mirror")
	statusMsg = ""
	local autoSelect = not preserveSelectionOnOpen
	preserveSelectionOnOpen = false
	refreshOutputs(autoSelect)
	render()

	-- Event-driven live output updates while panel is open (0% CPU idle, no polling).
	if not outputSubId and noctalia.compositor and noctalia.compositor.subscribe then
		ignoreFirstSnapshot = true
		outputSubId = noctalia.compositor.subscribe({ events = { "outputs" } }, function(event)
			if event == "reset" or event == "error" then return end
			if ignoreFirstSnapshot then
				ignoreFirstSnapshot = false
				return
			end
			refreshOutputs(false)
			render()
		end)
	end
end

function onClose()
	if outputSubId and noctalia.compositor and noctalia.compositor.unsubscribe then
		noctalia.compositor.unsubscribe(outputSubId)
		outputSubId = nil
	end
end

function onIpc(event, payload)
	if event == "refresh" then
		refreshOutputs()
		render()
	elseif event == "select" and payload and payload ~= "" then
		selectedName = payload
		render()
	elseif event == "mode" and (payload == "mirror" or payload == "extend") then
		setDisplayMode(payload)
	elseif event == "brightness" and payload then
		local n = tonumber(payload)
		local mon = findMonitor(selectedName)
		if n and mon then
			pushBrightness(mon.name, n, true)
		end
	end
end
