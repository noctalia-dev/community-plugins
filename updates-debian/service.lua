--!nonstrict
-- joseloflores/updates-debian:service
-- Owns update checks, notifications and launching the upgrade in a terminal.

local STATUS_KEY = "status"
local COMMAND_KEY = "command"
local PLUGIN_ID = "joseloflores/updates-debian"
local TICK_MS = 1000

local lastResult = {
	ok = true,
	message = "",
	deb = 0,
	backports = 0,
	flat = 0,
	total = 0,
}

local checking = false
local lastCommandNonce = 0
local sinceCheck = 0
local lastNotifiedTotal = -1

local function cfg(key)
	return noctalia.getConfig(key)
end

local function tr(key, args)
	return noctalia.tr(key, args)
end

-- POSIX single-quote escaping.
local function shq(s)
	return "'" .. tostring(s):gsub("'", "'\\''") .. "'"
end

local function pluginFile(rel)
	return (noctalia.pluginDir() or "") .. rel
end

local function publish()
	noctalia.state.set(STATUS_KEY, lastResult)
end

local function withMessage(ok, message)
	lastResult = {
		ok = ok,
		message = message or "",
		deb = lastResult.deb or 0,
		backports = lastResult.backports or 0,
		flat = lastResult.flat or 0,
		total = lastResult.total or 0,
	}
	publish()
end

local function sourceFlags()
	local parts = {}
	if cfg("enable_system") == false then
		table.insert(parts, "--no-system")
	end
	if cfg("enable_backports") == false then
		table.insert(parts, "--no-backports")
	end
	if cfg("enable_flatpak") == false then
		table.insert(parts, "--no-flatpak")
	end
	local suite = cfg("backports_suite")
	if type(suite) == "string" and suite ~= "" then
		table.insert(parts, "--suite")
		table.insert(parts, shq(suite))
	end
	return table.concat(parts, " ")
end

local function doCheck()
	if checking then
		return
	end
	checking = true
	local cmd = "bash " .. shq(pluginFile("/scripts/check-updates.sh")) .. " " .. sourceFlags()
	noctalia.runAsync(cmd, function(res)
		checking = false
		if res.exitCode == 0 then
			local d, b, f, t = string.match(res.stdout or "", "(%d+)%s+(%d+)%s+(%d+)%s+(%d+)")
			if d == nil then
				withMessage(false, tr("panel.error_check"))
				return
			end
			lastResult = {
				ok = true,
				message = "",
				deb = tonumber(d) or 0,
				backports = tonumber(b) or 0,
				flat = tonumber(f) or 0,
				total = tonumber(t) or 0,
			}
			local total = lastResult.total
			if total > 0 and cfg("notify_on_updates") ~= false and total ~= lastNotifiedTotal then
				lastNotifiedTotal = total
				noctalia.notify(
					tr("notification.updates_available"),
					tr("notification.updates_body", {
						deb = tostring(lastResult.deb),
						backports = tostring(lastResult.backports),
						flatpak = tostring(lastResult.flat),
					})
				)
			elseif total == 0 then
				lastNotifiedTotal = 0
			end
			publish()
		else
			lastResult = {
				ok = false,
				message = tr("panel.error_check") .. " (" .. tostring(res.exitCode) .. ")",
				deb = 0,
				backports = 0,
				flat = 0,
				total = 0,
			}
			publish()
		end
	end)
end

-- Optional manual terminal override. Empty setting => use Noctalia's own
-- terminal discovery via noctalia.runInTerminal.
local function launchInConfiguredTerminal(term, cmd)
	local bin = term:match("([^/]+)$") or term
	local args
	if bin == "kitty" or bin == "foot" then
		args = { term, "sh", "-lc", cmd }
	elseif bin == "gnome-terminal" or bin == "kgx" or bin == "ptyxis" then
		args = { term, "--", "sh", "-lc", cmd }
	elseif bin == "wezterm" then
		args = { term, "start", "--", "sh", "-lc", cmd }
	else
		args = { term, "-e", "sh", "-lc", cmd }
	end
	return noctalia.runAsync(args)
end

local function doUpgrade(target)
	local flags = sourceFlags()
	local autoYes = cfg("auto_yes")
	if autoYes == false then
		flags = flags .. " --no-yes"
	end
	local cmd = "bash " .. shq(pluginFile("/scripts/upgrade.sh")) .. " " .. tostring(target) .. " " .. flags
	-- The terminal is fire-and-forget: ping the service back when it finishes
	-- so the widget refreshes its count.
	local full = cmd .. "; noctalia msg plugin " .. PLUGIN_ID .. ":service all check >/dev/null 2>&1 || true"

	local term = cfg("terminal")
	local launched = false
	if type(term) == "string" and term ~= "" and noctalia.commandExists(term) then
		launched = launchInConfiguredTerminal(term, full) and true or false
	else
		launched = noctalia.runInTerminal(full)
	end

	if launched then
		withMessage(true, tr("panel.upgrade_started"))
	else
		withMessage(false, tr("panel.error_terminal"))
	end
end

local function handleCommand(cmd)
	if type(cmd) ~= "table" or type(cmd.action) ~= "string" then
		return
	end
	local nonce = tonumber(cmd.nonce) or 0
	if nonce <= lastCommandNonce then
		return
	end
	lastCommandNonce = nonce

	local a = cmd.action
	if a == "check" then
		doCheck()
	elseif a == "upgrade_system" then
		doUpgrade("system")
	elseif a == "upgrade_backports" then
		doUpgrade("backports")
	elseif a == "upgrade_flatpak" then
		doUpgrade("flatpak")
	elseif a == "upgrade_all" then
		doUpgrade("all")
	end
end

noctalia.state.watch(COMMAND_KEY, handleCommand)

-- IPC: noctalia msg plugin joseloflores/updates-debian:service all check
function onIpc(event, _payload)
	local ev = tostring(event or "")
	if ev == "check" or ev == "check_now" then
		doCheck()
	elseif ev == "upgrade_system" then
		doUpgrade("system")
	elseif ev == "upgrade_backports" then
		doUpgrade("backports")
	elseif ev == "upgrade_flatpak" then
		doUpgrade("flatpak")
	elseif ev == "upgrade_all" then
		doUpgrade("all")
	end
end

noctalia.setUpdateInterval(TICK_MS)

function update()
	sinceCheck = sinceCheck + 1
	local minutes = tonumber(cfg("interval_minutes")) or 30
	if minutes < 1 then
		minutes = 1
	end
	if sinceCheck >= minutes * 60 then
		sinceCheck = 0
		doCheck()
	end
end

doCheck()
