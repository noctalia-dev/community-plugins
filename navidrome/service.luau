--!strict
-- Reports plays to the server. Navidrome counts nothing from the stream alone, so
-- the mpv URL is turned back into a scrobble: now playing when the track starts,
-- the play once it is past halfway. Without it, Recent never moves.

local api = require("./lib/api.luau")

local currentId: string? = nil
local startMs = 0
local submitted = false
local ready = false

-- Navidrome's rule for a finished play: half the song or four minutes.
local function thresholdMs(lengthMs: number): number
	return math.min(lengthMs / 2, 4 * 60 * 1000)
end

local function songId(url: string?): string?
	if not url then
		return nil
	end
	return string.match(url, "[?&]id=([%w%-_]+)")
end

-- Retried while it lasts: a failed attempt may only mean a keyring prompt went
-- unanswered, and that must not disable scrobbling for the session.
local function connect()
	api.init(function(err)
		if err then
			noctalia.log("navidrome: no password yet: " .. tostring(err))
			return
		end
		ready = true
	end)
end

connect()

noctalia.setUpdateInterval(1000)

function update()
	if not ready then
		connect()
		return
	end
	local player = noctalia.mediaPlayer()
	if player == nil or string.find(string.lower(player.identity or ""), "mpv", 1, true) == nil then
		currentId, submitted = nil, false
		return
	end
	local id = songId(player.url)
	if not id then
		return
	end
	if id ~= currentId then
		currentId, submitted = id, false
		-- The play started `positionMs` ago; keep that moment for the submission so
		-- the server records when it happened, not when the threshold was crossed.
		startMs = noctalia.nowMs() - player.positionMs
		api.scrobble(id, false, player.positionMs / 1000)
		return
	end
	if not submitted and player.lengthMs > 0 and player.positionMs >= thresholdMs(player.lengthMs) then
		submitted = true
		api.scrobble(id, true, nil, startMs)
	end
end
