--!strict
-- Subsonic client: auth, requests, cover cache, playback. Each entry loads its
-- own copy, so the password is resolved once per entry.
--
-- /rest rejects basic auth, and t=md5(pass+salt) needs MD5, which the sandbox
-- does not have, so requests use p=enc:<hex>.

export type Album = {
	id: string,
	name: string,
	artist: string?,
	year: number?,
	coverArt: string?,
}

export type Artist = {
	id: string?,
	name: string,
}

export type Song = {
	id: string,
	coverArt: string?,
	artist: string?,
	title: string?,
}

type Params = { [string]: string }

local M = {}

local base = ""
local user = ""
local pass = ""
local havePass = false
local waiting: { (string?) -> () } = {}
local resolving = false

local function hex(s: string): string
	return (s:gsub(".", function(c: string): string
		return string.format("%02x", string.byte(c))
	end))
end

local function enc(s: string): string
	return noctalia.string.urlEncode(tostring(s))
end

local function auth(): string
	return "u=" .. enc(user) .. "&p=enc:" .. hex(pass) .. "&v=1.16.1&c=noctalia&f=json"
end

local function url(path: string, params: Params?): string
	local parts = { auth() }
	for k, v in pairs(params or {}) do
		table.insert(parts, enc(k) .. "=" .. enc(v))
	end
	return base .. "/rest/" .. path .. "?" .. table.concat(parts, "&")
end

-- Subsonic collapses a one-element array into a bare object, so lists go
-- through this.
local function list(value: any): { any }
	if value == nil then
		return {}
	end
	if value[1] == nil then
		return { value }
	end
	return value
end

local function flush(err: string?)
	local pending = waiting
	waiting = {}
	for _, fn in ipairs(pending) do
		fn(err)
	end
end

-- Calls back with the reason when the password cannot be resolved. Callers left
-- queued are what a panel shows as a permanent "Connecting…".
function M.init(onReady: (string?) -> ())
	base = (noctalia.getConfig("server") or ""):gsub("/+$", "")
	user = noctalia.getConfig("user") or ""
	if havePass then
		onReady(nil)
		return
	end
	-- Nothing configured yet: say so instead of requesting "//rest/".
	if base == "" or user == "" then
		onReady("set the server and user in the plugin settings")
		return
	end
	table.insert(waiting, onReady)

	-- A file beats a command: sops-nix and systemd-creds leave the password there,
	-- and reading it spawns nothing that could pop a pinentry window.
	local path = noctalia.string.trim(noctalia.getConfig("password_file") or "")
	if path ~= "" then
		local content, err = noctalia.readFile(noctalia.expandPath(path))
		local trimmed = if content then noctalia.string.trim(content) else ""
		if trimmed ~= "" then
			pass, havePass = trimmed, true
			flush(nil)
			return
		end
		noctalia.log("password_file " .. path .. " unusable: " .. tostring(err))
	end

	if resolving then
		return
	end
	resolving = true
	local cmd = noctalia.string.trim(noctalia.getConfig("password_command") or "")
	if cmd == "" then
		resolving = false
		noctalia.notifyError("Navidrome", "set password_file or password_command")
		flush("set password_file or password_command")
		return
	end
	-- Fallback for a secret manager. gpg-backed ones raise a pinentry window, so
	-- this gets a timeout: an unanswered prompt must fail, not hold the panel.
	noctalia.runAsync(cmd, function(res)
		resolving = false
		local out = (res.stdout or ""):gsub("%s+$", "")
		if res.timedOut or res.exitCode ~= 0 or out == "" then
			local why = if res.timedOut
				then "timed out"
				elseif (res.stderr or "") ~= "" then (res.stderr :: string):gsub("%s+$", "")
				else "no output"
			local msg = "password_command failed: " .. why
			noctalia.notifyError("Navidrome", msg)
			flush(msg)
			return
		end
		pass = out
		havePass = true
		flush(nil)
	end, 10000)
end

