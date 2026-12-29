-- Offline launcher tests. Run from the repo root: lua spotify/tests/test_launcher.lua
local directory = arg[0]:match("^(.*[/])") or ""
local requests, updates, notifications = {}, {}, {}
local payloads = {}
local launchAccepted = true

noctalia = {
  pluginDir = function() return "/tmp/plugin's path" end,
  string = { trim = function(value) return (value:gsub("^%s*(.-)%s*$", "%1")) end },
  json = { decode = function(value) return payloads[value], "Invalid JSON" end },
  runAsync = function(command, callback, timeout)
    if not launchAccepted then
      return false
    end
    table.insert(requests, { command = command, callback = callback, timeout = timeout })
    return true
  end,
  notifyError = function(title, detail)
    table.insert(notifications, { title = title, detail = detail })
  end,
}
launcher = {
  setResults = function(query, rows)
    table.insert(updates, { query = query, rows = rows })
  end,
}
dofile(directory .. "../launcher.luau")

local function last(items)
  return items[#items]
end

local commandPrefix = [[python3 '/tmp/plugin'"'"'s path/spotify_backend.py' ]]
onQuery("")
onQuery(" album: ")
onQuery(" Playlist:  ")
assert(#requests == 0 and last(updates).rows[1].id == "hint")
assert(last(updates).query == " Playlist:  " and last(updates).rows[1].query == "playlist: ")

onQuery("artist:Beyoncé track:What's")
assert(last(requests).command == commandPrefix .. [[search 'track' 'artist:Beyoncé track:What'"'"'s']])
assert(last(requests).timeout == 100000)
onQuery("  ALBUM: Discovery  ")
assert(last(requests).command == commandPrefix .. [[search 'album' 'Discovery']])
onQuery("playlist:Synthwave")
assert(last(requests).command == commandPrefix .. [[search 'playlist' 'Synthwave']])
onQuery("  ALBUM: Discovery  ")
assert(#requests == 4)

payloads.album = { { id = "album:abc123", title = "Example", subtitle = "", icon = "/tmp/cover" } }
requests[4].callback({ exitCode = 0, stdout = "album" })
local result = last(updates)
assert(result.query == "  ALBUM: Discovery  " and result.rows[1].id == "album:abc123")
assert(result.rows[1].icon == "/tmp/cover")
local updateCount = #updates
requests[1].callback({ exitCode = 1, stderr = "request failed" })
requests[2].callback({ exitCode = 0, stdout = "album" })
requests[3].callback({ timedOut = true })
assert(#updates == updateCount)

onQuery("playlist:Synthwave")
local inFlight = last(requests)
onQuery("playlist:")
updateCount = #updates
inFlight.callback({ exitCode = 1, stderr = "request failed" })
assert(#updates == updateCount)

payloads.empty = {}
onQuery("playlist:Synthwave")
last(requests).callback({ exitCode = 0, stdout = "empty" })
assert(last(updates).rows[1].title == "No Spotify playlists found")
onQuery("album:Discovery")
last(requests).callback({ exitCode = 1, stderr = " unavailable " })
assert(last(updates).rows[1].subtitle == "unavailable")

local requestCount = #requests
for _, id in ipairs({ "hint", "loading", "empty", "error" }) do
  onActivate(id)
end
assert(#requests == requestCount and #notifications == 0)
onActivate("artist:abc")
onActivate("playlist:invalid!")
assert(#requests == requestCount and #notifications == 2)

for _, kind in ipairs({ "track", "album", "playlist" }) do
  onActivate(kind .. ":abc123")
  local request = last(requests)
  assert(request.command == commandPrefix .. "play '" .. kind .. "' 'abc123'")
  assert(request.timeout == 75000)
  request.callback({ exitCode = 1, stderr = "" })
  assert(last(notifications).detail == "Spotify could not start this " .. kind .. ".")
end

launchAccepted = false
onQuery("daft punk")
assert(last(updates).rows[1].title == "Spotify search unavailable")
onActivate("track:abc")
assert(last(notifications).detail == "Could not start the playback helper.")

print("Spotify launcher checks passed")
