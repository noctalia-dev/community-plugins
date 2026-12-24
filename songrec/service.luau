--!nonstrict
-- SongRec control service: owns every `songrec` call.
--
-- One click runs `songrec recognize -j -d <device>` once. The CLI listens to the
-- chosen audio device for a few seconds and prints the Shazam metadata as JSON,
-- or prints nothing when it cannot match. This entry parses that JSON, downloads
-- the cover art, and keeps a small history that survives restarts.
--
-- Safety invariants:
--   * Nothing runs on its own: only an explicit user command starts a
--     recognition, so the plugin never listens to the microphone unasked.
--   * Only one recognition is in flight at a time.
--   * The history file and the cover images live in the plugin's own data dir.

local shared = require("./shared.luau")

local state = noctalia.state
local K = shared.K

local HISTORY_MAX = 20

local binary = nil
local busy = false
local savedDevice = ""
local timeoutSeconds = 20
local dataDir = nil

local function readConfig()
	local secs = tonumber(noctalia.getConfig("request_timeout")) or 20
	if secs < 5 then
		secs = 5
	elseif secs > 60 then
		secs = 60
	end
	timeoutSeconds = math.floor(secs)
end

local function setError(msg)
	state.set(K.error, msg)
end

local function historyPath()
	if not dataDir then
		return nil
	end
	return dataDir .. "/history.json"
end

-- The chosen audio input is stored next to the history: the panel's dropdown
-- writes it, and the service reads it again after a restart.
local function devicePath()
	if not dataDir then
		return nil
	end
	return dataDir .. "/device.json"
end

local function saveDevice(device)
	savedDevice = device
	state.set(K.device, device)
	local path = devicePath()
	local body = path and noctalia.json.encode({ device = device }, false)
	if path and body then
		noctalia.writeFile(path, body)
	end
end

local function loadDevice()
	local path = devicePath()
	if path and noctalia.fileExists(path) then
		local body = noctalia.readFile(path)
		local value = body and shared.decode(body) or nil
		if type(value) == "table" and type(value.device) == "string" then
			savedDevice = value.device
		end
	end
	state.set(K.device, savedDevice)
end

