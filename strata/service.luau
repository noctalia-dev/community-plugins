--!nonstrict
-- Strata control service: owns every strata CLI call.
-- Polls `strata status`, keeps the profile list fresh, discovers which saved
-- profile the running instance belongs to, and executes start/stop commands
-- queued by the widget/panel through noctalia.state (key "cmd").
--
-- Safety invariants:
--   * This plugin NEVER stops or starts an instance on its own; only explicit
--     user commands (widget click, panel button, IPC) trigger the CLI.
--   * A command is accepted only if it was written after this boot
--     (replay guard), so a stale queue entry can never fire twice.
--   * onExit does nothing: disabling the plugin must not take down a server.

local shared = require("./shared.luau")

local state = noctalia.state
local K = shared.K

local binary = nil
local busy = false
-- Time of the last cancel, so a start that was overtaken stays quiet.
local cancelledAt = 0
local pollMs = 5000
local defaultProfile = ""
local lastPollAt = 0
local lastProfileListAt = 0

local function readConfig()
	defaultProfile = noctalia.getConfig("default_profile") or ""
	local secs = tonumber(noctalia.getConfig("refresh_seconds")) or 5
	if secs < 2 then
		secs = 2
	elseif secs > 60 then
		secs = 60
	end
	pollMs = math.floor(secs) * 1000
end

local function setError(msg)
	state.set(K.error, msg)
end

local function clearError()
	state.set(K.error, nil)
end

local function publishSnapshot(ok, data, errMsg)
	state.set(K.snapshot, { ok = ok, data = data, error = errMsg, at = noctalia.nowMs() })
end

-- The name a launch preset was saved under (strata keeps its caps and spaces).
-- The profile id is the lower-case file name, so the two can differ; read the
-- file to get the name the CLI accepts.
local function readPresetName(slug)
	local body = noctalia.readFile(shared.configDir() .. "/launch-presets/" .. slug .. ".json")
	if type(body) ~= "string" or body == "" then
		return nil
	end
	local v = shared.decode(body)
	if type(v) == "table" and type(v.name) == "string" and v.name ~= "" then
		return v.name
	end
	return nil
end

-- Display names for the launch profiles, keyed by profile id.
local function publishPresetNames(ids)
	local names = {}
	for _, id in ipairs(ids) do
		if id:sub(1, 7) == "launch-" then
			local name = readPresetName(id:sub(8))
			if name then
				names[id] = name
			end
		end
	end
	state.set(K.presets, { ok = true, data = names, at = noctalia.nowMs() })
end

