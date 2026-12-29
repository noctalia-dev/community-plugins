--!nonstrict
-- Lunar Workspaces background service
-- Listens to Hyprland or Niri through noctalia.compositor and publishes
-- workspace state for the bar widget:
--   {
--     compositor = "hyprland" | "niri",
--     workspaces = { ["1"] = entry, ... },         -- all workspaces
--     outputs = { ["DP-1"] = { ["1"] = entry } },  -- niri only, per monitor
--   }
--   entry = { focused, urgent, occupied, output, windows = { "firefox", ... } }
--
-- focused = active on its own monitor, not the globally focused workspace.

local STATE_KEY = "lunar_workspaces"
local RESYNC_MS = 60000

local compositorSetting = noctalia.getConfig("compositor") or "auto"
local backend = nil -- "hyprland" | "niri" | nil
local subscriptionId = nil
local lastPublished = nil

local loggedError = false
local function logOnce(msg)
	if not loggedError then
		noctalia.log("Lunar Workspaces: " .. msg)
		loggedError = true
	end
end

-- skip publishing if nothing changed (title changes fire a lot of events)
local function publish(state)
	local encoded = noctalia.json.encode(state)
	if encoded == lastPublished then
		return
	end
	lastPublished = encoded
	loggedError = false
	noctalia.state.set(STATE_KEY, state)
end

-- Shorten a window class/title. Don't cut in the middle of a UTF-8 char.
local MAX_LABEL_LEN = 24
local function shortLabel(s)
	if type(s) ~= "string" or s == "" then
		return nil
	end
	if #s <= MAX_LABEL_LEN then
		return s
	end
	local cut = MAX_LABEL_LEN - 1
	while cut > 0 do
		local b = s:byte(cut + 1)
		if not b or b < 0x80 or b >= 0xC0 then
			break
		end
		cut = cut - 1
	end
	return s:sub(1, cut) .. "…"
end

-- Merge entry into map[key]. Niri can have the same number on two monitors.
local function mergeEntry(map, key, entry)
	local existing = map[key]
	if not existing then
		map[key] = {
			focused = entry.focused,
			urgent = entry.urgent,
			occupied = entry.occupied,
			output = entry.output,
			windows = entry.windows and table.clone(entry.windows) or nil,
		}
		return
	end
	existing.focused = existing.focused or entry.focused
	existing.urgent = existing.urgent or entry.urgent
	existing.occupied = existing.occupied or entry.occupied
	if entry.focused then
		existing.output = entry.output
	end
	if entry.windows then
		existing.windows = existing.windows or {}
		for _, w in ipairs(entry.windows) do
			table.insert(existing.windows, w)
		end
	end
end

-- Hyprland
-- Hyprland events don't carry state, so we re-query hyprctl on each one.
-- hyprctl clients has no urgent field, so urgent windows are tracked from
-- the urgent>> event until the window gets focused or closed.

local hyprGeneration = 0
local hyprInFlight = false
local hyprPending = false
local hyprUrgent = {} -- [normalized address] = true

local function normalizeAddress(addr)
	if type(addr) ~= "string" then
		return nil
	end
	addr = addr:match("^%s*(.-)%s*$"):lower()
	return (addr:gsub("^0x", ""))
end

local function publishHyprland(workspaces, monitors, clients)
	local activeByMonitor = {}
	for _, m in ipairs(monitors) do
		if m.name and m.activeWorkspace and m.activeWorkspace.id then
			activeByMonitor[m.name] = m.activeWorkspace.id
		end
	end

	local urgentWs = {}
	local windowsByWs = {}
	local liveAddresses = {}
	for _, c in ipairs(clients) do
		local wsId = c.workspace and c.workspace.id
		local addr = normalizeAddress(c.address)
		if addr then
			liveAddresses[addr] = true
		end
		if wsId then
			if addr and hyprUrgent[addr] then
				urgentWs[wsId] = true
			end
			local label = shortLabel(c.class) or shortLabel(c.title)
			if label then
				windowsByWs[wsId] = windowsByWs[wsId] or {}
				table.insert(windowsByWs[wsId], label)
			end
		end
	end
	-- drop urgent windows that no longer exist (missed closewindow)
	for addr in pairs(hyprUrgent) do
		if not liveAddresses[addr] then
			hyprUrgent[addr] = nil
		end
	end

	local out = {}
	for _, ws in ipairs(workspaces) do
		-- skip special workspaces (negative ids)
		if type(ws.id) == "number" and ws.id > 0 then
			out[tostring(ws.id)] = {
				focused = ws.monitor ~= nil and activeByMonitor[ws.monitor] == ws.id,
				urgent = urgentWs[ws.id] == true,
				occupied = (ws.windows or 0) > 0,
				output = ws.monitor,
				windows = windowsByWs[ws.id],
			}
		end
	end
	publish({ compositor = "hyprland", workspaces = out })
