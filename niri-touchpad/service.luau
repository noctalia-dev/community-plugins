--!nonstrict
-- Headless service and the plugin's only writer. It applies requests one at a
-- time, from the panel and the tile (via noctalia.state) and from IPC, e.g. a
-- niri keybind:
--   noctalia msg plugin mountaindave27/niri-touchpad:service all toggle
-- Nothing runs in the background: the service only reacts to requests.

local touchpad = require("./touchpad.luau")

local queue = {}
local running = false
local startedAt = 0

-- A job that has not finished after this many seconds is considered lost
-- (for example its niri validate callback never came back) and no longer
-- blocks the queue. Checked when the next request arrives; nothing polls.
local STALE_SECONDS = 20

local TOGGLES = { toggle = true, enable = true, disable = true }

local function dispatch(job, done)
	if job.op == "toggle" then
		touchpad.opToggle(nil, done)
	elseif job.op == "enable" then
		touchpad.opToggle(true, done)
	elseif job.op == "disable" then
		touchpad.opToggle(false, done)
	elseif job.op == "flag" then
		local known = false
		for _, k in ipairs(touchpad.FLAGS) do
			if k == job.a then
				known = true
			end
		end
		if known then
			touchpad.opFlag(job.a, job.b == "on", done)
		else
			done(false, "unknown option " .. tostring(job.a))
		end
	elseif job.op == "speed" then
		-- Whole percent from the panel (-100..100).
		local v = touchpad.parseNumber(job.a or "")
		if v then
			touchpad.opSpeed(v / 100, done)
		else
			done(false, "invalid speed " .. tostring(job.a))
		end
	elseif job.op == "refresh" then
		touchpad.publish()
		done(true)
	else
		done(false, "unknown request " .. tostring(job.op))
	end
end

local runNext

local function runJob(job)
	running = true
	startedAt = os.time()
	local finished = false
	local function done(ok, err)
		if finished then
			return
		end
		finished = true
		running = false
		local msg = ok and "" or tostring(err or "")
		if job.id then
			noctalia.state.set(touchpad.KEY_RESULT, job.id .. "\t" .. msg)
		end
		-- The panel shows its own errors; everything else (tile, IPC) gets a
		-- notification so a failure is never silent.
		if not ok and msg ~= "" and (job.id == nil or TOGGLES[job.op]) then
			noctalia.notify(noctalia.tr("name"), msg)
		end
		runNext()
	end
	local ok, e = pcall(dispatch, job, done)
	if not ok then
		done(false, tostring(e))
	end
end

runNext = function()
	if running and os.time() - startedAt > STALE_SECONDS then
		running = false
	end
	if running or #queue == 0 then
		return
	end
	runJob(table.remove(queue, 1))
end

local function enqueue(job)
	table.insert(queue, job)
	runNext()
end

noctalia.state.watch(touchpad.KEY_REQUEST, function(value)
	local r = touchpad.parseRequest(value)
	if not r then
		return
	end
	-- Do the work outside the watch callback, which runs under a tight budget.
	-- An async read of the config (no process is started) calls back once the
	-- watch callback has returned.
	local queued = noctalia.readFileAsync(touchpad.configPath(), function()
		enqueue(r)
	end)
	if not queued then
		enqueue(r)
	end
end)

function onIpc(event, _payload)
	enqueue({ op = event })
end

touchpad.cleanup()
touchpad.publish()
