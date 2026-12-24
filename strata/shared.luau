--!nonstrict
-- Shared helpers for the strata plugin: state keys, command channel, formatting.
-- All entries (service/widget/panel) require this module; noctalia.state is the
-- only channel between them.

local M = {}

-- Keys under noctalia.state (shared across every entry of this plugin).
M.K = {
	snapshot = "snapshot", -- { ok: bool, data: table?, error: string?, at: number } last `strata status`
	profiles = "profiles", -- { ok: bool, data: {string}?, error: string?, at: number } `strata profile list`
	presets = "presets", -- { ok: bool, data: {[profileId]: presetName}?, at: number } display names of launch presets
	running = "running", -- { profile: string?, api_url: string?, instance_id: string } | nil
	busy = "busy", -- bool, true while a start/stop is in flight
	loading = "loading", -- { profile: string, started_at: number } | nil; set while a start loads the model
	cmd = "cmd", -- { action: string, profile: string?, at: number } | nil; widget/panel -> service
	error = "error", -- string | nil, last human-readable error
	startedAt = "startedAt", -- service boot time; commands older than this are stale
}

-- Strata's config dir: profiles and launch presets live here.
function M.configDir()
	local base = noctalia.getenv("XDG_CONFIG_HOME")
	if type(base) ~= "string" or base == "" then
		base = (noctalia.getenv("HOME") or "") .. "/.config"
	end
	return base .. "/strata"
end

-- Absolute path of the plugin's icon. barWidget.setImage does not resolve
-- plugin-relative paths, so build the full path from the plugin dir.
function M.iconPath()
	local dir = noctalia.pluginDir()
	if type(dir) ~= "string" or dir == "" then
		return nil
	end
	return dir .. "/assets/strata.png"
end

-- Queue a command for the service entry. action: "toggle" | "start" | "stop" | "refresh" | "delete".
function M.sendCmd(action, profile)
	noctalia.state.set(M.K.cmd, { action = action, profile = profile, at = noctalia.nowMs() })
end

-- Resolve the strata binary. The noctalia shell is typically not started from a
-- login shell, so its PATH usually lacks ~/.local/bin; prefer the user-local
-- install and only fall back to a bare PATH name when it is absent.
function M.resolveStrata()
	-- Prefer the user-local install. strata's installer symlinks
	-- ~/.local/bin/strata -> ~/.local/share/strata/terminal/current, and the
	-- shell's PATH usually lacks ~/.local/bin. A bare "strata" found on PATH can
	-- be an unrelated older program that happens to share the name (this machine
	-- has a /usr/bin/strata that is NOT the LLM runtime), so check the
	-- user-local path first and only fall back to PATH.
	local home = noctalia.getenv("HOME")
	if type(home) == "string" and home ~= "" then
		local localBin = home .. "/.local/bin/strata"
		if noctalia.fileExists(localBin) then
			return localBin
		end
	end
	if noctalia.commandExists("strata") then
		return "strata"
	end
	return nil
end

-- Decode strata JSON stdout. Returns the table, or nil + error string.
function M.decode(stdout)
	if type(stdout) ~= "string" or stdout == "" then
		return nil, "empty output"
	end
	local value, err = noctalia.json.decode(stdout)
	if value == nil then
		return nil, err or "invalid JSON"
	end
	return value
end

-- Pull a human-readable message out of a strata CLI error envelope, if any.
function M.errMessage(v, fallback)
	if
		type(v) == "table"
		and type(v.error) == "table"
		and type(v.error.message) == "string"
		and v.error.message ~= ""
	then
		return v.error.message
	end
	return fallback or "unknown error"
end

-- 1234567 -> "1,234,567"
function M.fmtInt(n)
	if type(n) ~= "number" then
		return "-"
	end
	local s = string.format("%d", math.floor(n))
	local rev = (s:reverse():gsub("(%d%d%d)", "%1,"))
	if rev:sub(-1) == "," then
		rev = rev:sub(1, -2)
	end
	return rev:reverse()
end

-- 12884901888 -> "12.0 GiB"
function M.fmtBytes(n)
	if type(n) ~= "number" then
		return "-"
	end
	if n >= 1024 ^ 3 then
		return string.format("%.1f GiB", n / 1024 ^ 3)
	elseif n >= 1024 ^ 2 then
		return string.format("%.0f MiB", n / 1024 ^ 2)
	end
	return string.format("%.0f KiB", n / 1024)
end

-- 0.954 -> "95%"
function M.fmtPct(fraction)
	if type(fraction) ~= "number" then
		return "-"
	end
	return string.format("%.0f%%", fraction * 100)
end

-- 131072 -> "128K"
function M.fmtContext(n)
	if type(n) ~= "number" then
		return "-"
	end
	if n >= 1024 then
		return string.format("%.0fK", n / 1024)
	end
	return tostring(n)
end

-- tok/s values are null while idle.
function M.fmtRate(v)
	if type(v) == "number" then
		return string.format("%.1f tok/s", v)
	end
	return "-"
end

-- Long model ids would blow out the bar; clip with an ellipsis.
function M.shortModel(id, maxLen)
	if type(id) ~= "string" or id == "" then
		return ""
	end
	maxLen = maxLen or 18
	if #id <= maxLen then
		return id
	end
	return id:sub(1, maxLen - 1) .. "…"
end

-- "3s ago" / "2m ago" / "never"
function M.fmtAge(atMs)
	if type(atMs) ~= "number" then
		return "never"
	end
	local secs = math.max(0, math.floor((noctalia.nowMs() - atMs) / 1000))
	if secs < 90 then
		return secs .. "s ago"
	end
	return math.floor(secs / 60) .. "m ago"
end

return M
