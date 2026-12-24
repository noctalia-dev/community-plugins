--!nonstrict
-- sync.luau
-- Headless service for World Radio.
--
-- The panel only runs while it is open, but the radio keeps playing after it
-- closes. mpv is launched with the whole station queue as a playlist, so its
-- own MPRIS Next/Previous controls can move between stations without the panel.
-- This service follows those changes (radio.lua records the current playlist
-- position in now.json), keeps playing.json pointing at the station that is
-- actually playing, publishes the "playing" state used by the bar widget, and
-- turns wheel gestures from the widget into MPRIS Next/Previous calls.

noctalia.setUpdateInterval(1000)

local dataDir
local function getDataDir()
  if dataDir == nil then
    local ok, dir = pcall(noctalia.pluginDataDir)
    dataDir = (ok and type(dir) == "string" and dir ~= "") and dir or nil
  end
  if dataDir == nil then
    local ok, dir = pcall(noctalia.pluginDir)
    dataDir = (ok and dir) or "."
  end
  return dataDir
end

local function playingPath()
  return getDataDir() .. "/playing.json"
end

local function nowPath()
  return getDataDir() .. "/now.json"
end

local function flagEmoji(code)
  local letters = "ABCDEFGHIJKLMNOPQRSTUVWXYZ"
  local emojis = {}
  for i = 1, #letters do
    local cp = 127397 + letters:byte(i)
    local b0 = 0xF0 + math.floor(cp / 0x40000)
    local b1 = 0x80 + math.floor(math.floor(cp / 0x1000) % 0x40)
    local b2 = 0x80 + math.floor(math.floor(cp / 0x40) % 0x40)
    local b3 = 0x80 + (cp % 0x40)
    emojis[letters:sub(i, i)] = string.char(b0, b1, b2, b3)
  end
  code = tostring(code or ""):upper()
  local e1, e2 = emojis[code:sub(1, 1)], emojis[code:sub(2, 2)]
  if e1 == nil or e2 == nil then
    return ""
  end
  return e1 .. e2
end

local playingRaw = nil
local playingData = nil
local publishedKey = nil

local function publish(station, session, pos)
  local name = type(station.name) == "string" and station.name or ""
  local uuid = type(station.uuid) == "string" and station.uuid or ""
  local url = type(station.url) == "string" and station.url or ""
  local flag = flagEmoji(station.countrycode)
  local key = table.concat({ name, uuid, url, flag, tostring(session or ""), tostring(pos or "") }, "\0")
  if key == publishedKey then
    return
  end
  publishedKey = key
  noctalia.state.set("playing", {
    name = name,
    uuid = uuid,
    url = url,
    flag = flag,
    session = session or "",
    pos = pos or -1,
  })
end

local function publishEmpty()
  if publishedKey == "" then
    return
  end
  publishedKey = ""
  noctalia.state.set("playing", { name = "", uuid = "", url = "", flag = "", session = "", pos = -1 })
end

local function loadPlaying()
  local raw = noctalia.readFile(playingPath())
  if raw == playingRaw then
    return
  end
  if raw == nil then
    playingRaw = nil
    playingData = nil
    return
  end
  local ok, val = pcall(noctalia.json.decode, raw)
  if not ok or type(val) ~= "table" or type(val.station) ~= "table" then
    -- Possibly caught mid-write; retry on the next tick.
    playingRaw = nil
    playingData = nil
    return
  end
  playingRaw = raw
  playingData = val
end