local function get(path: string, params: Params?, cb: (any?, string?) -> ())
	local requestUrl = url(path, params)
	local started = noctalia.nowMs()
	-- Logged at both ends: a request that never returns looks just like an empty
	-- result in the panel.
	noctalia.log("GET " .. path .. " " .. tostring(params and params["type"] or ""))
	noctalia.http({ url = requestUrl }, function(res)
		noctalia.log("done " .. path .. " status=" .. tostring(res.status) .. " " .. tostring(noctalia.nowMs() - started) .. "ms")
		if not res.ok then
			cb(nil, "HTTP " .. tostring(res.status))
			return
		end
		local body = noctalia.json.decode(res.body) :: any
		if not body then
			cb(nil, "bad JSON")
			return
		end
		local r = body["subsonic-response"]
		if not r or r["status"] ~= "ok" then
			local msg = "request failed"
			if r and r["error"] and r["error"]["message"] then
				msg = r["error"]["message"]
			end
			cb(nil, msg)
			return
		end
		cb(r, nil)
	end)
end

-- kind: "newest" or "recent"
function M.albums(kind: string, cb: ({ Album }?, string?) -> ())
	-- Random rows each start a cover download; 100 in flight starve the request
	-- that is fetching them.
	local size = if kind == "random" then "30" else "100"
	get("getAlbumList2", { type = kind, size = size }, function(r, err)
		if not r then
			noctalia.log("getAlbumList2 type=" .. kind .. " failed: " .. tostring(err))
			cb(nil, err)
			return
		end
		local albums = list(r["albumList2"] and r["albumList2"]["album"]) :: { Album }
		if #albums == 0 then
			noctalia.log("getAlbumList2 type=" .. kind .. " returned no albums")
		end
		cb(albums, nil)
	end)
end

function M.search(q: string, cb: ({ Artist }?, { Album }?, string?) -> ())
	get("search3", { query = q, artistCount = "6", albumCount = "20", songCount = "0" }, function(r, err)
		if not r then
			cb(nil, nil, err)
			return
		end
		local s = r["searchResult3"] or {}
		cb(list(s["artist"]) :: { Artist }, list(s["album"]) :: { Album }, nil)
	end)
end

-- The player names a track from its metadata, which a stream URL does not carry.
local function songName(song: Song): string?
	local title = song.title
	if not title or title == "" then
		return nil
	end
	if song.artist and song.artist ~= "" then
		return song.artist .. " - " .. title
	end
	return title
end

-- cover: art already on disk. mpv-mpris only reports artUrl for a local cover,
-- so the album cover travels with the player.
function M.play(songs: { Song }, cover: string?)
	if #songs == 0 then
		noctalia.notify("Navidrome", "Nothing to play")
		return
	end
	-- One mpv at a time: stop the previous one through MPRIS before starting the
	-- next, so the newcomer is never the process that gets killed. Restarting per
	-- album costs gapless playback; an idle mpv with an IPC socket would fix that.
	noctalia.runAsync({ "playerctl", "-p", "mpv", "stop" }, function()
		local args: { string } = { "mpv", "--no-video", "--force-window=no", "--really-quiet" }
		if cover then
			table.insert(args, "--cover-art-files=" .. cover)
		end
		-- A URL is all mpv has to name a stream, so without a title the shell shows
		-- the URL. Per-file options (--{ ... --}) give each track its own name.
		for _, song in ipairs(songs) do
			table.insert(args, "--{")
			local name = songName(song)
			if name then
				table.insert(args, "--force-media-title=" .. name)
			end
			table.insert(args, base .. "/rest/stream?" .. auth() .. "&id=" .. enc(song.id))
			table.insert(args, "--}")
		end
		noctalia.runAsync(args)
	end)
end