-- `songrec recognize --list-devices` prints its device list on stderr and then
-- keeps running, so the call is cut short and stderr is what gets parsed.
local function publishDevices()
	if not binary then
		state.set(K.devices, {})
		return
	end
	noctalia.runAsync({ binary, "recognize", "--list-devices" }, function(res)
		local list = {}
		local text = tostring(res.stderr or "")
		for line in text:gmatch("[^\n]+") do
			local id, desc = line:match("Available device:%s*(%S+)%s*%((.*)%)%s*$")
			if id then
				list[#list + 1] = { id = id, label = shared.clean(desc) }
			end
		end
		state.set(K.devices, list)
	end, 4000)
end

local function loadHistory()
	local path = historyPath()
	if not path or not noctalia.fileExists(path) then
		return
	end
	local body = noctalia.readFile(path)
	local list = body and shared.decode(body) or nil
	if type(list) == "table" then
		local clean = {}
		for _, item in ipairs(list) do
			if type(item) == "table" and type(item.title) == "string" then
				clean[#clean + 1] = item
			end
		end
		state.set(K.history, clean)
	end
end

local function saveHistory(list)
	local path = historyPath()
	if not path then
		return
	end
	-- An empty Lua table encodes as {}, so write the array form by hand.
	local body = (type(list) == "table" and #list == 0) and "[]" or noctalia.json.encode(list, false)
	if body then
		noctalia.writeFile(path, body)
	end
end

-- Covers of songs that left the history are deleted, so the data dir stays small.
local function pruneCovers(list)
	if not dataDir then
		return
	end
	local files = noctalia.listDir(dataDir)
	if type(files) ~= "table" then
		return
	end
	local keep = {}
	for _, item in ipairs(list) do
		if type(item) == "table" and type(item.cover_path) == "string" then
			keep[item.cover_path] = true
		end
	end
	for _, name in ipairs(files) do
		if type(name) == "string" then
			local path = name:find("/", 1, true) and name or (dataDir .. "/" .. name)
			local base = path:match("([^/]+)$") or ""
			if base:sub(1, 6) == "cover-" and not keep[path] then
				pcall(noctalia.removeFile, path)
			end
		end
	end
end

-- Newest first, no repeats of the same artist and title in a row.
local function pushHistory(entry)
	local list = state.get(K.history)
	local out = { entry }
	if type(list) == "table" then
		for _, item in ipairs(list) do
			-- The same song recognized again moves to the top, it does not repeat.
			if not (item.title == entry.title and item.artist == entry.artist) then
				out[#out + 1] = item
			end
		end
	end
	while #out > HISTORY_MAX do
		out[#out] = nil
	end
	state.set(K.history, out)
	saveHistory(out)
	pruneCovers(out)
end

-- Album name is nested in the Shazam sections, when the song has one.
local function albumFromTrack(track)
	if type(track) ~= "table" then
		return nil
	end
	local sections = track.sections
	if type(sections) ~= "table" then
		return nil
	end
	for _, section in ipairs(sections) do
		if type(section) == "table" and section.type == "SONG" and type(section.metadata) == "table" then
			for _, item in ipairs(section.metadata) do
				if type(item) == "table" and item.title == "Album" and type(item.text) == "string" then
					return shared.clean(item.text)
				end
			end
		end
	end
	return nil
end

local function buildResult(payload)
	local track = type(payload) == "table" and payload.track or nil
	if type(track) ~= "table" then
		return nil
	end
	local title = shared.clean(track.title)
	if title == "" then
		return nil
	end
	local images = type(track.images) == "table" and track.images or {}
	local genres = type(track.genres) == "table" and track.genres or {}
	return {
		title = title,
		artist = shared.clean(track.subtitle),
		album = albumFromTrack(track),
		genre = shared.clean(genres.primary),
		cover = type(images.coverart) == "string" and images.coverart or nil,
		cover_path = nil,
		url = type(track.url) == "string" and track.url or nil,
		tag = type(payload.tagid) == "string" and payload.tagid or nil,
		at = noctalia.nowMs(),
	}
end

-- Saved cover art is keyed by tag id, so a new song never shows the old image
-- while it downloads.
local function downloadCover(result, onDone)
	if not result.cover or not dataDir then
		onDone()
		return
	end
	local name = "cover-" .. (result.tag or tostring(result.at)) .. ".jpg"
	local path = dataDir .. "/" .. name
	if noctalia.fileExists(path) then
		result.cover_path = path
		onDone()
		return
	end
	noctalia.download(result.cover, path, function(ok)
		if ok then
			result.cover_path = path
		end
		onDone()
	end)
end

-- Without a chosen device, listen to the default output monitor (what the
-- speakers play), the same "Monitor of ..." choice the SongRec GUI offers.
local function resolveDevice(onDone)
	if savedDevice ~= "" then
		onDone(savedDevice)
		return
	end
	if not noctalia.commandExists("pactl") then
		onDone(nil)
		return
	end
	noctalia.runAsync({ "pactl", "get-default-sink" }, function(res)
		local sink = shared.clean(res.stdout)
		if (res.exitCode or 1) == 0 and sink ~= "" then
			onDone(sink .. ".monitor")
		else
			onDone(nil)
		end
	end, 5000)
end

local function finish(err, result)
	busy = false
	state.set(K.busy, false)
	if err then
		setError(err)
		noctalia.notifyError("SongRec", err)
		return
	end
	state.set(K.result, result)
	setError(nil)
	pushHistory(result)
	noctalia.notify("SongRec", shared.trackLabel(result))
end

local function runSongrec(device)
	local argv = { binary, "recognize", "-j" }
	if type(device) == "string" and device ~= "" then
		argv[#argv + 1] = "-d"
		argv[#argv + 1] = device
	end
	noctalia.runAsync(argv, function(res)
		if res.timedOut then
			finish("no match in " .. timeoutSeconds .. "s: the song is unknown or the audio is too quiet")
			return
		end
		local payload, decodeErr = shared.decode(res.stdout)
		if payload == nil then
			local hint = shared.clean(res.stderr)
			if hint == "" then
				hint = decodeErr or "SongRec returned no data"
			end
			finish("SongRec could not identify the song (" .. shared.short(hint, 90) .. ")")
			return
		end
		local result = buildResult(payload)
		if not result then
			finish("SongRec could not identify the song: no track in its answer")
			return
		end
		downloadCover(result, function()
			finish(nil, result)
		end)
	end, timeoutSeconds * 1000)
end

local function recognize()
	if busy then
		return
	end
	if not binary then
		setError("songrec not found: install the songrec package")
		noctalia.notifyError("SongRec", "songrec not found: install the songrec package")
		return
	end
	busy = true
	state.set(K.busy, true)
	setError(nil)
	resolveDevice(function(device)
		runSongrec(device)
	end)
end

local function handleCmd(cmd)
	if type(cmd) ~= "table" or type(cmd.at) ~= "number" then
		state.set(K.cmd, nil)
		return
	end
	-- Replay guard: state survives service restarts, so drop stale commands.
	if cmd.at <= (state.get(K.startedAt) or 0) then
		state.set(K.cmd, nil)
		return
	end
	local action = cmd.action
	local device = cmd.device
	state.set(K.cmd, nil) -- consume
	if action == "recognize" then
		recognize()
	elseif action == "clear" then
		state.set(K.history, {})
		saveHistory({})
		pruneCovers({})
	elseif action == "devices" then
		publishDevices()
	elseif action == "device" and type(device) == "string" then
		saveDevice(device)
		publishDevices()
	end
end

function update()
	local cmd = state.get(K.cmd)
	if cmd then
		handleCmd(cmd)
	end
end

function onIpc(event, payload)
	if event == "recognize" then
		handleCmd({ action = "recognize", at = noctalia.nowMs() })
	elseif event == "clear" then
		handleCmd({ action = "clear", at = noctalia.nowMs() })
	elseif event == "devices" then
		handleCmd({ action = "devices", at = noctalia.nowMs() })
	elseif event == "device" then
		handleCmd({ action = "device", device = payload, at = noctalia.nowMs() })
	else
		noctalia.log("songrec service: unknown IPC event " .. tostring(event))
	end
end

function onConfigChanged()
	readConfig()
end

-- Boot.
readConfig()
binary = shared.resolveSongrec()
dataDir = noctalia.pluginDataDir()
loadDevice()
loadHistory()
publishDevices()
state.set(K.startedAt, noctalia.nowMs())
state.set(K.history, state.get(K.history) or {})
noctalia.setUpdateInterval(500)
if not binary then
	noctalia.notifyError("SongRec", "songrec not found: install the songrec package")
	setError("songrec not found: install the songrec package")
end
