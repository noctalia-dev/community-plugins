--!nonstrict
-- Update check backend. Runs scripts/check.sh, which asks `nix flake update`
-- for the lock file it would write (into the plugin data directory, flake.lock
-- stays untouched), evaluates the package list with the current and the new
-- lock, and lists pending Flatpak updates. The service compares the results
-- and publishes one snapshot for widget and panel.
--
-- Nothing is installed or switched here; the update command from the
-- settings does that in a terminal, under the user's eyes.

local diff = require("./lib/diff.luau")
local view = require("./lib/view.luau")

local RESULT_KEY = "nixos_updates"
local SYSTEM_KEY = "nixos_updates_system"
local COMMAND_KEY = "nixos_updates_command"
-- A check that has not finished after this long is given up (the stream has
-- no exit callback, so a killed script would otherwise block every check).
-- Longer than check.sh can run (its calls have time limits, 85 minutes in all),
-- so no two runs overlap; plugins cannot stop a stream themselves.
local STALE_RUN_S = 90 * 60
-- The same for the download estimate (estimate.sh: 16 minutes at most).
local STALE_ESTIMATE_S = 20 * 60
-- Wait this long after flake.lock or a Flatpak installation changed before
-- checking again, so an update in progress can finish.
local SETTLE_S = 20
-- After a failed check (no network yet, for instance) try again this soon
-- instead of showing the error until the next regular check; after each further
-- failure in a row wait twice as long, up to the regular interval.
local RETRY_S = 15 * 60

local result = {}
local running = false
local runStarted = 0
-- Each run's stream callback carries its id; lines from a run that was given
-- up are ignored, so a late "done" cannot overwrite a newer result.
local runId = 0
local estimating = false
local estimateStarted = 0
local estimateId = 0
local step = ""
local errors = {}
local changedAt = 0
-- stamps() and checkSettings() from when the running check started, so a change
-- while it runs makes the next one due.
local runStamps = {}
local runSettings = ""

local function config(key, fallback)
	local value = noctalia.getConfig(key)
	if value == nil then
		return fallback
	end
	return value
end

local function dataDir()
	return noctalia.pluginDataDir()
end

local function resultFile()
	local dir = dataDir()
	return dir ~= nil and (dir .. "/result.json") or nil
end

local function flakeDir()
	local dir = noctalia.string.trim(tostring(config("flake_dir", "")))
	if dir == "" then
		return ""
	end
	return (noctalia.expandPath(dir):gsub("/+$", ""))
end

-- "path" only when the user asked for it: path:<dir> copies the whole
-- directory, untracked files included, to the world-readable Nix store.
local function refMode()
	return config("flake_as_path", false) == true and "path" or "git"
end

local function homeConfiguration()
	return noctalia.string.trim(tostring(config("home_configuration", "")))
end

-- Only ever the path: the token stays in its file, and settings may be exported.
local function tokenFile()
	local path = noctalia.string.trim(tostring(config("github_token_file", "")))
	return path ~= "" and noctalia.expandPath(path) or ""
end

-- Nix reads the directory as a flake reference: anything but an absolute path
-- without ? and # would mean another flake (a registry name, a URL parameter).
local function validFlakeDir(dir)
	return dir:sub(1, 1) == "/" and dir:find("[%?#%c]") == nil
end

local function readJson(path)
	if not noctalia.fileExists(path) then
		return nil
	end
	return noctalia.json.decode(noctalia.readFile(path) or "")
end

local function mtime(path)
	-- Whole seconds: the fraction does not survive the way through result.json,
	-- and every restart would look like a change.
	local info = noctalia.fileInfo(path)
	return info ~= nil and math.floor(info.mtime) or 0
end

-- Files that change when the user updates: the flake's lock, tack's lock and
-- Flatpak's per-installation change marker.
local function stamps()
	return {
		lock = flakeDir() ~= "" and mtime(flakeDir() .. "/flake.lock") or 0,
		pins = flakeDir() ~= "" and mtime(flakeDir() .. "/.tack/pins.lock.json") or 0,
		flatpakSystem = mtime("/var/lib/flatpak/.changed"),
		flatpakUser = mtime(noctalia.expandPath("~/.local/share/flatpak/.changed")),
	}
end

