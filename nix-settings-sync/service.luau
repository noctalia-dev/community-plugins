--!nonstrict
-- Service: mirrors the GUI layer into the configured Nix file whenever settings.toml
-- changes, and on request (control-center tile, panel, IPC). With `sync` on it also goes
-- the other way: a Nix file changed from outside (a git pull) is written into
-- settings.toml. Publishes a status snapshot for the tile and panel. The processes it
-- runs are `nix-instantiate` (to check the file it writes, to read the file it imports)
-- and `noctalia config validate` on a settings.toml it is about to put in place.

local exporter = require("./lib/export.luau")
local importer = require("./lib/import.luau")

local STATUS_KEY = "nix_settings_sync.status"
local COMMAND_KEY = "nix_settings_sync.command"

-- The settings both sides last agreed on, kept in the plugin's data dir. Comparing the
-- GUI layer and the Nix file against it tells which of the two changed.
local BASE_NAME = "base.nix"

local lastSignature = nil
-- "export" or "import" for the next job, whatever the comparison says.
local forceNext = nil
local conflictNotified = false

-- A failed job is tried again on its own: after 5 s, then doubling up to 5 min, so a
-- passing hiccup (a slow or busy system while Noctalia reloads its plugins) heals without
-- a settings change. Only the first failure of a streak notifies; a manual run always does.
local RETRY_FIRST = 5
local RETRY_MAX = 300
local failures = 0
local retryAt = nil

-- Stripping rewrites settings.toml. When something keeps putting a stripped key back,
-- this stops after STRIP_MAX rewrites in STRIP_WINDOW seconds and reports it instead.
local STRIP_WINDOW = 30
local STRIP_MAX = 3
local strips = {}

noctalia.setUpdateInterval(2000)

local function config()
	return {
		target = noctalia.getConfig("target_path"),
		sync = noctalia.getConfig("sync") == true,
		localKeys = noctalia.getConfig("local_keys"),
		stripKeys = noctalia.getConfig("strip_keys"),
	}
end

-- What update() compares: settings.toml, the target file and the configured path.
local function signature(sourceSignature, target)
	return sourceSignature .. "|" .. exporter.signature(exporter.targetPath(target)) .. "|" .. tostring(target)
end

local function basePath()
	local dir = noctalia.pluginDataDir()
	return dir and (dir .. "/" .. BASE_NAME)
end

local function readBase()
	local path = basePath()
	if path and noctalia.fileExists(path) then
		return (noctalia.readFile(path))
	end
	return nil
end

local function writeBase(settings)
	local path = basePath()
	if path and settings and readBase() ~= settings then
		noctalia.writeFile(path, settings)
	end
end

local function publish(plan, err, state, pending)
	if pending == nil then
		pending = plan ~= nil and plan.content ~= plan.current
	end
	noctalia.state.set(STATUS_KEY, {
		pending = pending,
		target = plan and plan.target or "",
		values = plan and plan.stats.values or 0,
		error = err or "",
		state = state or "",
	})
end

local function succeeded()
	failures = 0
	retryAt = nil
end

local function failed(err, manual)
	failures += 1
	retryAt = os.time() + math.min(RETRY_FIRST * 2 ^ (failures - 1), RETRY_MAX)
	noctalia.log(`nix-settings-sync: failed (attempt {failures}): {err}`)
	if manual or failures == 1 then
		noctalia.notifyError(noctalia.tr("notify.failed_title"), err)
	end
end

local function stripLooping()
	local now = os.time()
	local recent = {}
	for _, at in strips do
		if now - at < STRIP_WINDOW then
			table.insert(recent, at)
		end
	end
	strips = recent
	if #strips >= STRIP_MAX then
		return true
	end
	table.insert(strips, now)
	return false
end

-- Building the file (parse settings.toml, render Nix) takes well over 10 ms of Noctalia's
-- 25 ms budget per callback, more on a busy system. A job runs in a coroutine that yields
-- after SLICE seconds, so each update() does a share of it; the update interval drops to
-- FAST_INTERVAL until the job is done.
local SLICE = 0.006
local IDLE_INTERVAL = 2000
local FAST_INTERVAL = 50
local job = nil
local sliceEnd = 0

local function checkpoint()
	if os.clock() > sliceEnd then
		coroutine.yield()
	end
end

-- Runs a callback-style operation from inside the job: `start(done)` starts it, and the
-- job yields until `done` was called. Returns what `done` received, or nil when the
-- operation could not be started.
local function await(start)
	local finished, result = false, nil
	local started = start(function(...)
		result = table.pack(...)
		finished = true
	end)
	if started == false and not finished then
		return nil
	end
	while not finished do
		coroutine.yield()
	end
	return table.unpack(result, 1, result.n)
end

-- What to do with a built plan: "export", "import", "none" or "conflict".
local function decide(plan, sync, base, force)
	if force == "import" then
		return "import"
	end
	local differs = plan.content ~= plan.current
	if force == "export" or not sync or plan.current == nil then
		return differs and "export" or "none"
	end
	local remote = exporter.settingsOf(plan.current)
	if remote == plan.settings then
		return differs and "export" or "none"
	elseif remote == nil then
		-- Not the shape this plugin writes; nix-instantiate tells whether it is usable.
		return "import"
	elseif remote == base then
		return "export"
	elseif plan.settings == base then
		return "import"
	end
	return "conflict"