end

-- Run the 3 hyprctl queries at once and publish when all are back.
-- If a refresh is asked for while one is running, do one more after it.
local refreshHyprland
function refreshHyprland()
	if hyprInFlight then
		hyprPending = true
		return
	end
	hyprInFlight = true
	hyprGeneration = hyprGeneration + 1
	local generation = hyprGeneration

	local results = {}
	local remaining = 3
	local failed = false

	local function finish()
		hyprInFlight = false
		if generation == hyprGeneration then
			if failed then
				logOnce("hyprctl query failed")
			else
				local ws = noctalia.json.decode(results.workspaces)
				local mons = noctalia.json.decode(results.monitors)
				local clients = noctalia.json.decode(results.clients)
				if type(ws) == "table" and type(mons) == "table" and type(clients) == "table" then
					publishHyprland(ws, mons, clients)
				else
					logOnce("invalid hyprctl JSON")
				end
			end
		end
		if hyprPending then
			hyprPending = false
			refreshHyprland()
		end
	end

	for _, what in ipairs({ "workspaces", "monitors", "clients" }) do
		local started = noctalia.runAsync({ "hyprctl", "-j", what }, function(result)
			if result.exitCode == 0 then
				results[what] = result.stdout
			else
				failed = true
			end
			remaining = remaining - 1
			if remaining == 0 then
				finish()
			end
		end, 3000)
		if not started then
			failed = true
			remaining = remaining - 1
			if remaining == 0 then
				finish()
			end
		end
	end
end

-- events that need a refresh (old and v2 names)
local hyprRefreshEvents = {
	workspace = true,
	workspacev2 = true,
	createworkspace = true,
	createworkspacev2 = true,
	destroyworkspace = true,
	destroyworkspacev2 = true,
	moveworkspace = true,
	moveworkspacev2 = true,
	renameworkspace = true,
	focusedmon = true,
	focusedmonv2 = true,
	openwindow = true,
	movewindow = true,
	movewindowv2 = true,
	monitoradded = true,
	monitoraddedv2 = true,
	monitorremoved = true,
	monitorremovedv2 = true,
}

local function onHyprlandEvent(event, data)
	if event == "reset" then
		-- connection was reset, hyprland won't resend anything
		hyprUrgent = {}
		refreshHyprland()
		return
	end
	local payload = type(data) == "string" and data or ""
	if event == "urgent" then
		local addr = normalizeAddress(payload)
		if addr and addr ~= "" then
			hyprUrgent[addr] = true
		end
		refreshHyprland()
	elseif event == "activewindowv2" or event == "closewindow" then
		local addr = normalizeAddress(payload:match("^([^,]*)"))
		if addr and hyprUrgent[addr] then
			hyprUrgent[addr] = nil
			if event == "activewindowv2" then
				refreshHyprland()
			end
		end
		if event == "closewindow" then
			refreshHyprland()
		end
	elseif hyprRefreshEvents[event] then
		refreshHyprland()
	end
end

-- Niri
-- Niri sends the full workspace/window list first, then only changes,
-- so we can keep everything in memory without running niri msg.

local niriWorkspaces = {} -- [id] = workspace object
local niriWindows = {} -- [id] = window object
local niriReady = false -- set after the first WorkspacesChanged

local function publishNiri()
	if not niriReady then
		return
	end

	local labelsByWs = {}
	local countByWs = {}
	-- sorted so the window list order doesn't jump around
	local windowIds = {}
	for id in pairs(niriWindows) do
		table.insert(windowIds, id)
	end
	table.sort(windowIds)
	for _, id in ipairs(windowIds) do
		local w = niriWindows[id]
		local wsId = w.workspace_id
		if wsId ~= nil then
			countByWs[wsId] = (countByWs[wsId] or 0) + 1
			local label = shortLabel(w.app_id) or shortLabel(w.title)
			if label then
				labelsByWs[wsId] = labelsByWs[wsId] or {}
				table.insert(labelsByWs[wsId], label)
			end
		end
	end

	local workspaceIds = {}
	for id in pairs(niriWorkspaces) do
		table.insert(workspaceIds, id)
	end
	table.sort(workspaceIds)

	local merged = {}
	local outputs = {}
	for _, id in ipairs(workspaceIds) do
		local ws = niriWorkspaces[id]
		local key = tostring(ws.idx or id)
		local entry = {
			focused = ws.is_active == true,
			urgent = ws.is_urgent == true,
			occupied = (countByWs[id] or 0) > 0 or ws.active_window_id ~= nil,
			output = ws.output,
			windows = labelsByWs[id],
		}
		mergeEntry(merged, key, entry)
		if type(ws.output) == "string" then
			outputs[ws.output] = outputs[ws.output] or {}
			mergeEntry(outputs[ws.output], key, entry)
		end
	end
	publish({ compositor = "niri", workspaces = merged, outputs = outputs })