-- The settings a check depends on: when one changed, the last result answers
-- another question and a new check is due.
local function checkSettings()
	local parts = {
		flakeDir(),
		noctalia.string.trim(tostring(config("nixos_configuration", ""))),
		tostring(config("check_packages", true)),
		tostring(config("check_flatpak", true)),
		tokenFile(),
		homeConfiguration(),
		refMode(),
	}
	for _, name in ipairs(config("ignored_inputs", {})) do
		table.insert(parts, tostring(name))
	end
	return table.concat(parts, "\n")
end

local function publish()
	result.running = running
	result.estimating = estimating
	result.step = step
	result.count = diff.pendingCount(result)
	result.hasUpdateCommand = noctalia.string.trim(tostring(config("update_command", ""))) ~= ""
	result.hasCleanupButton = config("cleanup_button", true) == true
	noctalia.state.set(RESULT_KEY, result)
end

local function save()
	local path = resultFile()
	if path ~= nil then
		noctalia.writeFile(path, noctalia.json.encode(result))
	end
end

-- Keys of everything pending, to notify only about updates not seen before.
local function updateKeys(r)
	local keys = {}
	for _, row in ipairs(r.inputs or {}) do
		table.insert(keys, "input:" .. row.name .. ":" .. row.newRev)
	end
	for _, row in ipairs(r.packages or {}) do
		table.insert(keys, "pkg:" .. row.name .. ":" .. row.new)
	end
	for _, row in ipairs(r.flatpak or {}) do
		table.insert(keys, "flatpak:" .. row.installation .. ":" .. row.app .. ":" .. row.branch .. ":" .. row.new)
	end
	return keys
end

local function notifyNew(previous)
	local known = {}
	for _, key in ipairs(previous or {}) do
		known[key] = true
	end
	local fresh = false
	for _, key in ipairs(result.keys) do
		if not known[key] then
			fresh = true
		end
	end
	if fresh and result.count > 0 and config("notify", true) == true then
		noctalia.notify(noctalia.tr("notify.title"), noctalia.trp("notify.body", result.count))
	end
end

local function stepError(name, message)
	if name == "lock" and message == "no-lock" then
		return noctalia.tr("errors.no_lock", { dir = flakeDir() })
	elseif name == "lock" and (message == "rate-limit" or message == "stale" or message == "bad-token") then
		return noctalia.tr("errors.lock_" .. message:gsub("%-", "_"))
	elseif name == "tack" and message == "missing" then
		return noctalia.tr("errors.tack_missing", { dir = flakeDir() })
	elseif name == "size" and message == "no-lock" then
		return noctalia.tr("errors.estimate_no_lock")
	elseif message:match("^untracked ") ~= nil then
		return noctalia.tr("errors.untracked", { file = message:match("^untracked (.*)$"), dir = flakeDir() })
	elseif name == "token" then
		return noctalia.tr("errors.token_" .. message:gsub("%-", "_"), { path = tokenFile() })
	end
	return noctalia.tr("errors.step_failed", { step = noctalia.tr("steps." .. name), message = message })
end

-- The updated locks of the last check as estimate.sh records them in
-- estimate.lock: new.lock, then tack's pins-new.lock.json, each if there.
local function updatedLocks(dir)
	return (noctalia.readFile(dir .. "/new.lock") or "") .. (noctalia.readFile(dir .. "/pins-new.lock.json") or "")
end

-- Whether the last check wrote a lock that differs from the flake's own, i.e.
-- there is something to estimate.
local function updatePending(dir)
	local function differs(current, updated)
		local new = noctalia.readFile(updated)
		return new ~= nil and new ~= noctalia.readFile(current)
	end
	return differs(flakeDir() .. "/flake.lock", dir .. "/new.lock")
		or differs(flakeDir() .. "/.tack/pins.lock.json", dir .. "/pins-new.lock.json")
end

