--!nonstrict
-- Asserts for lib/api.luau against test/mock.luau, run by test/run.sh. Luau gives
-- every module its own globals, so the runner injects the mock into a temporary
-- copy of api.luau instead of editing the real one.

local host = require("./lib/mock")
local api = require("./lib/api")

local mock = host.state

local function last(list)
	return list[#list]
end

-- A failed resolution must reach the caller, and a later init must try again.
-- Leaving the callbacks queued is the "Connecting…" that never recovered.
local failed
mock.commandFails = true
api.init(function(err) failed = err end)
assert(failed ~= nil, "a failing password command must report an error, not stay queued")
assert(
	(failed :: string):find("pinentry failed", 1, true),
	"the command's stderr belongs in the message, got " .. tostring(failed)
)
assert(mock.timeouts[1] ~= nil, "a secret-manager command must run under a timeout")

mock.commandFails = false
mock.ran = {}
local ready = false
api.init(function() ready = true end)
assert(ready, "init should resolve the password command synchronously in the mock")

-- auth, and the one-element list
local newest = 0
api.albums("newest", function(albums)
	newest = #albums
end)
assert(newest == 1, "a single album object must normalise to a 1-element list")
assert(mock.requests[1]:find("/rest/getAlbumList2?", 1, true), "unexpected URL: " .. mock.requests[1])
assert(mock.requests[1]:find("u=admin", 1, true), "missing user")
assert(mock.requests[1]:find("p=enc:733363723374", 1, true), "wrong password encoding: " .. mock.requests[1])
assert(not mock.requests[1]:find("example.test//", 1, true), "trailing slash not stripped")

-- search returns artists and albums
local artists, albums = 0, 0
api.search("one", function(foundArtists, foundAlbums)
	artists, albums = #foundArtists, #foundAlbums
	assert(foundArtists[1].name == "One", "artist list broken")
	assert(foundAlbums[1].name == "Solo", "album list broken")
end)
assert(artists == 1 and albums == 1, "search returned " .. artists .. "/" .. albums)

-- playback: mpv gets the tracks, playerctl stops the old one first
api.playAlbum("a1", function(ok) assert(ok, "playAlbum reported failure") end)
assert(#mock.ran == 3, "expected password + 2 subprocesses, got " .. #mock.ran)
assert(mock.ran[2][1] == "playerctl" and mock.ran[2][4] == "stop", "playerctl stop must come first")
local argv = last(mock.ran)
assert(argv[1] == "mpv", "mpv not started")
local function argWithPrefix(prefix: string): string?
	for _, arg in ipairs(argv) do
		if type(arg) == "string" and arg:sub(1, #prefix) == prefix then
			return arg
		end
	end
	return nil
end
-- Each track is its own --{ ... --} group: mpv would otherwise label the stream
-- with its URL.
assert(argWithPrefix("--playlist=") == nil, "tracks must not go through a playlist file")
local urls = 0
for i, arg in ipairs(argv) do
	if arg:find("/rest/stream?", 1, true) then
		urls = urls + 1
		assert(argv[i - 2] == "--{", "stream URL outside a per-file group: " .. arg)
		assert((argv[i - 1] or ""):find("--force-media-title=", 1, true) == 1, "no title for " .. arg)
	end
end
assert(urls == 2, "expected 2 stream URLs, got " .. urls)
assert(
	argWithPrefix("--force-media-title=") == "--force-media-title=Artist One - Song One",
	"title must be artist first: " .. tostring(argWithPrefix("--force-media-title="))
)
-- The album cover must ride along, otherwise mpv-mpris has no mpris:artUrl and
-- the shell's media widget shows a placeholder.
assert(
	argWithPrefix("--cover-art-files=") == "--cover-art-files=" .. mock.downloads[1].dest,
	"cover not passed to mpv: " .. tostring(argWithPrefix("--cover-art-files="))
)

-- covers: URL shape, then the cache hit
assert(
	mock.downloads[1].url:find("getCoverArt", 1, true) and mock.downloads[1].url:find("id=al%-a1_x"),
	"bad cover URL: " .. mock.downloads[1].url
)
assert(api.cover("al-a1_x", function() end) == mock.downloads[1].dest, "cache miss after the download")

-- An uncached cover returns nil and starts a download whose callback reports the
-- path; the next call finds it on disk.
local downloaded: string? = nil
assert(api.cover("al-new_x", function(path) downloaded = path end) == nil, "an uncached cover must return nil")
assert(downloaded == mock.downloads[2].dest, "the download callback must report the cached path")
assert(api.cover("al-new_x", function() end) == mock.downloads[2].dest, "second cover call must hit the cache")

-- artists play the server's top songs, first track's cover as art
local downloadsBefore = #mock.downloads
api.playArtist("One")
assert(last(mock.requests):find("getTopSongs", 1, true), "artist playback should use getTopSongs")
assert(#mock.downloads == downloadsBefore + 1, "artist playback should fetch a cover")
local artistCover: string? = nil
for _, arg in ipairs(last(mock.ran)) do
	if type(arg) == "string" and arg:find("^%-%-cover%-art%-files=") then
		artistCover = arg
	end
end
assert(
	artistCover == "--cover-art-files=" .. mock.downloads[#mock.downloads].dest,
	"artist playback has no art: " .. tostring(artistCover)
)

-- cover downloads are capped: a panel row starts one per album, and a burst
-- starves the host's HTTP client, which stalls the list or search behind it
mock.deferDownloads = true
for i = 1, 6 do
	api.cover("cap-" .. i, function() end)
end
assert(#mock.pendingDownloads == 3, "expected 3 in-flight cover downloads, got " .. #mock.pendingDownloads)
mock.completeDownload()
assert(#mock.pendingDownloads == 3, "a finished download must let the next one start")
for _ = 1, 10 do
	mock.completeDownload()
end
assert(#mock.pendingDownloads == 0, "download queue did not drain")
mock.deferDownloads = false

print("ok: api.luau")