-- Plays a list with `coverArt` attached to the player. The panel has usually
-- cached it; on a first play the start waits for the download, and a failed one
-- still plays, just without art.
local function playWithArt(songs: { Song }, coverArt: string?)
	if not coverArt or coverArt == "" then
		M.play(songs)
		return
	end
	local cached = M.cover(coverArt, function(downloaded)
		M.play(songs, downloaded)
	end)
	if cached then
		M.play(songs, cached)
	end
end

function M.playAlbum(id: string, cb: ((boolean?, string?) -> ())?)
	get("getAlbum", { id = id }, function(r, err)
		if not r then
			if cb then
				cb(nil, err)
			end
			return
		end
		local album = r["album"] or {}
		playWithArt(list(album["song"]) :: { Song }, album["coverArt"])
		if cb then
			cb(true)
		end
	end)
end

function M.playArtist(name: string)
	get("getTopSongs", { artist = name, count = "50" }, function(r, err)
		if not r then
			noctalia.notifyError("Navidrome", err or "request failed")
			return
		end
		local top = r["topSongs"] or {}
		local songs = list(top["song"]) :: { Song }
		-- Top songs span albums, so the first track's art is the closest thing to a
		-- cover for the list.
		playWithArt(songs, if songs[1] then songs[1].coverArt else nil)
	end)
end

-- Subsonic `scrobble`. Navidrome counts no play from `stream` or `download`,
-- only from a client that reports it:
--   submission = false -> "now playing", position in seconds
--   submission = true  -> the play itself, with the start time in ms
function M.scrobble(id: string, submission: boolean, positionSec: number?, timeMs: number?)
	local params: Params = { id = id, submission = if submission then "true" else "false" }
	if positionSec then
		params["position"] = tostring(math.floor(positionSec))
	end
	if timeMs then
		params["time"] = tostring(math.floor(timeMs))
	end
	get("scrobble", params, function(_, err)
		if err then
			noctalia.log("scrobble " .. id .. " failed: " .. tostring(err))
		end
	end)
end

-- Cover cache. Downloads are capped: a panel row starts one per album, and a
-- burst starves the host's HTTP client, so the following list or search stalls.
local COVER_PARALLEL = 3
local coverQueue: { { file: string, url: string } } = {}
local coverQueued: { [string]: boolean } = {}
local coverWaiters: { [string]: { (string?) -> () } } = {}
local coverInflight = 0

local function flushCover(file: string, path: string?)
	local waiters = coverWaiters[file]
	coverWaiters[file] = nil
	for _, fn in ipairs(waiters or {}) do
		fn(path)
	end
end

local function pumpCovers()
	while coverInflight < COVER_PARALLEL and #coverQueue > 0 do
		local job = table.remove(coverQueue, 1) :: { file: string, url: string }
		coverInflight = coverInflight + 1
		noctalia.download(job.url, job.file, function(ok)
			coverInflight = coverInflight - 1
			coverQueued[job.file] = nil
			if not ok then
				noctalia.log("cover download failed: " .. job.file)
			end
			flushCover(job.file, if ok then job.file else nil)
			pumpCovers()
		end)
	end
end

-- Returns the cached file when it is on disk or already queued, otherwise queues
-- it and returns nil; `cb` fires with the path when the download finishes.
function M.cover(coverArt: string?, cb: (string?) -> ()): string?
	if not coverArt or coverArt == "" then
		return nil
	end
	local root = noctalia.pluginDataDir()
	if not root then
		return nil
	end
	local dir = root .. "/covers"
	local file = dir .. "/" .. (coverArt:gsub("[^%w_.-]", "_")) .. ".jpg"
	if noctalia.fileExists(file) then
		return file
	end

	local waiters = coverWaiters[file]
	if not waiters then
		waiters = {}
		coverWaiters[file] = waiters
	end
	table.insert(waiters, cb)

	if not coverQueued[file] then
		coverQueued[file] = true
		noctalia.mkdirAll(dir)
		table.insert(coverQueue, { file = file, url = url("getCoverArt", { id = coverArt, size = "300" }) })
		pumpCovers()
	end
	return nil
end

return M