-- Replaces the result with what this run found. What a failed step could not
-- find keeps its last known list: a network hiccup must not empty the panel or
-- announce the same updates again afterwards.
local function collect()
	local dir = dataDir()
	local previous = result
	local previousKeys = result.keys
	local sameFlake = previous.flakeDir == flakeDir()
	local fresh = {
		checkedAt = os.time(),
		flakeDir = flakeDir(),
		errors = errors,
		stamps = runStamps,
		settings = runSettings,
		updatePending = flakeDir() ~= "" and updatePending(dir),
	}
	if view.incomplete(fresh) then
		fresh.failures = (previous.settings == runSettings and tonumber(previous.failures) or 0) + 1
	end

	local failed = {}
	for _, e in ipairs(errors) do
		failed[e.step] = true
	end

	if flakeDir() ~= "" then
		-- Flake inputs and tack pins separately: what one kind could not ask
		-- for new revisions keeps its rows from the last result.
		local ignored = config("ignored_inputs", {})
		local inputs, pins
		if failed.lock then
			inputs = sameFlake and diff.inputsOfKind(previous.inputs, false) or nil
		else
			inputs = diff.inputs(readJson(flakeDir() .. "/flake.lock"), readJson(dir .. "/new.lock"), ignored)
		end
		if failed.tack then
			pins = sameFlake and diff.inputsOfKind(previous.inputs, true) or nil
		else
			pins = diff.pins(readJson(flakeDir() .. "/.tack/pins.lock.json"), readJson(dir .. "/pins-new.lock.json"), ignored)
		end
		fresh.inputs = diff.mergeInputs(inputs, pins)
	end
	if flakeDir() ~= "" and not failed.lock and not failed.tack then
		if config("check_packages", true) == true and not failed["eval-old"] and not failed["eval-new"] then
			local oldPkgs = readJson(dir .. "/packages-old.json")
			local newPkgs = readJson(dir .. "/packages-new.json")
			-- A standalone Home Manager configuration counts as more packages;
			-- if it failed, both sides go without it.
			if homeConfiguration() ~= "" and not failed.home and oldPkgs ~= nil and newPkgs ~= nil then
				oldPkgs = diff.concat(oldPkgs, readJson(dir .. "/home-old.json"))
				newPkgs = diff.concat(newPkgs, readJson(dir .. "/home-new.json"))
			end
			if oldPkgs ~= nil and newPkgs ~= nil then
				fresh.packages = diff.packages(oldPkgs, newPkgs)
			end
		end
	end
	-- An estimate is made on request for one updated lock; it stays as long as
	-- the check finds the same one and the flake does not have it yet.
	if previous.estimate ~= nil and sameFlake and fresh.updatePending then
		local made = noctalia.readFile(dir .. "/estimate.lock")
		if made ~= nil and made == updatedLocks(dir) then
			fresh.estimate = previous.estimate
		end
	end
	if sameFlake and (failed.lock or failed.tack) then
		fresh.estimate = previous.estimate
	end
	-- How long the last estimate took stays, as the expected duration.
	fresh.estimateMs = previous.estimateMs
	if
		config("check_packages", true) == true
		and sameFlake
		and (failed.lock or failed.tack or failed["eval-old"] or failed["eval-new"])
	then
		fresh.packages = previous.packages
	end

	if config("check_flatpak", true) == true and noctalia.commandExists("flatpak") and not failed.flatpak then
		fresh.flatpak = diff.flatpak(
			noctalia.readFile(dir .. "/flatpak-installed.tsv") or "",
			noctalia.readFile(dir .. "/flatpak-updates.tsv") or ""
		)
	elseif failed.flatpak then
		fresh.flatpak = previous.flatpak
	end

	result = fresh
	result.count = diff.pendingCount(result)
	result.keys = updateKeys(result)
	notifyNew(previousKeys)
	save()
end

-- Whatever goes wrong while reading the results must not leave the service
-- "running" for an hour.
local function finish()
	local ok, err = pcall(collect)
	if not ok then
		noctalia.log("collecting the results failed: " .. tostring(err))
		table.insert(errors, { step = "", message = noctalia.tr("errors.bad_result") })
		result.errors = errors
		result.checkedAt = os.time()
		result.stamps = runStamps
		result.settings = runSettings
		result.failures = (tonumber(result.failures) or 0) + 1
	end
	running = false
	step = ""
	publish()
end

local quote = diff.quote