local function syncPlaying()
  loadPlaying()
  local data = playingData
  if data == nil then
    publishEmpty()
    return
  end

  local session = type(data.session) == "string" and data.session or ""
  if session ~= "" then
    local rawNow = noctalia.readFile(nowPath())
    if rawNow ~= nil then
      local ok, nowVal = pcall(noctalia.json.decode, rawNow)
      if ok and type(nowVal) == "table" and nowVal.session == session then
        local pos = tonumber(nowVal.pos)
        local queue = data.queue
        local station = (pos ~= nil and type(queue) == "table") and queue[pos + 1] or nil
        if type(station) == "table" and type(station.uuid) == "string" then
          local current = data.station
          if type(current) ~= "table" or current.uuid ~= station.uuid then
            -- mpv moved to another playlist entry through MPRIS, so the
            -- persisted "current station" has to follow it.
            data.station = station
            local encodedOk, encoded = pcall(noctalia.json.encode, data)
            if encodedOk and encoded ~= nil then
              noctalia.writeFile(playingPath(), encoded)
              playingRaw = encoded
            end
          end
          publish(station, session, pos)
          return
        end
      end
    end
  end

  publish(data.station, session, nil)
end

-- ---------------------------------------------------------------------------
-- Discord Rich Presence (opt-in, off by default)
-- ---------------------------------------------------------------------------
-- Luau has no socket API, so discord-ipc.pl only holds the connection to the
-- local Discord client. Everything else happens here: the activity is built
-- from the playing station, the song radio.lua writes to song.txt, an album
-- cover looked up on iTunes/Deezer and the station logo, then written to a
-- small file in $XDG_RUNTIME_DIR (tmpfs, no disk writes) only when it changes:
-- application ID and activity JSON. The helper runs only while there is
-- something to show; removing the file stops it.

local DISCORD_CHECK_MS = 5000
-- After a station or song change, hold the update until the song, the cover
-- and the logo are known (at most this long). One complete update instead of
-- 3-4 partial ones also keeps Discord's rate limit from delaying it.
local DISCORD_SETTLE_MS = 4000
local DISCORD_CACHE_MAX = 200
local FAVICON_SERVICE = "https://www.google.com/s2/favicons?sz=256&domain="
local MPRIS_BUS_PREFIX = "org.mpris.MediaPlayer2.mpv.World_Radio"
local UUID_PATTERN = "^%x%x%x%x%x%x%x%x%-%x%x%x%x%-%x%x%x%x%-%x%x%x%x%-%x%x%x%x%x%x%x%x%x%x%x%x$"

local hasPerl = noctalia.commandExists("perl")

local discord = {
  enabled = nil,
  badIdLogged = false,
  content = nil, -- last written client id + activity
  checkedMs = nil,
  mpvAlive = false,
  ffplayAlive = false,
  helperAlive = false,
  startedKey = nil,
  startedMs = 0,
  songKey = nil,
  changedMs = 0,
  covers = {}, -- normalized song -> { url, album } | false
  coverCount = 0,
  logos = {}, -- logo url -> true | false
  favicons = {}, -- host -> favicon url | false
  pending = {},
}

local function shellQuote(s)
  return "'" .. tostring(s):gsub("'", "'\\''") .. "'"
end

local function runtimeDir()
  local dir = noctalia.getenv("XDG_RUNTIME_DIR")
  return (type(dir) == "string" and dir ~= "") and dir or "/tmp"
end

local function controlPath()
  return runtimeDir() .. "/noctalia-world-radio-discord.txt"
end

local function jsonString(s)
  local escaped = tostring(s or ""):gsub('[%c"\\]', function(c)
    if c == '"' then
      return '\\"'
    elseif c == "\\" then
      return "\\\\"
    end
    return string.format("\\u%04x", string.byte(c))
  end)
  return '"' .. escaped .. '"'
end

-- Discord wants 2..128 characters for text fields.
local function clip(value, limit)
  limit = limit or 128
  value = tostring(value or ""):gsub("%s+", " ")
  value = value:gsub("^ ", ""):gsub(" $", "")
  local n = utf8.len(value)
  if n == nil then
    value = value:sub(1, limit)
  elseif n > limit then
    value = value:sub(1, utf8.offset(value, limit) - 1) .. "…"
  elseif n == 1 then
    value = value .. " "
  end
  return value
end

local function httpGet(url, cb)
  local started = noctalia.http({
    url = url,
    headers = { "User-Agent: world-radio-discord" },
    follow_redirects = true,
  }, cb)
  if not started then
    cb(nil)
  end
end