-- `strata profile list --output json` -> publish ids; onDone(ids) when ok.
local function listProfiles(onDone)
	if not binary then
		return
	end
	lastProfileListAt = noctalia.nowMs()
	noctalia.runAsync({ binary, "profile", "list", "--output", "json" }, function(res)
		if res.timedOut then
			state.set(K.profiles, { ok = false, error = "profile list timed out", at = noctalia.nowMs() })
			return
		end
		local v = shared.decode(res.stdout)
		local ids = nil
		if v and v.ok == true and type(v.profiles) == "table" then
			ids = {}
			for _, p in ipairs(v.profiles) do
				if type(p) == "table" and type(p.id) == "string" then
					ids[#ids + 1] = p.id
				end
			end
			state.set(K.profiles, { ok = true, data = ids, at = noctalia.nowMs() })
			publishPresetNames(ids)
			clearError()
		else
			state.set(
				K.profiles,
				{ ok = false, error = shared.errMessage(v, "profile list failed"), at = noctalia.nowMs() }
			)
		end
		if onDone and ids then
			onDone(ids)
		end
	end, 15000)
end

-- Match a running instance id against saved profiles (`runtime status --json`
-- reports instance_id only for the profile that owns the running instance).
-- Sequential on purpose: one CLI call at a time, cheap and predictable.
local function scanRunning(instanceId)
	listProfiles(function(profiles)
		local function try(i)
			if not binary then
				return
			end
			if i > #profiles then
				-- Up, but not one of our saved profiles (e.g. `strata serve`).
				state.set(K.running, { profile = nil, api_url = nil, instance_id = instanceId })
				return
			end
			noctalia.runAsync({ binary, "runtime", "status", "--profile", profiles[i], "--json" }, function(res)
				local v = res.timedOut and nil or shared.decode(res.stdout)
				if v and v.ok == true and v.instance_id == instanceId then
					state.set(K.running, { profile = profiles[i], api_url = v.api_url, instance_id = instanceId })
				else
					try(i + 1)
				end
			end, 10000)
		end
		try(1)
	end)
end

-- Refresh the running-profile association after every status poll.
local function discoverRunning()
	local snap = state.get(K.snapshot)
	local inst = (snap and snap.ok and snap.data and snap.data.instance) or nil
	if type(inst) ~= "table" or type(inst.id) ~= "string" then
		state.set(K.running, nil)
		return
	end
	local running = state.get(K.running)
	if running and running.instance_id == inst.id then
		return -- cached match is still current
	end
	scanRunning(inst.id)
end

local function pollStatus()
	if not binary then
		return
	end
	lastPollAt = noctalia.nowMs()
	noctalia.runAsync({ binary, "status", "--json" }, function(res)
		if res.timedOut then
			publishSnapshot(false, nil, "strata status timed out")
			return
		end
		local v = shared.decode(res.stdout)
		if not v then
			publishSnapshot(false, nil, "strata status: unreadable output")
			return
		end
		if v.ok == true and type(v.snapshot) == "table" then
			publishSnapshot(true, v.snapshot, nil)
			clearError()
			-- The model is up: the panel's loading bar is done.
			local inst = v.snapshot.instance
			if type(inst) == "table" and inst.state == "ready" then
				state.set(K.loading, nil)
			end
		else
			-- ok:false. Error code 3 = server unreachable, which is the normal
			-- "nothing running" state and must not be shown as an error.
			local code = (type(v.error) == "table") and v.error.code or nil
			if code == 3 then
				publishSnapshot(false, nil, nil)
				clearError()
			else
				publishSnapshot(false, nil, shared.errMessage(v, "status failed"))
			end
		end
		discoverRunning()
	end, 15000)
end

local function doStart(profile)
	if not binary then
		noctalia.notifyError("Strata", "strata binary not found (checked PATH and ~/.local/bin/strata)")
		return
	end
	busy = true
	state.set(K.busy, true)
	state.set(K.loading, { profile = profile, started_at = noctalia.nowMs() })
	noctalia.notify("Strata", "starting " .. profile .. "...")
	local startedAt = noctalia.nowMs()
	noctalia.runAsync({ binary, "runtime", "start", "--profile", profile, "--json" }, function(res)
		busy = false
		state.set(K.busy, false)
		-- A cancel overtook this start: the stop call reports the outcome.
		if cancelledAt > startedAt then
			pollStatus()
			return
		end
		local v = res.timedOut and nil or shared.decode(res.stdout)
		if res.timedOut then
			-- The CLI wait may expire while the server keeps loading; the next
			-- status poll reveals the true state.
			noctalia.notify("Strata", "start of " .. profile .. " did not finish in time; checking status...")
		elseif v and v.ok == true then
			noctalia.notify("Strata", profile .. " started")
		else
			local msg = shared.errMessage(v, res.stderr)
			noctalia.notifyError("Strata", "start " .. profile .. " failed: " .. msg)
			setError("start " .. profile .. " failed: " .. msg)
			state.set(K.loading, nil)
		end
		pollStatus()
	end, 60000)
end

-- Cancel a start that is still loading. `runtime stop` drains and stops the
-- instance the start created, so the model load ends and the memory is freed.
local function doCancel(profile)
	if not binary then
		noctalia.notifyError("Strata", "strata binary not found (checked PATH and ~/.local/bin/strata)")
		return
	end
	local loading = state.get(K.loading)
	local target = profile
	if type(target) ~= "string" or target == "" then
		target = (type(loading) == "table" and loading.profile) or nil
	end
	if type(target) ~= "string" then
		noctalia.notify("Strata", "no model is loading")
		return
	end
	cancelledAt = noctalia.nowMs()
	state.set(K.loading, nil)
	state.set(K.busy, true)
	noctalia.notify("Strata", "cancelling the load of " .. target .. "...")
	noctalia.runAsync({ binary, "runtime", "stop", "--profile", target, "--json" }, function(res)
		busy = false
		state.set(K.busy, false)
		local v = res.timedOut and nil or shared.decode(res.stdout)
		if res.timedOut then
			noctalia.notify("Strata", "cancel of " .. target .. " did not finish in time; checking status...")
		elseif v and v.ok == true then
			noctalia.notify("Strata", "stopped " .. target .. " while it was loading")
		else
			local msg = shared.errMessage(v, res.stderr)
			noctalia.notifyError("Strata", "cancel " .. target .. " failed: " .. msg)
			setError("cancel " .. target .. " failed: " .. msg)
		end
		pollStatus()
	end, 60000)
end

local function doStop(profile)
	if not binary then
		noctalia.notifyError("Strata", "strata binary not found (checked PATH and ~/.local/bin/strata)")
		return
	end
	busy = true
	state.set(K.busy, true)
	state.set(K.loading, nil)
	noctalia.notify("Strata", "stopping " .. profile .. " (drains active work first)...")
	noctalia.runAsync({ binary, "runtime", "stop", "--profile", profile, "--json" }, function(res)
		busy = false
		state.set(K.busy, false)
		local v = res.timedOut and nil or shared.decode(res.stdout)
		if res.timedOut then
			-- strata's default drain timeout (330s) exceeds the plugin's command
			-- timeout; the CLI may be cut off mid-drain. Poll reveals the truth.
			noctalia.notify("Strata", "stop of " .. profile .. " did not finish in time; checking status...")
		elseif v and v.ok == true then
			noctalia.notify("Strata", profile .. " stopped")
		else
			-- runtime_not_owned (exit 6): instance already gone or never owned.
			local msg = shared.errMessage(v, res.stderr)
			noctalia.notifyError("Strata", "stop " .. profile .. " failed: " .. msg)
			setError("stop " .. profile .. " failed: " .. msg)
		end
		pollStatus()
	end, 60000)
end

local function removeFile(path)
	local ok, removed = pcall(noctalia.removeFile, path)
	return ok and removed ~= false
end

-- A launch preset is a `launch-<slug>` profile plus the preset file it was made
-- from. `strata launch --delete-preset` removes the preset; the profile file is
-- removed here because `strata profile` has no delete subcommand. A plain
-- profile (app-1) only has the profile file.
local function doDelete(profileId)
	if type(profileId) ~= "string" or not profileId:match("^[%w][%w_%-]*$") then
		noctalia.notify("Strata", "that profile cannot be deleted from the panel")
		return
	end
	local running = state.get(K.running)
	local label = if profileId:sub(1, 7) == "launch-"
		then (readPresetName(profileId:sub(8)) or profileId:sub(8))
		else profileId
	if type(running) == "table" and running.profile == profileId then
		noctalia.notify("Strata", "stop " .. label .. " before you delete it")
		return
	end
	busy = true
	state.set(K.busy, true)
	clearError()

	-- The CLI matches the preset file name (lower-case slug), not the display
	-- name it prints, so pass the slug from the profile id.
	local slug, presetFile = nil, nil
	if profileId:sub(1, 7) == "launch-" then
		slug = profileId:sub(8)
		presetFile = shared.configDir() .. "/launch-presets/" .. slug .. ".json"
	end

	-- err == nil: the profile entry goes. err set: nothing is removed.
	local function finish(err)
		busy = false
		state.set(K.busy, false)
		if err then
			noctalia.notifyError("Strata", "delete " .. label .. " failed: " .. err)
			setError("delete " .. label .. " failed: " .. err)
			listProfiles()
			return
		end
		local gone = removeFile(shared.configDir() .. "/profiles/" .. profileId .. ".json")
		if presetFile then
			removeFile(presetFile) -- already gone when the CLI deleted it
		end
		if gone then
			noctalia.notify("Strata", "deleted " .. label)
		else
			noctalia.notify("Strata", "deleted " .. label .. "; its profile file was already gone")
		end
		listProfiles()
	end

	if slug == nil or presetFile == nil or not noctalia.fileExists(presetFile) then
		-- No preset file (a plain profile, or a preset already removed): only
		-- the profile entry is left to remove.
		finish(nil)
		return
	end
	if not binary then
		finish("strata binary not found (checked PATH and ~/.local/bin/strata)")
		return
	end
	noctalia.runAsync({ binary, "launch", "--delete-preset", slug }, function(res)
		if res.timedOut then
			finish("strata launch --delete-preset timed out")
			return
		end
		if (res.exitCode or 1) ~= 0 then
			local msg = (type(res.stderr) == "string" and res.stderr ~= "") and res.stderr or "delete failed"
			finish(msg)
			return
		end
		finish(nil)
	end, 20000)
end

local function handleCmd(cmd)
	if type(cmd) ~= "table" or type(cmd.at) ~= "number" then
		state.set(K.cmd, nil)
		return
	end
	-- Replay guard: state survives service restarts; drop commands issued
	-- before this boot so a stale click can never act twice.
	if cmd.at <= (state.get(K.startedAt) or 0) then
		state.set(K.cmd, nil)
		return
	end
	local action = cmd.action
	local profile = cmd.profile
	state.set(K.cmd, nil) -- consume
	-- Cancel is allowed while a start is in flight: that is its whole point.
	if action == "cancel" then
		doCancel(profile)
		return
	end
	if busy then
		noctalia.notify("Strata", "an operation is already in progress")
		return
	end
	if action == "refresh" then
		pollStatus()
		listProfiles()
		return
	end
	if action == "toggle" then
		local snap = state.get(K.snapshot)
		local inst = (snap and snap.ok and snap.data and snap.data.instance) or nil
		if type(inst) == "table" then
			local running = state.get(K.running)
			if running and type(running.profile) == "string" then
				doStop(running.profile)
			else
				noctalia.notify("Strata", "the running instance is not a saved profile; stop it from the terminal")
			end
		elseif defaultProfile ~= "" then
			doStart(defaultProfile)
		else
			noctalia.notify(
				"strata",
				"no default profile set: configure one in plugin settings, or start a profile from the panel"
			)
		end
		return
	end
	if action == "start" and type(profile) == "string" and profile ~= "" then
		doStart(profile)
		return
	end
	if action == "stop" and type(profile) == "string" and profile ~= "" then
		doStop(profile)
		return
	end
	if action == "delete" and type(profile) == "string" and profile ~= "" then
		doDelete(profile)
		return
	end
end

function update()
	local now = noctalia.nowMs()
	-- A start that never reports ready must not animate forever.
	local loading = state.get(K.loading)
	if type(loading) == "table" and type(loading.started_at) == "number" and now - loading.started_at > 900000 then
		state.set(K.loading, nil)
	end
	local cmd = state.get(K.cmd)
	if cmd then
		handleCmd(cmd)
	end
	if not busy and now - lastPollAt >= pollMs then
		pollStatus()
	end
	if now - lastProfileListAt > 60000 then
		listProfiles()
	end
end

function onIpc(event, payload)
	if event == "refresh" or event == "toggle" then
		handleCmd({ action = event, at = noctalia.nowMs() })
	elseif
		(event == "start" or event == "stop" or event == "cancel")
		and type(payload) == "string"
		and payload ~= ""
	then
		handleCmd({ action = event, profile = payload, at = noctalia.nowMs() })
	else
		noctalia.log("strata service: unknown IPC event " .. tostring(event))
	end
end

function onConfigChanged()
	readConfig()
end

-- Boot.
readConfig()
binary = shared.resolveStrata()
if not binary then
	local msg = "strata binary not found (checked PATH and ~/.local/bin/strata)"
	noctalia.notifyError("Strata", msg)
	noctalia.log("strata service: " .. msg)
	setError(msg)
end
state.set(K.startedAt, noctalia.nowMs())
noctalia.setUpdateInterval(1000)
pollStatus()
listProfiles()