local function check()
	if running or estimating then
		return
	end
	local dir = dataDir()
	local pluginDir = noctalia.pluginDir()
	if dir == nil or pluginDir == nil then
		return
	end
	errors = {}
	local flake = flakeDir()
	if flake ~= "" and not validFlakeDir(flake) then
		table.insert(errors, { step = "lock", message = noctalia.tr("errors.bad_flake_dir", { dir = flake }) })
		flake = ""
	elseif flake ~= "" and not noctalia.fileExists(flake .. "/flake.nix") then
		table.insert(errors, { step = "lock", message = noctalia.tr("errors.no_flake", { dir = flake }) })
		flake = ""
	elseif flake ~= "" and not noctalia.commandExists("nix") then
		table.insert(errors, { step = "lock", message = noctalia.tr("errors.no_nix") })
		flake = ""
	end
	local command = table.concat({
		"nice -n 10 sh",
		quote(pluginDir .. "/scripts/check.sh"),
		quote(dir),
		quote(flake),
		quote(noctalia.string.trim(tostring(config("nixos_configuration", "")))),
		config("check_packages", true) == true and "1" or "0",
		config("check_flatpak", true) == true and "1" or "0",
		quote(tokenFile()),
		quote(homeConfiguration()),
		refMode(),
	}, " ")

	running = true
	runStarted = os.time()
	runStamps = stamps()
	runSettings = checkSettings()
	runId += 1
	local id = runId
	step = ""
	publish()
	local accepted = noctalia.runStream(command, function(line)
		if id ~= runId or not running then
			return
		end
		local kind, rest = line:match("^(%S+)%s*(.*)$")
		if kind == "step" then
			step = rest
			publish()
		elseif kind == "fail" then
			local name, message = rest:match("^(%S+)%s*(.*)$")
			table.insert(errors, { step = name or "", message = stepError(name or "", noctalia.string.trim(message or "")) })
		elseif kind == "done" then
			finish()
		end
	end)
	if not accepted then
		running = false
		table.insert(errors, { step = "", message = noctalia.tr("errors.not_started") })
		result.errors = errors
		publish()
	end
end

-- On request only (button, IPC): asks nix build --dry-run what the system from
-- the last check's updated lock would download and build. Needs that lock, so
-- not before a check, and not while one runs.
local function estimate()
	local dir = dataDir()
	local pluginDir = noctalia.pluginDir()
	local flake = flakeDir()
	if running or estimating or dir == nil or pluginDir == nil or flake == "" or not validFlakeDir(flake) then
		return
	end
	if not noctalia.fileExists(dir .. "/new.lock") and not noctalia.fileExists(dir .. "/pins-new.lock.json") then
		return
	end
	estimating = true
	estimateStarted = os.time()
	result.estimateStartedMs = noctalia.nowMs()
	estimateId += 1
	local id = estimateId
	result.estimateError = nil
	publish()
	local message = nil
	local command = table.concat({
		"sh",
		quote(pluginDir .. "/scripts/estimate.sh"),
		quote(dir),
		quote(flake),
		quote(noctalia.string.trim(tostring(config("nixos_configuration", "")))),
		refMode(),
	}, " ")
	local accepted = noctalia.runStream(command, function(line)
		if id ~= estimateId or not estimating then
			return
		end
		local kind, rest = line:match("^(%S+)%s*(.*)$")
		if kind == "fail" then
			local name, text = rest:match("^(%S+)%s*(.*)$")
			message = stepError(name or "size", noctalia.string.trim(text or ""))
		elseif kind == "done" then
			estimating = false
			-- How long it took, as the expected duration of the next one.
			if message == nil then
				result.estimateMs = noctalia.nowMs() - (tonumber(result.estimateStartedMs) or noctalia.nowMs())
			end
			local ok, value = pcall(diff.dryRun, noctalia.readFile(dir .. "/dry-run.txt") or "")
			result.estimate = ok and value or nil
			result.estimateError = message
			if message == nil and result.estimate == nil then
				result.estimateError = noctalia.tr("errors.bad_result")
			end
			save()
			publish()
		end
	end)
	if not accepted then
		estimating = false
		result.estimateError = noctalia.tr("errors.not_started")
		publish()
	end
end

-- Runs a command in a terminal, where the user sees it and can answer a
-- password prompt.
local function runInTerminal(cmd)
	local terminal = noctalia.string.trim(tostring(config("terminal", "")))
	if terminal == "" then
		noctalia.runInTerminal(cmd)
		return
	end
	-- Not runInTerminal: that would open Noctalia's terminal around this one.
	noctalia.runAsync(diff.terminalCommand(terminal, cmd))
end

-- The update command from the settings; without one, the settings, so the
-- user can set one.
local function runUpdate()
	local cmd = noctalia.string.trim(tostring(config("update_command", "")))
	if cmd == "" then
		noctalia.openSettings()
		return
	end
	local flake = flakeDir()
	local tack = flake ~= "" and validFlakeDir(flake) and noctalia.fileExists(flake .. "/.tack/pins.lock.json")
	runInTerminal(diff.updateCommand(cmd, flake, tack))