-- PNG, JPEG, GIF or WebP; Discord cannot show ICO/SVG favicons.
local function looksLikeImage(body)
  if type(body) ~= "string" or #body < 12 then
    return false
  end
  local h = body:sub(1, 12)
  return h:sub(1, 4) == "\137PNG"
    or h:sub(1, 3) == "\255\216\255"
    or h:sub(1, 4) == "GIF8"
    or (h:sub(1, 4) == "RIFF" and h:sub(9, 12) == "WEBP")
end

-- Station logos from radio-browser are often dead links, and Discord shows a
-- "?" for an image it cannot load, so each one is checked once.
-- Returns url (usable), nil + true (still checking), or nil (none).
local function stationLogo(station)
  for _, field in ipairs({ "favicon", "cover", "coverAuto" }) do
    local url = station[field]
    if type(url) == "string" and url:match("^https?://") and #url <= 300 then
      local known = discord.logos[url]
      if known == true then
        return url
      elseif known == nil then
        if not discord.pending[url] then
          discord.pending[url] = true
          httpGet(url, function(r)
            discord.pending[url] = nil
            discord.logos[url] = (r ~= nil and r.ok and r.status == 200 and looksLikeImage(r.body)) or false
          end)
        end
        return nil, true
      end
    end
  end
  return nil
end

-- Favicon of the site behind a URL (stream.ehr.lt -> ehr.lt first).
local function domainFavicon(url)
  local host = tostring(url or ""):match("^%a+://([^/:?#]+)")
  if host == nil or host:match("^[%d.]+$") then
    return nil
  end
  local known = discord.favicons[host]
  if known ~= nil then
    return known or nil
  end
  if discord.pending[host] then
    return nil, true
  end
  discord.pending[host] = true
  local labels = {}
  for label in host:gmatch("[^.]+") do
    table.insert(labels, label)
  end
  local candidates = {}
  for i = #labels - 1, 1, -1 do
    table.insert(candidates, table.concat(labels, ".", i))
  end
  local function try(index)
    local domain = candidates[index]
    if domain == nil then
      discord.pending[host] = nil
      discord.favicons[host] = false
      return
    end
    local favicon = FAVICON_SERVICE .. domain
    httpGet(favicon, function(r)
      if r ~= nil and r.ok and r.status == 200 then
        discord.pending[host] = nil
        discord.favicons[host] = favicon
      else
        -- 404 means the service only has its generic globe for that domain.
        try(index + 1)
      end
    end)
  end
  try(1)
  return nil, true
end

-- Returns url, or nil + true while still checking.
local function stationImage(station)
  local logo, pending = stationLogo(station)
  if logo ~= nil or pending then
    return logo, pending
  end
  local sources = {}
  for _, field in ipairs({ "favicon", "cover", "coverAuto", "url" }) do
    if type(station[field]) == "string" and station[field] ~= "" then
      table.insert(sources, station[field])
    end
  end
  for _, url in ipairs(sources) do
    local favicon, waiting = domainFavicon(url)
    if favicon ~= nil or waiting then
      return favicon, waiting
    end
  end
  return nil
end

-- ---- album cover lookup ----------------------------------------------------

-- string.lower only folds ASCII, but stations often send names like "JUSTĖ"
-- in capitals while the catalogs spell them "Justė". Fold Latin-1, Latin
-- Extended-A, Greek and Cyrillic capitals too.
local function lowerCodepoint(c)
  if c < 0x80 then
    return (c >= 0x41 and c <= 0x5A) and c + 0x20 or c
  elseif c >= 0xC0 and c <= 0xDE and c ~= 0xD7 then
    return c + 0x20
  elseif c >= 0x100 and c <= 0x17F then
    if c == 0x178 then
      return 0xFF
    elseif (c <= 0x137 or (c >= 0x14A and c <= 0x177)) and c % 2 == 0 then
      return c + 1
    elseif ((c >= 0x139 and c <= 0x148) or c >= 0x179) and c % 2 == 1 then
      return c + 1
    end
  elseif c >= 0x391 and c <= 0x3AB and c ~= 0x3A2 then
    return c + 0x20
  elseif c >= 0x410 and c <= 0x42F then
    return c + 0x20
  elseif c >= 0x400 and c <= 0x40F then
    return c + 0x50
  end
  return c
