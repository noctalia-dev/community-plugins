--!nonstrict
-- Shared helpers for the songrec plugin: state keys, command channel, formatting.
-- Every entry requires this module; noctalia.state is the only channel between
-- the service, the bar widget and the panel.

local M = {}

-- Keys under noctalia.state (shared by every entry of this plugin).
M.K = {
	busy = "busy", -- bool, true while songrec is listening
	result = "result", -- table? last recognized song (see buildResult in service.luau)
	history = "history", -- { table }, newest first
	devices = "devices", -- { { id: string, label: string } }, audio inputs songrec offers
	device = "device", -- string, chosen device id ("" = default output monitor)
	error = "error", -- string | nil, last failure a user can act on
	cmd = "cmd", -- { action: string, device: string?, at: number } | nil; widget/panel -> service
	startedAt = "startedAt", -- service boot time; commands older than this are stale
}

-- Queue a command for the service entry.
-- action: "recognize" | "clear" | "devices" | "device" (with `device`).
function M.sendCmd(action, device)
	noctalia.state.set(M.K.cmd, { action = action, device = device, at = noctalia.nowMs() })
end

-- Resolve the songrec binary. The shell usually starts without ~/.local/bin on
-- PATH, so an absolute user-local install wins over a bare PATH name.
function M.resolveSongrec()
	if noctalia.commandExists("songrec") then
		return "songrec"
	end
	local home = noctalia.getenv("HOME")
	if type(home) == "string" and home ~= "" then
		local localBin = home .. "/.local/bin/songrec"
		if noctalia.fileExists(localBin) then
			return localBin
		end
	end
	return nil
end

-- Decode songrec JSON stdout. Returns the table, or nil + error string.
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

-- Trim and collapse runs of whitespace so one-line labels stay tidy.
function M.clean(text)
	if type(text) ~= "string" then
		return ""
	end
	local trimmed = text:gsub("%s+", " "):gsub("^%s+", ""):gsub("%s+$", "")
	return trimmed
end

-- Clip a label with an ellipsis so the bar and panel rows stay on one line.
function M.short(text, maxLen)
	if type(text) ~= "string" or text == "" then
		return ""
	end
	maxLen = maxLen or 24
	if #text <= maxLen then
		return text
	end
	return text:sub(1, maxLen - 1) .. "…"
end

-- "Artist - Title", the form SongRec itself prints.
function M.trackLabel(result)
	if type(result) ~= "table" then
		return ""
	end
	local title = result.title or ""
	local artist = result.artist or ""
	if artist ~= "" and title ~= "" then
		return artist .. " - " .. title
	end
	return title ~= "" and title or artist
end

-- YouTube search URL for a result (no network call; the browser does the work).
function M.youtubeUrl(result)
	local query = M.trackLabel(result)
	if query == "" then
		return nil
	end
	return "https://www.youtube.com/results?search_query=" .. noctalia.string.urlEncode(query)
end

return M