end

-- Created by cleanup.sh when it is through: the store is measured again.
local cleanupFile = dataDir() ~= nil and (dataDir() .. "/cleanup.done") or nil

-- The plugin's own cleanup script, the same on every system (see its header).
-- Nothing to check afterwards: it removes only what nothing uses, the pending
-- updates stay the same.
local function runCleanup()
	local pluginDir = noctalia.pluginDir()
	if pluginDir ~= nil and cleanupFile ~= nil and config("cleanup_button", true) == true then
		runInTerminal("sh " .. quote(pluginDir .. "/scripts/cleanup.sh") .. " " .. quote(cleanupFile))
	end
end

local function offline()
	return noctalia.getSetting("shell.offline_mode") == true
end

noctalia.state.watch(COMMAND_KEY, function(cmd)
	if type(cmd) ~= "table" then
		return
	end
	if cmd.action == "check" then
		check()
	elseif cmd.action == "update" then
		runUpdate()
	elseif cmd.action == "estimate" then
		estimate()
	elseif cmd.action == "cleanup" then
		runCleanup()
	end
end)

function onIpc(event, _payload)
	if event == "check" then
		check()
	elseif event == "update" then
		runUpdate()
	elseif event == "estimate" then
		estimate()
	elseif event == "cleanup" then
		runCleanup()
	end
end

-- Checked once a minute: due by interval, or something was updated since the
-- last check (then wait SETTLE_S for it to finish).
noctalia.setUpdateInterval(60 * 1000)

-- Restart and storage facts for the panel: the running and the current
-- system's kernel, initrd and modules (NixOS keeps both under /run), free space
-- of the store's file system, the size of the whole store, the closure size of
-- the running system, and the generations of the system and of Home Manager.
-- Every tick, but without a process start where nothing changed: each one
-- forks the whole shell.
local BOOTED, CURRENT = "/run/booted-system/", "/run/current-system/"
local system = {}
-- readlink and nix path-info only after /run changed: switching to another
-- system replaces the /run/current-system link, which changes the directory;
-- the booted system stays the same until the next boot.
local runStamp = nil
local reading = false
-- Nothing is published before the first readlink answered, so a pending
-- restart does not blink on after a moment.
local rebootRead = false
local readingClosure = false

-- Profiles whose generations the panel shows: <dir>/<link> points to the
-- current generation, <dir>/<link>-<n>-link are all of them. Home Manager keeps
-- its profile under ~/.local/state since Nix 2.14, before that under per-user;
-- without either it is left out. The current generation is read only after the
-- profile directory changed: a new generation, a rollback and a cleanup all
-- replace links in it.
local home = noctalia.expandPath("~")
local profiles = {
	{ key = "system", link = "system", dirs = { "/nix/var/nix/profiles" } },
	{
		key = "home",
		link = "home-manager",
		dirs = {
			noctalia.expandPath("~/.local/state/nix/profiles"),
			"/nix/var/nix/profiles/per-user/" .. tostring(home):match("([^/]+)/*$"),
		},
	},
}

-- Size of the whole store (setting store_size, on by default): du reads every
-- store path, which takes from seconds to minutes and reads gigabytes, so it
-- runs at low priority, only after the store changed (its directory gets a new
-- or one fewer entry) and then at most once a day, except right after the Clean
-- up button's script finished.
-- The last measurement is kept in the plugin data directory, so a restart of
-- the shell does not measure again.
local STORE_MIN_S = 24 * 60 * 60
local STALE_STORE_S = 30 * 60
local storeFile = dataDir() ~= nil and (dataDir() .. "/store.json") or nil
local store = storeFile ~= nil and readJson(storeFile) or nil
if type(store) ~= "table" or tonumber(store.bytes) == nil then
	store = nil
end
local measuring = false
local measureStarted = 0
local measureId = 0

local function storeEnabled()
	return config("store_size", true) == true
end