end

-- Base letters for lowercase U+00E0..U+00FF and U+0100..U+017F, so that
-- "ROSE" matches "ROSÉ" and "Juste" matches "Justė" ("_" = leave as is).
local FOLD_LATIN1 = "aaaaaaaceeeeiiiidnooooo_ouuuuyty"
local FOLD_LATIN_EXT_A = "aaaaaaccccccccddddeeeeeeeeeegggggggghhhhiiiiiiiiiiiijjkkkllllllllllnnnnnnnnnoooooooorrrrrrssssssssttttttuuuuuuuuuuuuwwyyyzzzzzzs"

local function foldCodepoint(c)
  if c >= 0xE0 and c <= 0xFF then
    local base = FOLD_LATIN1:sub(c - 0xDF, c - 0xDF)
    return base ~= "_" and string.byte(base) or c
  elseif c >= 0x100 and c <= 0x17F then
    return string.byte(FOLD_LATIN_EXT_A, c - 0xFF)
  end
  return c
end

-- Lowercase, and without diacritics when `fold` is set.
local function lowerUtf8(text, fold)
  if utf8.len(text) == nil then
    return text:lower()
  end
  local out = {}
  for _, c in utf8.codes(text) do
    c = lowerCodepoint(c)
    if fold then
      c = foldCodepoint(c)
    end
    table.insert(out, utf8.char(c))
  end
  return table.concat(out)
end

local function norm(text)
  text = lowerUtf8(tostring(text or ""), true):gsub("’", "'")
  text = text:gsub("%b()", " "):gsub("%b[]", " ")
  text = text:gsub("%f[%w]feat%.?%s.*", " "):gsub("%f[%w]ft%.?%s.*", " "):gsub("%f[%w]featuring%s.*", " ")
  text = text:gsub("%p", " "):gsub("%s+", " ")
  return (text:gsub("^ ", ""):gsub(" $", ""))
end