end

-- The job. Returns what finish() needs: { plan, err, state, again, signed, ... }.
local function run(current)
	local cfg = current.cfg
	local plan, err = exporter.plan(cfg, checkpoint)
	if not plan then
		return { err = err }
	end

	if plan.stats.stripped > 0 then
		if stripLooping() then
			return { plan = plan, err = noctalia.tr("errors.strip_loop") }
		end
		local ok, stripErr, changed = importer.strip(cfg, current.source, checkpoint, await)
		if not ok and not changed then
			return { plan = plan, err = stripErr }
		end
		return { plan = plan, again = true }
	end

	local action = decide(plan, cfg.sync, readBase(), current.force)
	if action == "none" then
		writeBase(plan.settings)
		return { plan = plan, state = "synced", unchanged = true }
	elseif action == "export" then
		local ok, writeErr = await(function(done)
			return exporter.write(plan, done)
		end)
		if not ok then
			return { err = writeErr }
		end
		plan.current = plan.content
		writeBase(plan.settings)
		return { plan = plan, state = "exported", exported = true, signed = true }
	elseif action == "import" then
		if plan.current == nil then
			return { plan = plan, err = noctalia.tr("errors.no_file", { path = plan.target }) }
		end
		local remote = exporter.settingsOf(plan.current)
		local ok, importErr, changed = importer.import(cfg, plan.target, current.source, checkpoint, await)
		if changed then
			return { plan = plan, again = true }
		elseif not ok then
			return { plan = plan, err = importErr }
		end
		if remote then
			writeBase(remote)
		else
			-- Rewrite the file in this plugin's own shape, so the two can be compared.
			forceNext = "export"
		end
		return { plan = plan, state = "imported", imported = true, again = true }
	end
	return { plan = plan, state = "conflict" }
end

local function finish(outcome, done)
	local manual = done.manual
	if outcome.signed then
		-- The target now holds this content: remember its new signature, so update() does
		-- not build the file again only to find it unchanged. A settings.toml changed since
		-- the job started still differs from `source` and starts a new job.
		lastSignature = signature(done.source, done.cfg.target)
	end
	if outcome.again then
		lastSignature = nil
	end
	if outcome.err then
		publish(outcome.plan, outcome.err, "error")
		failed(outcome.err, manual)
		return
	end
	succeeded()

	local plan = outcome.plan
	if outcome.state ~= "conflict" then
		conflictNotified = false
	end
	publish(plan, nil, outcome.state, if outcome.imported then false else nil)

	if outcome.imported then
		noctalia.notify(noctalia.tr("notify.imported_title"), noctalia.tr("notify.imported_body", { path = plan.target }))
	elseif outcome.state == "conflict" then
		if manual or not conflictNotified then
			conflictNotified = true
			noctalia.notifyError(noctalia.tr("notify.conflict_title"), noctalia.tr("notify.conflict_body", { path = plan.target }))
		end
	elseif manual and outcome.exported then
		noctalia.notify(
			noctalia.tr("notify.done_title"),
			noctalia.trp("notify.done_body", plan.stats.values, { path = plan.target })
		)
	elseif manual and outcome.unchanged then
		noctalia.notify(noctalia.tr("notify.unchanged_title"), noctalia.tr("notify.unchanged_body", { path = plan.target }))
	end
end

local function step()
	sliceEnd = os.clock() + SLICE
	local ok, outcome = coroutine.resume(job.co, job)
	if coroutine.status(job.co) ~= "dead" then
		return
	end
	local done = job
	job = nil
	if not ok or type(outcome) ~= "table" then
		outcome = { err = tostring(outcome) }
	end
	finish(outcome, done)
end

-- Starts a job; a request while one runs marks it manual and queues its `force`.
local function start(manual, force)
	if job then
		job.manual = job.manual or manual
		forceNext = force or forceNext
		return
	end
	force = force or forceNext
	forceNext = nil
	job = {
		manual = manual,
		force = force,
		cfg = config(),
		source = exporter.signature(exporter.settingsPath()),
		co = coroutine.create(run),
	}
	step()
	noctalia.setUpdateInterval(job and FAST_INTERVAL or IDLE_INTERVAL)
end

function update()
	if job then
		step()
	else
		local cfg = config()
		local current = signature(exporter.signature(exporter.settingsPath()), cfg.target)
		if current ~= lastSignature then
			lastSignature = current
			start(false)
		elseif forceNext ~= nil then
			start(false)
		elseif retryAt ~= nil and os.time() >= retryAt then
			retryAt = nil
			start(false)
		end
	end
	noctalia.setUpdateInterval(job and FAST_INTERVAL or IDLE_INTERVAL)
end

function onConfigChanged()
	lastSignature = nil
	strips = {}
	update()
end

function onIpc(event, _payload)
	if event == "export" or event == "import" then
		start(true, event)
	end
end

noctalia.state.watch(COMMAND_KEY, function(value)
	if type(value) == "table" then
		onIpc(value.action, nil)
	end
end)

update()