-- A profile as the panel shows it: { generation, older, count }, or nil
-- without the profile. Older: generations before the current one, what a
-- cleanup may delete, depending on its rules (nix.gc.options).
local function profileFacts(p)
	if p.dir == nil then
		return nil
	end
	local older = nil
	if p.generation ~= nil then
		older = 0
		for _, n in ipairs(p.numbers or {}) do
			if n < p.generation then
				older += 1
			end
		end
	end
	return { generation = p.generation, older = older, count = #(p.numbers or {}) }
end

-- Published only when it changed, so widget and panels do not redraw for
-- nothing every minute.
local systemSent = nil
local function sendSystem()
	if not rebootRead then
		return
	end
	local reboot = system.reboot
	local enabled = storeEnabled()
	local storeBytes = enabled and store ~= nil and store.bytes or nil
	local gens = {}
	local key = {
		-- Sizes as the panel shows them: the bytes change all the time.
		system.free ~= nil and view.bytes(system.free) or "",
		system.size ~= nil and view.bytes(system.size) or "",
		system.closure ~= nil and view.bytes(system.closure) or "",
		storeBytes ~= nil and view.bytes(storeBytes) or "",
		tostring(enabled and measuring),
		type(reboot) == "table" and (reboot.running .. "\n" .. reboot.installed) or "",
	}
	for _, p in ipairs(profiles) do
		local facts = profileFacts(p)
		gens[p.key] = facts
		table.insert(key, facts ~= nil and (tostring(facts.generation) .. "/" .. tostring(facts.older) .. "/" .. facts.count) or "-")
	end
	local joined = table.concat(key, "|")
	if joined ~= systemSent then
		systemSent = joined
		noctalia.state.set(SYSTEM_KEY, {
			free = system.free,
			size = system.size,
			closure = system.closure,
			store = storeBytes,
			storeMeasuring = enabled and storeBytes == nil and measuring or nil,
			system = gens.system,
			home = gens.home,
			reboot = reboot,
		})
	end
end

local function readReboot()
	local links = {
		"readlink", "-f",
		BOOTED .. "kernel", CURRENT .. "kernel",
		BOOTED .. "initrd", CURRENT .. "initrd",
		BOOTED .. "kernel-modules", CURRENT .. "kernel-modules",
	}
	reading = true
	local started = noctalia.runAsync(links, function(r)
		reading = false
		rebootRead = true
		local reboot = nil
		if r.exitCode == 0 then
			local paths = {}
			for line in tostring(r.stdout or ""):gmatch("[^\n]+") do
				table.insert(paths, line)
			end
			reboot = diff.reboot(paths)
		end
		system.reboot = reboot
		sendSystem()
	end)
	if not started then
		reading = false
		rebootRead = true
		runStamp = nil
	end
end

-- Closure size of the running system: what it needs in the store, all its
-- dependencies included. Nix answers from its database, in a fraction of a
-- second.
local function readClosure()
	if readingClosure or not noctalia.commandExists("nix") then
		return
	end
	readingClosure = true
	local started = noctalia.runAsync({ "nix", "path-info", "--closure-size", "/run/current-system" }, function(r)
		readingClosure = false
		system.closure = r.exitCode == 0 and diff.closureSize(r.stdout) or nil
		sendSystem()
	end, 30000)
	if not started then
		readingClosure = false
	end
end

local function readGeneration(p)
	p.reading = true
	local started = noctalia.runAsync({ "readlink", p.dir .. "/" .. p.link }, function(r)
		p.reading = false
		p.generation = r.exitCode == 0 and diff.generation(r.stdout) or nil
		sendSystem()
	end)
	if not started then
		p.reading = false
		p.stamp = nil
	end
end

-- Generations of one profile: listed every tick (no process), the current one
-- read again only after its directory changed.
local function refreshProfile(p)
	local dir = nil
	for _, candidate in ipairs(p.dirs) do
		if noctalia.fileExists(candidate .. "/" .. p.link) then
			dir = candidate
			break
		end
	end
	if dir ~= p.dir then
		p.dir = dir
		p.stamp = nil
		p.generation = nil
	end
	if dir == nil then
		p.numbers = nil
		return
	end
	local numbers = {}
	local pattern = "^" .. p.link:gsub("%-", "%%-") .. "%-(%d+)%-link$"
	local names = noctalia.listDir(dir)
	for _, name in ipairs(type(names) == "table" and names or {}) do
		local n = tostring(name):match(pattern)
		if n ~= nil then
			table.insert(numbers, tonumber(n))
		end
	end
	p.numbers = numbers
	local stamp = mtime(dir)
	if not p.reading and stamp ~= p.stamp then
		p.stamp = stamp
		readGeneration(p)
	end
end

local function saveStore()
	if storeFile ~= nil and store ~= nil then
		noctalia.writeFile(storeFile, noctalia.json.encode(store))
	end
end

local function measureStore(now, stamp)
	measuring = true
	measureStarted = now
	measureId += 1
	local id = measureId
	local bytes = nil
	-- nice and ionice: the measurement yields to everything else. ionice is
	-- part of util-linux, but not needed. du counts files hard-linked by
	-- auto-optimise-store once, as they take space once.
	local command = "command -v ionice >/dev/null 2>&1 && io='ionice -c 3'; "
		.. "nice -n 19 $io du -s -B1 /nix/store 2>/dev/null; echo done"
	local accepted = noctalia.runStream(command, function(line)
		if id ~= measureId or not measuring then
			return
		end
		if line == "done" then
			measuring = false
			if bytes ~= nil then
				store = { bytes = bytes, stamp = stamp, measuredAt = now }
				saveStore()
			end
			sendSystem()
		else
			bytes = diff.duSize(line) or bytes
		end
	end)
	if not accepted then
		measuring = false
	end
end

local function refreshStore()
	local now = os.time()
	if measuring and now - measureStarted > STALE_STORE_S then
		measuring = false
		measureId += 1
	end
	if measuring or not storeEnabled() then
		return
	end
	local cleaned = cleanupFile ~= nil and noctalia.fileExists(cleanupFile)
	if cleaned then
		noctalia.removeFile(cleanupFile)
	end
	local stamp = mtime("/nix/store")
	if store ~= nil and stamp == store.stamp then
		return
	end
	-- measureStarted: a measurement that failed counts too, else it would start
	-- again every minute.
	local last = math.max(store ~= nil and tonumber(store.measuredAt) or 0, measureStarted)
	if cleaned or now - last >= STORE_MIN_S then
		measureStore(now, stamp)
	end
end

local function refreshSystem()
	for _, p in ipairs(profiles) do
		refreshProfile(p)
	end

	local run = noctalia.fileInfo("/run")
	local stamp = run ~= nil and run.mtime or nil
	if not reading and (stamp == nil or stamp ~= runStamp) then
		runStamp = stamp
		readReboot()
		readClosure()
	end

	-- Noctalia's system monitor samples the file system itself (statvfs, the
	-- same numbers as df); df only where the monitor is not running.
	local disk = noctalia.diskStats ~= nil and noctalia.diskStats("/nix/store") or nil
	if disk ~= nil then
		system.free = disk.availableBytes
		system.size = disk.totalBytes
		refreshStore()
		sendSystem()
	else
		noctalia.runAsync({ "df", "-B1", "--output=avail,size", "/nix/store" }, function(df)
			local free, size = tostring(df.stdout or ""):match("\n%s*(%d+)%s+(%d+)")
			system.free = tonumber(free)
			system.size = tonumber(size)
			refreshStore()
			sendSystem()
		end)
	end