end

local function niriReset()
	niriWorkspaces = {}
	niriWindows = {}
	niriReady = false
end

local function onNiriEvent(name, payload)
	if name == "reset" then
		-- niri sends everything again after reconnecting
		niriReset()
		return
	end
	if type(payload) ~= "table" then
		return
	end

	if name == "WorkspacesChanged" then
		niriWorkspaces = {}
		for _, ws in ipairs(payload.workspaces or {}) do
			if ws.id ~= nil then
				niriWorkspaces[ws.id] = ws
			end
		end
		niriReady = true
	elseif name == "WorkspaceActivated" then
		local target = niriWorkspaces[payload.id]
		if not target then
			return
		end
		for _, ws in pairs(niriWorkspaces) do
			if ws.output == target.output then
				ws.is_active = (ws.id == payload.id)
			end
			if payload.focused then
				ws.is_focused = (ws.id == payload.id)
			end
		end
	elseif name == "WorkspaceUrgencyChanged" then
		local ws = niriWorkspaces[payload.id]
		if ws then
			ws.is_urgent = payload.urgent == true
		end
	elseif name == "WorkspaceActiveWindowChanged" then
		local ws = niriWorkspaces[payload.workspace_id]
		if ws then
			ws.active_window_id = payload.active_window_id
		end
	elseif name == "WindowsChanged" then
		niriWindows = {}
		for _, w in ipairs(payload.windows or {}) do
			if w.id ~= nil then
				niriWindows[w.id] = w
			end
		end
	elseif name == "WindowOpenedOrChanged" then
		local w = payload.window
		if type(w) == "table" and w.id ~= nil then
			niriWindows[w.id] = w
		end
	elseif name == "WindowClosed" then
		niriWindows[payload.id] = nil
	else
		return
	end
	publishNiri()
end

-- Normally (name, payload). Also handle a raw JSON string or a
-- { Name = payload } table just in case.
local function dispatchNiri(event, data)
	if event == "reset" then
		onNiriEvent("reset", nil)
		return
	end
	if type(data) == "string" then
		data = noctalia.json.decode(data)
	end
	if type(data) ~= "table" then
		return
	end
	if type(event) == "string" and event ~= "" and data[event] == nil then
		onNiriEvent(event, data)
		return
	end
	for name, payload in pairs(data) do
		onNiriEvent(name, payload)
	end
end

-- Wiring

local function resolveBackend()
	local detected = noctalia.compositor.name()
	if compositorSetting == "hyprland" or compositorSetting == "niri" then
		if detected ~= compositorSetting and detected ~= "unknown" then
			noctalia.log(
				"Lunar Workspaces: compositor setting is '"
					.. compositorSetting
					.. "' but the session runs '"
					.. detected
					.. "'; using the setting"
			)
		end
		return compositorSetting
	end
	if detected == "hyprland" or detected == "niri" then
		return detected
	end
	return nil
end

local function stop()
	if subscriptionId ~= nil then
		noctalia.compositor.unsubscribe(subscriptionId)
		subscriptionId = nil
	end
	backend = nil
	hyprGeneration = hyprGeneration + 1 -- drop answers still in flight
	hyprUrgent = {}
	niriReset()
end

local function start()
	stop()
	backend = resolveBackend()
	if backend == nil then
		logOnce("no supported compositor detected (Hyprland or Niri required)")
		return
	end

	local handler = backend == "hyprland" and onHyprlandEvent or dispatchNiri
	subscriptionId = noctalia.compositor.subscribe(nil, function(event, data)
		handler(event, data)
	end)
	if subscriptionId == nil then
		logOnce("could not subscribe to " .. backend .. " events; retrying")
		backend = nil
		return
	end

	if backend == "hyprland" then
		refreshHyprland()
	end
end

start()

-- hyprland: resync every minute just in case
-- niri: only used to retry if subscribing failed
noctalia.setUpdateInterval(RESYNC_MS)

function update()
	if backend == nil or subscriptionId == nil then
		start()
	elseif backend == "hyprland" then
		refreshHyprland()
	end
end

function onConfigChanged()
	local newSetting = noctalia.getConfig("compositor") or "auto"
	if newSetting ~= compositorSetting then
		compositorSetting = newSetting
		start()
	end
end

function onOutputsChanged()
	if backend == "hyprland" then
		refreshHyprland()
	end
	-- niri already sends WorkspacesChanged for this
end