-- "Artist - Title" -> artist, title
local function splitSong(song)
  for _, sep in ipairs({ " - ", " – ", " — " }) do
    local at = string.find(song, sep, 1, true)
    if at ~= nil then
      local artist = noctalia.string.trim(song:sub(1, at - 1))
      local title = noctalia.string.trim(song:sub(at + #sep))
      if artist ~= "" and title ~= "" then
        return artist, title
      end
    end
  end
  return nil
end

local function contains(a, b)
  return string.find(a, b, 1, true) ~= nil
end

local function songMatches(wantArtist, wantTitle, artist, title)
  local a, t, ga, gt = norm(wantArtist), norm(wantTitle), norm(artist), norm(title)
  if a == "" or t == "" or ga == "" or gt == "" then
    return false
  end
  local artistOk = contains(ga, a) or contains(a, ga) or a:match("^%S+") == ga:match("^%S+")
  local titleOk = contains(gt, t) or contains(t, gt)
  return artistOk and titleOk
end

local function decodeJson(r)
  if r == nil or not r.ok or r.status ~= 200 then
    return nil
  end
  local ok, value = pcall(noctalia.json.decode, r.body)
  return ok and type(value) == "table" and value or nil
end

local function itunesCover(artist, title, cb)
  local url = "https://itunes.apple.com/search?entity=song&limit=10&term="
    .. noctalia.string.urlEncode(artist .. " " .. norm(title))
  httpGet(url, function(r)
    local data = decodeJson(r)
    for _, item in ipairs(data and data.results or {}) do
      local art = type(item) == "table" and item.artworkUrl100 or nil
      if type(art) == "string" and songMatches(artist, title, item.artistName, item.trackName) then
        cb({ url = (art:gsub("100x100bb", "600x600bb")), album = tostring(item.collectionName or "") })
        return
      end
    end
    cb(nil)
  end)
end

local function deezerCover(artist, title, cb)
  local query = 'artist:"' .. artist .. '" track:"' .. norm(title) .. '"'
  httpGet("https://api.deezer.com/search?limit=10&q=" .. noctalia.string.urlEncode(query), function(r)
    local data = decodeJson(r)
    for _, item in ipairs(data and data.data or {}) do
      local album = type(item) == "table" and type(item.album) == "table" and item.album or {}
      local art = album.cover_xl or album.cover_big
      local itemArtist = type(item.artist) == "table" and item.artist.name or ""
      if type(art) == "string" and songMatches(artist, title, itemArtist, item.title) then
        cb({ url = art, album = tostring(album.title or "") })
        return
      end
    end
    cb(nil)
  end)
end

-- Returns { url, album } once found, nil + true while looking it up, or nil.
local function songCover(song)
  local artist, title = splitSong(song)
  if artist == nil then
    return nil
  end
  local key = (artist .. "\0" .. title):lower()
  local known = discord.covers[key]
  if known ~= nil then
    return known or nil
  end
  if discord.pending[key] then
    return nil, true
  end
  discord.pending[key] = true
  local function done(found)
    discord.pending[key] = nil
    if discord.coverCount >= DISCORD_CACHE_MAX then
      discord.covers = {}
      discord.coverCount = 0
    end
    discord.covers[key] = found or false
    discord.coverCount += 1
  end
  itunesCover(artist, title, function(found)
    if found ~= nil then
      done(found)
    else
      deezerCover(artist, title, done)
    end
  end)
  return nil, true
end

-- ---- activity ---------------------------------------------------------------

local currentStation = function()
  local data = playingData
  return type(data) == "table" and type(data.station) == "table" and data.station or nil
end

local function radioPaused()
  local ok, player = pcall(noctalia.mediaPlayer)
  if not ok or type(player) ~= "table" or type(player.busName) ~= "string" then
    return false
  end
  return player.busName:sub(1, #MPRIS_BUS_PREFIX) == MPRIS_BUS_PREFIX and player.status ~= "Playing"
end

-- The current song and the time song.txt was last written (ms, 0 if unknown).
local function readSong()
  local path = getDataDir() .. "/song.txt"
  local raw = noctalia.readFile(path) or ""
  -- Some stations append tags such as "/2025.10/" to the title.
  raw = raw:gsub("%s*/[^/]*/%s*$", "")
  local info = noctalia.fileInfo(path)
  local mtime = type(info) == "table" and tonumber(info.mtime) or 0
  return clip(raw), mtime * 1000
end

-- The activity as JSON (nil when there is nothing to show), and whether
-- something it should contain is still being looked up.
local function buildActivity()
  local station = currentStation()
  if station == nil or not (discord.mpvAlive or discord.ffplayAlive) or radioPaused() then
    return nil
  end

  local now = math.floor(noctalia.nowMs())
  local waiting = false
  local name = clip(type(station.name) == "string" and station.name ~= "" and station.name or "Radio")
  local flag = flagEmoji(station.countrycode)
  local stationLine = flag ~= "" and (flag .. " " .. name) or name

  local key = tostring(station.uuid or name)
  if discord.startedKey ~= key then
    discord.startedKey = key
    discord.startedMs = now
    discord.changedMs = now
  end

  local song, songWrittenMs = "", 0
  if discord.mpvAlive then
    song, songWrittenMs = readSong()
  end
  if now - discord.startedMs < DISCORD_SETTLE_MS then
    -- Right after a switch song.txt may still hold the previous station's
    -- song, and the stream's own metadata takes a moment to arrive.
    if songWrittenMs < discord.startedMs - 1000 then
      song = ""
    end
    if song == "" and discord.mpvAlive then
      waiting = true
    end
  end
  if song ~= discord.songKey then
    discord.songKey = song
    discord.changedMs = now
  end

  local fields = {
    '"type":2', -- Listening
    '"timestamps":{"start":' .. string.format("%d", discord.startedMs) .. "}",
  }
  if song ~= "" then
    table.insert(fields, '"details":' .. jsonString(song))
    table.insert(fields, '"state":' .. jsonString(clip(stationLine)))
    table.insert(fields, '"status_display_type":1') -- "Listening to <station>"
  else
    table.insert(fields, '"details":' .. jsonString(name))
    table.insert(fields, '"state":' .. jsonString(clip(flag ~= "" and (flag .. " Live radio") or "Live radio")))
    table.insert(fields, '"status_display_type":2')
  end

  local cover, coverPending = nil, false
  if song ~= "" then
    cover, coverPending = songCover(song)
  end
  waiting = waiting or coverPending == true
  if cover ~= nil then
    -- Album cover large; the corner only gets a real station logo, a site
    -- favicon looks bad at that size.
    local assets = '"large_image":' .. jsonString(cover.url) .. ',"large_text":' .. jsonString(clip(cover.album ~= "" and cover.album or song))
    local logo, logoPending = stationLogo(station)
    waiting = waiting or logoPending == true
    if logo ~= nil then
      assets ..= ',"small_image":' .. jsonString(logo) .. ',"small_text":' .. jsonString(name)
    end
    table.insert(fields, '"assets":{' .. assets .. "}")
  else
    local image, imagePending = stationImage(station)
    waiting = waiting or imagePending == true
    if image ~= nil then
      -- No large_text here: Discord shows it as a third line, which would
      -- repeat the station name.
      table.insert(fields, '"assets":{"large_image":' .. jsonString(image) .. "}")
    end
  end

  local uuid = tostring(station.uuid or "")
  if uuid:match(UUID_PATTERN) then
    table.insert(fields, '"buttons":[{"label":"Open station","url":'
      .. jsonString("https://www.radio-browser.info/history/" .. uuid) .. "}]")
  end
  return "{" .. table.concat(fields, ",") .. "}", waiting
end

-- ---- process checks and helper ---------------------------------------------

local function refreshProcesses()
  noctalia.processMatches(function(matched)
    discord.mpvAlive = matched
  end, "mpv", "--audio-client-name=World Radio")
  local station = currentStation()
  if station ~= nil and type(station.url) == "string" and station.url ~= "" then
    noctalia.processMatches(function(matched)
      discord.ffplayAlive = matched
    end, "ffplay", station.url)
  else
    discord.ffplayAlive = false
  end
  noctalia.processMatches(function(matched)
    discord.helperAlive = matched
  end, "discord-ipc.pl", controlPath())
end

local function startHelper()
  local ok, dir = pcall(noctalia.pluginDir)
  if not ok or type(dir) ~= "string" or dir == "" or not hasPerl then
    return
  end
  local helper = dir .. "/discord-ipc.pl"
  if not noctalia.fileExists(helper) then
    return
  end
  discord.helperAlive = true -- until the next process check says otherwise
  noctalia.runAsync("exec perl " .. shellQuote(helper) .. " " .. shellQuote(controlPath())
    .. " >" .. shellQuote(runtimeDir() .. "/noctalia-world-radio-discord.log") .. " 2>&1")
end

local function syncDiscord()
  local enabled = noctalia.getConfig("discord_rpc") == true
  local clientId = noctalia.string.trim(tostring(noctalia.getConfig("discord_client_id") or ""))
  if enabled and not clientId:match("^%d+$") then
    if not discord.badIdLogged then
      discord.badIdLogged = true
      noctalia.log("world-radio: Discord Rich Presence needs a numeric Discord application ID")
    end
    enabled = false
  elseif enabled then
    discord.badIdLogged = false
  end

  if not enabled then
    if discord.enabled ~= false then
      -- Also runs once at startup, so a helper left from an earlier session stops.
      discord.enabled = false
      discord.content = nil
      if noctalia.fileExists(controlPath()) then
        noctalia.removeFile(controlPath())
      end
    end
    return
  end
  discord.enabled = true

  local now = noctalia.nowMs()
  if discord.checkedMs == nil or now - discord.checkedMs >= DISCORD_CHECK_MS then
    discord.checkedMs = now
    refreshProcesses()
  end

  local activity, waiting = buildActivity()
  if activity ~= nil and waiting and now - discord.changedMs < DISCORD_SETTLE_MS then
    return -- keep showing the previous state for a moment
  end
  local content = clientId .. "\n" .. (activity or "")
  if content ~= discord.content then
    discord.content = content
    noctalia.writeFile(controlPath(), content .. "\n")
  end
  if activity ~= nil and not discord.helperAlive then
    startHelper()
  end
end

local discordErrorLogged = false

function update()
  syncPlaying()
  local ok, err = pcall(syncDiscord)
  if not ok and not discordErrorLogged then
    discordErrorLogged = true
    noctalia.log("world-radio: Discord Rich Presence failed: " .. tostring(err))
  end
end

-- ---------------------------------------------------------------------------
-- MPRIS transport (mpv-mpris)
-- ---------------------------------------------------------------------------

local hasGdbus = noctalia.commandExists("gdbus")

local function mprisCall(method)
  if not hasGdbus then
    return
  end
  noctalia.runAsync({
    "gdbus",
    "call",
    "--session",
    "--dest",
    "org.freedesktop.DBus",
    "--object-path",
    "/org/freedesktop/DBus",
    "--method",
    "org.freedesktop.DBus.ListNames",
  }, function(result)
    if result == nil or result.exitCode ~= 0 then
      return
    end
    local bus = nil
    for name in tostring(result.stdout or ""):gmatch("'([^']+)'") do
      if name:match("^org%.mpris%.MediaPlayer2%.mpv%.World_Radio") then
        bus = name
      end
    end
    if bus == nil then
      noctalia.log("world-radio: no MPRIS bus for " .. method)
      return
    end
    noctalia.log("world-radio: MPRIS " .. method .. " on " .. bus)
    noctalia.runAsync({
      "gdbus",
      "call",
      "--session",
      "--dest",
      bus,
      "--object-path",
      "/org/mpris/MediaPlayer2",
      "--method",
      "org.mpris.MediaPlayer2.Player." .. method,
    }, function(inner)
      if inner == nil or inner.exitCode ~= 0 then
        noctalia.log("world-radio: MPRIS " .. method .. " failed")
      else
        noctalia.log("world-radio: MPRIS " .. method .. " done")
      end
    end)
  end)
end

-- The bar widget publishes one request per scroll gesture, with a monotonic id
-- so a service restart or a burst cannot replay an old direction.
local lastSkipId = 0

noctalia.state.watch("skip_request", function(request)
  if type(request) ~= "table" then
    return
  end
  local id = tonumber(request.id)
  if id == nil or id <= lastSkipId then
    return
  end
  lastSkipId = id
  local dir = tonumber(request.dir) or 0
  if dir > 0 then
    mprisCall("Next")
  elseif dir < 0 then
    mprisCall("Previous")
  end
end)

-- Disabling or uninstalling the plugin must not leave the detached mpv playing.
function onExit(_signal, reason)
  if reason ~= "disable" and reason ~= "uninstall" then
    return
  end
  local pidFile = shellQuote(getDataDir() .. "/player.pid")
  noctalia.runAsync(
    "pid=$(cat " .. pidFile .. " 2>/dev/null); "
    .. "case \"$(cat /proc/$pid/comm 2>/dev/null)\" in mpv|ffplay) kill \"$pid\" 2>/dev/null;; esac"
  )
  pcall(noctalia.removeFile, playingPath())
  pcall(noctalia.removeFile, nowPath())
end

function onIpc(event, payload)
  local ev = tostring(event or ""):lower()
  local arg = type(payload) == "string" and payload:lower() or ""
  if ev == "next" or ev == "skip" or arg == "next" then
    mprisCall("Next")
  elseif ev == "previous" or ev == "prev" or arg == "previous" or arg == "prev" then
    mprisCall("Previous")
  end
end