end

function update()
	refreshSystem()
	local now = os.time()
	if estimating and now - estimateStarted > STALE_ESTIMATE_S then
		estimating = false
		estimateId += 1
		publish()
	end
	if running then
		if now - runStarted > STALE_RUN_S then
			running = false
			runId += 1
			publish()
		end
		return
	end
	if offline() then
		return
	end
	local last = tonumber(result.checkedAt) or 0
	local interval = math.max(tonumber(config("check_interval_hours", 6)) or 6, 1) * 3600
	-- Not for a refused token alone: the check ran without it.
	if view.incomplete(result) then
		interval = math.min(interval, RETRY_S * 2 ^ (math.max(tonumber(result.failures) or 1, 1) - 1))
	end
	local old = result.stamps or {}
	local current = stamps()
	-- A result saved before tack support has no pins stamp: 0, as without tack.
	local touched = old.lock ~= current.lock
		or (old.pins or 0) ~= current.pins
		or old.flatpakSystem ~= current.flatpakSystem
		or old.flatpakUser ~= current.flatpakUser
	if touched and last > 0 then
		if changedAt == 0 then
			changedAt = now
		end
		if now - changedAt < SETTLE_S then
			return
		end
	end
	if now - last >= interval or (touched and last > 0) or result.settings ~= checkSettings() then
		changedAt = 0
		check()
	end
end

-- Show the last result right away; the first check waits for the first tick,
-- so the network is up after a login.
local saved = resultFile() ~= nil and readJson(resultFile()) or nil
if type(saved) == "table" then
	result = saved
end
publish()
refreshSystem()
