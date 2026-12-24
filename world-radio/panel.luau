-- panel.luau
-- World Radio: dashboard of countries, genres, station lists, favorites,
-- and local playback through mpv (falls back to ffplay).

local COUNTRIES_CACHE_AGE = 4 * 3600
local STATIONS_PAGE = 40
local COUNTRIES_PAGE = 50
local TOP_COUNTRIES = 12
local SEARCH_DEBOUNCE_MS = 350
local FAV_ANIM_MS = 500
local API_BASE = "https://all.api.radio-browser.info"
local USER_AGENT = "nilsonlinux/world-radio/1.2.0"

-- Noctalia gives each script callback a small CPU budget and disables a panel
-- that keeps overrunning it, so the work done per callback has to stay bounded.
-- (One table: the main chunk is close to Luau's limit on locals.)
local perf = {
  rowsPerPage = 40,     -- station rows built in a single render
  maxDownloads = 3,     -- favicon downloads in flight
  renderEveryMs = 150,  -- mini player animation while playing
  dirtyEveryMs = 50,    -- coalesced redraws (hover, finished downloads)
  countriesPerPage = 30,
  active = 0,
  queue = {},
  page = {},            -- current page per view
  wantNext = {},        -- views waiting on a fetch before turning the page
  dirty = false,
  lastRender = 0,
}

-- Ask for a redraw on a later frame; many requests collapse into one.
function perf.requestRender()
  perf.dirty = true
  panel.setNeedsFrameTick(true)
end

-- Run queued downloads, a few at a time.
function perf.pump()
  while perf.active < perf.maxDownloads and #perf.queue > 0 do
    local job = table.remove(perf.queue, 1)
    if job.wanted() then
      perf.active += 1
      local finished = false
      local function done(ok)
        if finished then
          return
        end
        finished = true
        perf.active -= 1
        job.done(ok)
        perf.pump()
      end
      if noctalia.download(job.url, job.dest, done) == false then
        done(false)
      end
    end
  end
end

local GENRES = {
  { name = "Rock",      icon = "guitar-pick", tag = "rock" },
  { name = "Pop",       icon = "star",        tag = "pop" },
  { name = "Jazz",      icon = "music",       tag = "jazz" },
  { name = "Classical", icon = "piano",       tag = "classical" },
  { name = "Electronic",icon = "disc",        tag = "electronic" },
  { name = "News",      icon = "news",        tag = "news" },
  { name = "Hip Hop",   icon = "microphone",  tag = "hiphop" },
  { name = "R&B",       icon = "headphones",  tag = "rnb" },
  { name = "Country",   icon = "flag",        tag = "country" },
  { name = "Folk",      icon = "leaf",        tag = "folk" },
  { name = "Reggae",    icon = "sunset",      tag = "reggae" },
  { name = "Metal",     icon = "flame",       tag = "metal" },
  { name = "Blues",     icon = "cloud-rain",  tag = "blues" },
  { name = "Punk",      icon = "bolt",        tag = "punk" },
  { name = "Latin",     icon = "sun",         tag = "latin" },
  { name = "Ambient",   icon = "cloud",       tag = "ambient" },
  { name = "Talk",      icon = "message-circle", tag = "talk" },
  { name = "Sports",    icon = "activity",    tag = "sports" },
  { name = "Dance",     icon = "music-bolt",  tag = "dance" },
  { name = "Alternative", icon = "refresh",   tag = "alternative" },
}

local DECADES = {
  { name = "50s",   icon = "disc", tag = "50s",   kind = "decade" },
  { name = "60s",   icon = "disc", tag = "60s",   kind = "decade" },
  { name = "70s",   icon = "disc", tag = "70s",   kind = "decade" },
  { name = "80s",   icon = "disc", tag = "80s",   kind = "decade" },
  { name = "90s",   icon = "disc", tag = "90s",   kind = "decade" },
  { name = "2000s", icon = "disc", tag = "2000s", kind = "decade" },
  { name = "2010s", icon = "disc", tag = "2010s", kind = "decade" },
  { name = "2020s", icon = "disc", tag = "2020s", kind = "decade" },
}

local playingStation = nil

local DECADE_ALIASES = {
  ["50s"]   = { "50s", "1950s", "50" },
  ["60s"]   = { "60s", "1960s", "60" },
  ["70s"]   = { "70s", "1970s", "70" },
  ["80s"]   = { "80s", "1980s", "80" },
  ["90s"]   = { "90s", "1990s", "90" },
  ["2000s"] = { "2000s", "00s", "2000" },
  ["2010s"] = { "2010s", "10s", "2010" },
  ["2020s"] = { "2020s", "20s", "2020" },
}

local function normalizeTag(s)
  return tostring(s or ""):lower():gsub("[^%w]", "")
end

local function stationMatchesChip(station, tag, isDecade)
  if station == nil or station.tags == nil then
    return false
  end
  for part in tostring(station.tags):gmatch("[^,;&%|/]+") do
    local t = normalizeTag(part)
    if t ~= "" then
      if isDecade then
        local aliases = DECADE_ALIASES[tag]
        if aliases ~= nil then
          for _, a in ipairs(aliases) do
            if t == normalizeTag(a) then
              return true
            end
          end
        end
      elseif t == normalizeTag(tag) then
        return true
      end
    end
  end
  return false
end

local function chipForPlayingStation()
  if playingStation == nil then
    return nil
  end
  for _, g in ipairs(GENRES) do
    if stationMatchesChip(playingStation, g.tag, false) then
      return g
    end
  end
  for _, d in ipairs(DECADES) do
    if stationMatchesChip(playingStation, d.tag, true) then
      return d
    end
  end
  return nil
end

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

local view = "dashboard"
local countries = nil
local stats = nil
local query = ""
local queryKey = 0
local stationQuery = ""
local stationQueryKey = 0

local selectedCode = nil
local selectedName = ""
local stations = nil
local stationsOffset = 0
local stationsDone = false
local stationsErr = false

local genreStations = nil
local genreOffset = 0
local genreDone = false
local genreErr = false
local genreQuery = ""
local genreQueryKey = 0
local selectedGenre = nil

local function chipActive(g)
  if selectedGenre ~= nil and selectedGenre.tag == g.tag then
    return true
  end
  return stationMatchesChip(playingStation, g.tag, g.kind == "decade")
end

local genreLoading = false

local countriesExpanded = false
local countriesShown = COUNTRIES_PAGE
local genresExpanded = false
local decadesExpanded = false

local globalSearch = ""
local globalSearchKey = 0
local globalResults = nil
local globalOffset = 0
local globalDone = false
local globalErr = false
local globalLoading = false
local globalSearchNonce = 0

local loading = false
local errorMessage = ""

local allStations = nil
local allOffset = 0
local allDone = false
local allErr = false
local allLoading = false
local allCountryShown = COUNTRIES_PAGE

local playingUuid = nil
local playingName = ""
local playingUrl = ""
-- Art file mpv was launched with for the current station. mpv-mpris caches
-- mpris:artUrl per stream path, so a cover that appears later only reaches the
-- media widget after a restart.
local playingArtPath = nil
local playQueue = nil
local playQueueView = nil
local playQueueDone = true
local playQueueOffset = 0
local playerSession = nil
local sessionCounter = 0
local revealNonce = 0
local favorites = {}
local thumbs = {}
local thumbPending = {}
local failedFavicons = {}
local customStations = {}
local customFormName = ""
local customFormUrl = ""
local customFormCover = ""
local customFormIndex = nil

local function saveCustomStations()
  local ok, encoded = pcall(noctalia.json.encode, customStations)
  if ok and encoded ~= nil then
    noctalia.writeFile(getDataDir() .. "/custom-stations.json", encoded)
  end
end

local currentSongTitle = ""
local lastSongPoll = 0
local SONG_POLL_INTERVAL = 3000
local MARQUEE_SPEED = 6

local hoveredKey = nil
local favAnimUuid = nil
local favAnimStart = 0

local LIVE_GREEN = "#22c55e"

local function startLivePulse()
  panel.setNeedsFrameTick(true)
end

local function stopLivePulse()
  if favAnimUuid == nil then
    panel.setNeedsFrameTick(false)
  end
end

local PULSE_MS = 900
local pulseStart = -1

local function easeOutCubic(p)
  return 1 - (1 - p) ^ 3
end

local function beginStatsPulse()
  pulseStart = noctalia.nowMs()
  panel.setNeedsFrameTick(true)
end

local function totalStationsNumber()
  if stats ~= nil and stats.stations ~= nil then
    return tonumber(stats.stations) or 0
  end
  if countries ~= nil then
    local sum = 0
    for _, c in ipairs(countries) do
      sum = sum + (tonumber(c.count) or 0)
    end
    return sum
  end
  return nil
end

local function totalCountriesNumber()
  if stats ~= nil and stats.countries ~= nil then
    return tonumber(stats.countries) or 0
  end
  if countries ~= nil then
    return #countries
  end
  return nil
end

local render
local renderDashboard
local renderCountry
local renderGenre
local renderFavorites
local renderCustom
local renderAddCustom
local renderMiniPlayer
local renderGlobalSearch
local renderCountrySearch
local renderAllStations
local renderAllCountries

local savePlayingState
local clearPlayingState
local playerAlive
local restorePlayingState
local ensureStationCountry
local resolveAutoCover
local ensurePlayQueue
local startPlayerProcess
local writePlaylist

local function tr(key, subst)
  if subst == nil then
    return noctalia.tr(key)
  end
  return noctalia.tr(key, subst)
end

local function shellQuote(s)
  return "'" .. tostring(s):gsub("'", "'\\''") .. "'"
end

local function playlistPath()
  return getDataDir() .. "/queue.m3u"
end

local function coversPath()
  return getDataDir() .. "/covers.txt"
end

local function nowPath()
  return getDataDir() .. "/now.json"
end

local function songPath()
  return getDataDir() .. "/song.txt"
end

local function getPluginDir()
  local ok, dir = pcall(noctalia.pluginDir)
  if ok and type(dir) == "string" and dir ~= "" then
    return dir
  end
  return nil
end

local function newSession()
  sessionCounter = sessionCounter + 1
  return string.format("s%d-%d", math.floor(noctalia.nowMs()), sessionCounter)
end

local playerName = noctalia.commandExists("mpv") and "mpv" or "ffplay"
local playerArgs = playerName == "mpv" and "--no-video --no-terminal" or "-nodisp -loglevel quiet -autoexit"

-- Playback volume (0-100) and mute, shared with the bundled mpv helper through
-- volume.txt ("<volume> <muted 0|1>"). radio.lua polls that file, so the mini
-- player's slider changes the running stream without restarting it.
local DEFAULT_VOLUME = 85
local playerVolume = DEFAULT_VOLUME
local playerMuted = false

local function volumePath()
  return getDataDir() .. "/volume.txt"
end

local function loadVolume()
  local raw = noctalia.readFile(volumePath())
  if raw == nil then
    return
  end
  local vol, muted = tostring(raw):match("^%s*(%d+)%s*(%d?)")
  vol = tonumber(vol)
  if vol ~= nil then
    playerVolume = math.max(0, math.min(100, math.floor(vol)))
  end
  playerMuted = muted == "1"
end

loadVolume()

-- Noctalia's media panel only reads MPRIS. mpv needs the mpv-mpris plugin to
-- register itself there; without it the panel reports "nothing playing".
-- mpv auto-loads mpris.so from these directories, so an explicit --script is
-- only needed when the plugin lives elsewhere (e.g. /usr/lib/mpv-mpris).
local MEDIA_PLAYER_NAME = "World Radio"
local mprisMissingWarned = false

local function mprisScriptPath()
  local function exists(path)
    return type(path) == "string" and path ~= "" and noctalia.fileExists(path)
  end

  local autoPaths = {
    "/etc/mpv/scripts/mpris.so",
    noctalia.expandPath("~/.config/mpv/scripts/mpris.so"),
  }
  local configHome = noctalia.getenv("XDG_CONFIG_HOME")
  if configHome ~= nil and configHome ~= "" then
    table.insert(autoPaths, configHome .. "/mpv/scripts/mpris.so")
  end
  for _, path in ipairs(autoPaths) do
    if exists(path) then
      return nil, true
    end
  end

  local candidates = {
    "/usr/lib/mpv-mpris/mpris.so",
    getDataDir() .. "/mpris.so",
  }
  local ok, dir = pcall(noctalia.pluginDir)
  if ok and type(dir) == "string" and dir ~= "" then
    table.insert(candidates, dir .. "/mpris.so")
  end
  for _, path in ipairs(candidates) do
    if exists(path) then
      return path, true
    end
  end
  return nil, false
end

local FLAG_EMOJIS = {}
do
  local letters = "ABCDEFGHIJKLMNOPQRSTUVWXYZ"
  for i = 1, #letters do
    local letter = letters:sub(i, i)
    local cp = 127397 + letter:byte()
    local b0 = 0xF0 + math.floor(cp / 0x40000)
    local b1 = 0x80 + math.floor(math.floor(cp / 0x1000) % 0x40)
    local b2 = 0x80 + math.floor(math.floor(cp / 0x40) % 0x40)
    local b3 = 0x80 + (cp % 0x40)
    FLAG_EMOJIS[letter] = string.char(b0, b1, b2, b3)
  end
end

local function flagEmoji(code)
  code = tostring(code or ""):upper()
  local e1, e2 = FLAG_EMOJIS[code:sub(1, 1)], FLAG_EMOJIS[code:sub(2, 2)]
  if e1 == nil or e2 == nil then
    return ""
  end
  return e1 .. e2
end

local function readCachedJson(name, maxAge)
  local path = getDataDir() .. "/" .. name
  local info = noctalia.fileInfo(path)
  if info == nil or info.mtime == nil then
    return nil
  end
  if os.time() - info.mtime > maxAge then
    return nil
  end
  local raw = noctalia.readFile(path)
  if raw == nil then
    return nil
  end
  local ok, val = pcall(noctalia.json.decode, raw)
  if ok then
    return val
  end
  return nil
end

local function writeCachedJson(name, value)
  local ok, encoded = pcall(noctalia.json.encode, value)
  if ok and encoded ~= nil then
    noctalia.writeFile(getDataDir() .. "/" .. name, encoded)
  end
end

local function httpJson(url, cb)
  noctalia.http({
    url = url,
    headers = { "Accept: application/json", "User-Agent: " .. USER_AGENT },
  }, function(res)
    if res == nil or res.ok ~= true then
      cb(nil)
      return
    end
    local ok, decoded = pcall(noctalia.json.decode, res.body)
    if ok then
      cb(decoded)
    else
      cb(nil)
    end
  end)
end

local function genreTag(name)
  for _, g in ipairs(GENRES) do
    if g.name == name then
      return g.tag
    end
  end
  return nil
end

local function fetchStats()
  httpJson(API_BASE .. "/json/stats", function(data)
    if data ~= nil then
      stats = {
        stations = tonumber(data.stations) or 0,
        countries = tonumber(data.countries) or 0,
      }
      writeCachedJson("stats.json", stats)
    end
    render()
  end)
end

local function sanitizeCountries(rawList)
  if type(rawList) ~= "table" then
    return nil
  end
  local list = {}
  local byIso = {}
  for _, c in ipairs(rawList) do
    local name = tostring(c.name or "")
    local iso = tostring(c.iso or ""):upper()
    local count = tonumber(c.count) or 0
    if name ~= "" and iso ~= "" then
      local prev = byIso[iso]
      if prev == nil then
        prev = { name = name, iso = iso, count = count }
        byIso[iso] = prev
        table.insert(list, prev)
      elseif count > prev.count then
        prev.count = count
        prev.name = name
      end
    end
  end
  table.sort(list, function(a, b) return a.count > b.count end)
  return list
end

local function fetchCountries()
  loading = true
  errorMessage = ""
  render()
  httpJson(API_BASE .. "/json/countries", function(data)
    if data == nil then
      if countries == nil then
        errorMessage = tr("panel.error_network")
      end
      loading = false
      render()
      return
    end
    local list = {}
    local byIso = {}
    for _, c in ipairs(data) do
      local name = tostring(c.name or c.country or "")
      local iso = tostring(c.iso_3166_1 or c.countrycode or "")
      if name ~= "" and iso ~= "" then
        local prev = byIso[iso]
        local count = tonumber(c.stationcount) or 0
        if prev == nil then
          prev = { name = name, iso = iso, count = count }
          byIso[iso] = prev
          table.insert(list, prev)
        elseif count > prev.count then
          prev.count = count
          prev.name = name
        end
      end
    end
    table.sort(list, function(a, b) return a.count > b.count end)
    countries = list
    loading = false
    writeCachedJson("countries.json", list)
    render()
    fetchStats()
  end)
end

local function fetchStations(offset)
  loading = true
  errorMessage = ""
  render()
  local url = string.format(
    "%s/json/stations/search?countrycode=%s&order=votes&reverse=true&hidebroken=true&limit=%d&offset=%d",
    API_BASE, noctalia.string.urlEncode(selectedCode), STATIONS_PAGE, offset
  )
  httpJson(url, function(data)
    loading = false
    if data == nil then
      if stations == nil then
        stationsErr = true
      end
      render()
      return
    end
    stations = stations or {}
    for _, s in ipairs(data) do
      local playUrl = (s.url_resolved ~= nil and s.url_resolved ~= "") and s.url_resolved or (s.url or "")
      local name = tostring(s.name or "")
      if name ~= "" and playUrl ~= "" then
        table.insert(stations, {
          uuid = tostring(s.stationuuid or ("s" .. tostring(#stations + 1))),
          name = name,
          url = playUrl,
          favicon = tostring(s.favicon or ""),
          codec = tostring(s.codec or ""),
          bitrate = tonumber(s.bitrate) or 0,
          votes = tonumber(s.votes) or 0,
          tags = tostring(s.tags or ""),
          countrycode = tostring(s.countrycode or ""),
        })
      end
    end
    stationsOffset = offset + #data
    stationsDone = #data < STATIONS_PAGE
    render()
  end)
end

local function fetchGenreStations(offset)
  genreLoading = true
  errorMessage = ""
  render()
  local tag = selectedGenre and selectedGenre.tag or ""
  local url = string.format(
    "%s/json/stations/search?tag=%s&order=votes&reverse=true&hidebroken=true&limit=%d&offset=%d",
    API_BASE, noctalia.string.urlEncode(tag), STATIONS_PAGE, offset
  )
  httpJson(url, function(data)
    genreLoading = false
    if data == nil then
      if genreStations == nil then
        genreErr = true
      end
      render()
      return
    end
    genreStations = genreStations or {}
    for _, s in ipairs(data) do
      local playUrl = (s.url_resolved ~= nil and s.url_resolved ~= "") and s.url_resolved or (s.url or "")
      local name = tostring(s.name or "")
      if name ~= "" and playUrl ~= "" then
        table.insert(genreStations, {
          uuid = tostring(s.stationuuid or ("gs" .. tostring(#genreStations + 1))),
          name = name,
          url = playUrl,
          favicon = tostring(s.favicon or ""),
          codec = tostring(s.codec or ""),
          bitrate = tonumber(s.bitrate) or 0,
          votes = tonumber(s.votes) or 0,
          tags = tostring(s.tags or ""),
          countrycode = tostring(s.countrycode or ""),
        })
      end
    end
    genreOffset = offset + #data
    genreDone = #data < STATIONS_PAGE
    render()
  end)
end

local function fetchGlobalSearch(offset)
  globalLoading = true
  globalErr = false
  render()
  local q = noctalia.string.trim(globalSearch)
  local url = string.format(
    "%s/json/stations/search?name=%s&order=votes&reverse=true&hidebroken=true&limit=%d&offset=%d",
    API_BASE, noctalia.string.urlEncode(q), STATIONS_PAGE, offset
  )
  httpJson(url, function(data)
    globalLoading = false
    if data == nil then
      if globalResults == nil then
        globalErr = true
      end
      render()
      return
    end
    globalResults = globalResults or {}
    for _, s in ipairs(data) do
      local playUrl = (s.url_resolved ~= nil and s.url_resolved ~= "") and s.url_resolved or (s.url or "")
      local name = tostring(s.name or "")
      if name ~= "" and playUrl ~= "" then
        table.insert(globalResults, {
          uuid = tostring(s.stationuuid or ("gsr" .. tostring(#globalResults + 1))),
          name = name,
          url = playUrl,
          favicon = tostring(s.favicon or ""),
          codec = tostring(s.codec or ""),
          bitrate = tonumber(s.bitrate) or 0,
          votes = tonumber(s.votes) or 0,
          tags = tostring(s.tags or ""),
          countrycode = tostring(s.countrycode or ""),
        })
      end
    end
    globalOffset = offset + #data
    globalDone = #data < STATIONS_PAGE
    render()
  end)
end

local function fetchAllStations(offset)
  allLoading = true
  errorMessage = ""
  render()
  local url = string.format(
    "%s/json/stations/search?order=votes&reverse=true&hidebroken=true&limit=%d&offset=%d",
    API_BASE, STATIONS_PAGE, offset
  )
  httpJson(url, function(data)
    allLoading = false
    if data == nil then
      if allStations == nil then
        allErr = true
      end
      render()
      return
    end
    allStations = allStations or {}
    for _, s in ipairs(data) do
      local playUrl = (s.url_resolved ~= nil and s.url_resolved ~= "") and s.url_resolved or (s.url or "")
      local name = tostring(s.name or "")
      if name ~= "" and playUrl ~= "" then
        table.insert(allStations, {
          uuid = tostring(s.stationuuid or ("as" .. tostring(#allStations + 1))),
          name = name,
          url = playUrl,
          favicon = tostring(s.favicon or ""),
          codec = tostring(s.codec or ""),
          bitrate = tonumber(s.bitrate) or 0,
          votes = tonumber(s.votes) or 0,
          tags = tostring(s.tags or ""),
          countrycode = tostring(s.countrycode or ""),
        })
      end
    end
    allOffset = offset + #data
    allDone = #data < STATIONS_PAGE
    render()
  end)
end

local function selectCountry(code, name)
  perf.page, perf.wantNext = {}, {}
  view = "country"
  selectedCode = code
  selectedName = name
  stations = nil
  stationsOffset = 0
  stationsDone = false
  stationsErr = false
  stationQuery = ""
  stationQueryKey = stationQueryKey + 1
  loading = false
  errorMessage = ""
  hoveredKey = nil
  render()
  fetchStations(0)
end

local function selectGenre(genre)
  perf.page, perf.wantNext = {}, {}
  view = "genre"
  selectedGenre = genre
  genreStations = nil
  genreOffset = 0
  genreDone = false
  genreErr = false
  genreQuery = ""
  genreQueryKey = genreQueryKey + 1
  genreLoading = false
  errorMessage = ""
  hoveredKey = nil
  render()
  fetchGenreStations(0)
end

local function openAllStations()
  perf.page, perf.wantNext = {}, {}
  view = "all_stations"
  allStations = nil
  allOffset = 0
  allDone = false
  allErr = false
  allLoading = false
  errorMessage = ""
  hoveredKey = nil
  render()
  fetchAllStations(0)
end

local function openAllCountries()
  perf.page.allc = nil
  view = "all_countries"
  allCountryShown = COUNTRIES_PAGE
  errorMessage = ""
  hoveredKey = nil
  render()
end

local function publishPlaying()
  noctalia.state.set("playing", {
    name = playingName,
    uuid = playingUuid or "",
    url = playingUrl,
    flag = flagEmoji(playingStation ~= nil and playingStation.countrycode or nil),
    session = playerSession or "",
  })
end

local function pollSongTitle()
  if playingUuid == nil then
    return
  end
  -- radio.lua mirrors mpv's ICY metadata to song.txt; force-media-title keeps
  -- the station name in MPRIS, so playerctl would never show the song there.
  local raw = noctalia.readFile(songPath())
  local title = noctalia.string.trim(raw or "")
  if title == playingName then
    title = ""
  end
  if title ~= currentSongTitle then
    currentSongTitle = title
    render()
  end
end

local function stopPlayback()
  playingUuid = nil
  playingName = ""
  playingUrl = ""
  playingStation = nil
  currentSongTitle = ""
  playQueue = nil
  playQueueView = nil
  playerSession = nil
  stopLivePulse()
  clearPlayingState()
  pcall(noctalia.removeFile, songPath())
  publishPlaying()
  noctalia.runAsync("kill $(cat " .. shellQuote(getDataDir() .. "/player.pid") .. " 2>/dev/null) 2>/dev/null")
  render()
end

local faviconJobs = {}
local artwork = { thumbGen = {}, jobs = {}, thumbExts = { "jpg", "png", "gif", "bmp", "webp" } }

local function artSource(station)
  if type(station.favicon) == "string" and station.favicon ~= "" then
    return station.favicon
  end
  if type(station.cover) == "string" and station.cover ~= "" then
    return station.cover
  end
  if type(station.coverAuto) == "string" then
    return station.coverAuto
  end
  return ""
end

function artwork.cachedThumb(uuid)
  if type(uuid) ~= "string" or uuid == "" then
    return nil
  end
  for _, ext in ipairs(artwork.thumbExts) do
    local path = getDataDir() .. "/thumbs/" .. uuid .. "." .. ext
    if noctalia.fileInfo(path) ~= nil then
      return path
    end
  end
  return nil
end

function artwork.thumbFor(uuid)
  if type(uuid) ~= "string" or uuid == "" then
    return nil
  end
  local path = thumbs[uuid]
  if path == false then
    return nil -- already looked up; a finished download overwrites this
  end
  if path ~= nil and noctalia.fileInfo(path) ~= nil then
    return path
  end
  path = artwork.cachedThumb(uuid)
  thumbs[uuid] = path or false
  return path
end

-- Cover URLs often carry no extension or the wrong one, so download to a
-- temporary file and pick the real extension from the image's magic bytes.
function artwork.sniffImageExt(path)
  local raw = noctalia.readFile(path)
  if type(raw) ~= "string" or #raw < 12 then
    return nil
  end
  if raw:sub(1, 8) == "\137PNG\r\n\26\n" then
    return "png"
  end
  if raw:sub(1, 4) == "GIF8" then
    return "gif"
  end
  if raw:sub(1, 2) == "BM" then
    return "bmp"
  end
  if raw:sub(1, 3) == "\255\216\255" then
    return "jpg"
  end
  if raw:sub(1, 4) == "RIFF" and raw:sub(9, 12) == "WEBP" then
    return "webp"
  end
  return nil
end

local function ensureFavicon(station, onDone)
  onDone = onDone or function() end
  local src = artSource(station)
  if src == "" then
    onDone(nil)
    return
  end
  if failedFavicons[station.uuid] then
    onDone(nil)
    return
  end
  local dest = artwork.thumbFor(station.uuid)
  if dest ~= nil then
    onDone(dest)
    return
  end
  local list = faviconJobs[station.uuid]
  if list ~= nil then
    if station.uuid == playingUuid then
      for i, job in ipairs(perf.queue) do
        if job.uuid == station.uuid then
          table.insert(perf.queue, 1, table.remove(perf.queue, i))
          break
        end
      end
    end
    table.insert(list, onDone)
    return
  end
  local gen = (artwork.thumbGen[station.uuid] or 0) + 1
  artwork.thumbGen[station.uuid] = gen
  list = { onDone }
  faviconJobs[station.uuid] = list
  thumbPending[station.uuid] = true
  local dir = getDataDir() .. "/thumbs"
  noctalia.mkdirAll(dir)
  local tmp = dir .. "/" .. station.uuid .. ".download"
  local job = { url = src, dest = tmp, uuid = station.uuid }
  function job.wanted()
    return artwork.thumbGen[station.uuid] == gen
  end
  function job.done(ok)
    if artwork.thumbGen[station.uuid] ~= gen then
      pcall(noctalia.removeFile, tmp)
      return
    end
    thumbPending[station.uuid] = nil
    faviconJobs[station.uuid] = nil
    local saved = nil
    if ok then
      local ext = artwork.sniffImageExt(tmp)
      if ext ~= nil then
        saved = dir .. "/" .. station.uuid .. "." .. ext
        if noctalia.fileInfo(saved) ~= nil then
          pcall(noctalia.removeFile, saved)
        end
        local moved = noctalia.renameFile(tmp, saved)
        if not moved then
          saved = nil
        end
      end
    end
    pcall(noctalia.removeFile, tmp)
    if saved ~= nil then
      thumbs[station.uuid] = saved
      failedFavicons[station.uuid] = nil
    else
      failedFavicons[station.uuid] = true
    end
    perf.requestRender()
    for _, cb in ipairs(list) do
      cb(saved)
    end
  end
  -- The station being played goes first.
  if station.uuid == playingUuid then
    table.insert(perf.queue, 1, job)
  else
    table.insert(perf.queue, job)
  end
  perf.pump()
end

local function loadFavicon(station)
  ensureFavicon(station, function() end)
end

local function clearArt(station)
  artwork.thumbGen[station.uuid] = (artwork.thumbGen[station.uuid] or 0) + 1
  faviconJobs[station.uuid] = nil
  thumbPending[station.uuid] = nil
  thumbs[station.uuid] = nil
  failedFavicons[station.uuid] = nil
  for _, ext in ipairs(artwork.thumbExts) do
    local path = getDataDir() .. "/thumbs/" .. station.uuid .. "." .. ext
    if noctalia.fileInfo(path) ~= nil then
      pcall(noctalia.removeFile, path)
    end
  end
  pcall(noctalia.removeFile, getDataDir() .. "/thumbs/" .. station.uuid .. ".download")
end

local playingPath = function()
  return getDataDir() .. "/playing.json"
end

savePlayingState = function()
  if playingUuid == nil then
    return
  end
  local ok, encoded = pcall(noctalia.json.encode, {
    station = playingStation,
    queue = playQueue,
    queueView = playQueueView,
    queueDone = playQueueDone,
    queueOffset = playQueueOffset,
    countryCode = selectedCode,
    countryName = selectedName,
    genre = selectedGenre,
    session = playerSession,
  })
  if ok and encoded ~= nil then
    noctalia.writeFile(playingPath(), encoded)
  end
end

clearPlayingState = function()
  noctalia.removeFile(playingPath())
  -- now.json belongs to the mpv process that is going away; leaving it behind
  -- would make the sync service read a position for the wrong session.
  noctalia.removeFile(nowPath())
end

playerAlive = function()
  local raw = noctalia.readFile(getDataDir() .. "/player.pid")
  local pid = tonumber((tostring(raw or ""):match("%d+")))
  if pid == nil or pid <= 0 then
    return false
  end
  return noctalia.fileExists("/proc/" .. tostring(pid))
end

restorePlayingState = function()
  if playingUuid ~= nil then
    return
  end
  if not playerAlive() then
    clearPlayingState()
    return
  end
  local raw = noctalia.readFile(playingPath())
  if raw == nil then
    return
  end
  local ok, val = pcall(noctalia.json.decode, raw)
  if not ok or type(val) ~= "table" or type(val.station) ~= "table" then
    return
  end
  local st = val.station
  if type(st.uuid) ~= "string" or type(st.url) ~= "string" then
    return
  end
  playingUuid = st.uuid
  playingName = tostring(st.name or "")
  playingUrl = st.url
  playingStation = st
  playerSession = type(val.session) == "string" and val.session ~= "" and val.session or nil
  ensureStationCountry(st)
  if type(val.queue) == "table" then
    playQueue = val.queue
  end
  playQueueView = val.queueView
  playQueueDone = not not val.queueDone
  playQueueOffset = tonumber(val.queueOffset) or 0
  if type(val.countryCode) == "string" then
    selectedCode = val.countryCode
    selectedName = tostring(val.countryName or "")
  end
  if type(val.genre) == "table" then
    selectedGenre = val.genre
  end
  -- Keep covers.txt aligned with the cached thumbnails even after a runtime
  -- restart, so a restarted helper applies the current artwork immediately.
  if playerName == "mpv" and type(playQueue) == "table" then
    writePlaylist()
  end
  if artSource(st) ~= "" then
    ensureFavicon(st, function(dest)
      if dest ~= nil then
        thumbs[st.uuid] = dest
      end
      render()
    end)
  else
    resolveAutoCover(st, function()
      render()
    end)
  end
  -- If the cover appeared while no panel runtime was alive, the running mpv
  -- still holds the old (or no) mpris:artUrl. The pid file marks when mpv was
  -- started, so a newer cached thumbnail means one restart is needed.
  local dest = artwork.thumbFor(st.uuid)
  if dest ~= nil and playerName == "mpv" then
    local artInfo = noctalia.fileInfo(dest)
    local pidInfo = noctalia.fileInfo(getDataDir() .. "/player.pid")
    if artInfo ~= nil and pidInfo ~= nil and artInfo.mtime > pidInfo.mtime + 2 then
      writePlaylist()
      startPlayerProcess(st, ensurePlayQueue(st), playerSession)
    else
      playingArtPath = dest
    end
  end
  publishPlaying()
  startLivePulse()
end

local function viewList(v)
  if v == "country" then
    return stations
  elseif v == "genre" then
    return genreStations
  elseif v == "favorites" then
    return favorites
  elseif v == "custom" then
    return customStations
  elseif v == "search" then
    return globalResults
  elseif v == "all_stations" then
    return allStations
  end
  return nil
end

local function sanitizePlaylistLine(value)
  return tostring(value or ""):gsub("[\r\n]+", " ")
end

local function coverFor(station)
  local path = artwork.thumbFor(station.uuid)
  if path ~= nil then
    return path
  end
  -- Placeholder keeps covers.txt aligned with playlist positions.
  return "-"
end

local function writeAtomic(path, content)
  local tmp = path .. ".tmp"
  local ok = noctalia.writeFile(tmp, content)
  if ok and noctalia.renameFile(tmp, path) then
    return
  end
  pcall(noctalia.removeFile, tmp)
  noctalia.writeFile(path, content)
end

local function saveVolume()
  writeAtomic(volumePath(), string.format("%d %d\n", playerVolume, playerMuted and 1 or 0))
end

local function setVolume(value)
  value = tonumber(value)
  if value == nil then
    return
  end
  value = math.max(0, math.min(100, math.floor(value + 0.5)))
  -- Moving the slider is an explicit request to hear the radio again.
  local unmute = playerMuted and value > 0
  if value == playerVolume and not unmute then
    return
  end
  playerVolume = value
  if unmute then
    playerMuted = false
  end
  saveVolume()
  render()
end

local function toggleMute()
  if playerMuted or playerVolume == 0 then
    playerMuted = false
    if playerVolume == 0 then
      playerVolume = DEFAULT_VOLUME
    end
  else
    playerMuted = true
  end
  saveVolume()
  render()
end

writePlaylist = function()
  local queue = playQueue or {}
  local lines = { "#EXTM3U" }
  local covers = {}
  for i, station in ipairs(queue) do
    local name = station.name
    if name == nil or name == "" then
      name = station.url
    end
    lines[#lines + 1] = "#EXTINF:-1," .. sanitizePlaylistLine(name)
    lines[#lines + 1] = sanitizePlaylistLine(station.url)
    covers[i] = coverFor(station)
  end
  writeAtomic(playlistPath(), table.concat(lines, "\n") .. "\n")
  writeAtomic(coversPath(), table.concat(covers, "\n") .. "\n")
end

function artwork.htmlDecode(value)
  if type(value) ~= "string" then
    return value
  end
  value = value:gsub("&amp;", "&")
  value = value:gsub("&#38;", "&")
  value = value:gsub("&quot;", '"')
  value = value:gsub("&#34;", '"')
  value = value:gsub("&#39;", "'")
  value = value:gsub("&#x27;", "'")
  return value
end

function artwork.firstMatch(body, patterns)
  for _, pattern in ipairs(patterns) do
    local value = body:match(pattern)
    if type(value) == "string" and value ~= "" then
      return artwork.htmlDecode(value)
    end
  end
  return nil
end

function artwork.absoluteUrl(base, ref)
  if type(ref) ~= "string" or ref == "" then
    return nil
  end
  if ref:match("^https?://") then
    return ref
  end
  if ref:sub(1, 2) == "//" then
    return "https:" .. ref
  end
  local root = base:match("^(https?://[^/]+)")
  if root == nil then
    return nil
  end
  if ref:sub(1, 1) == "/" then
    return root .. ref
  end
  return root .. "/" .. ref
end

function artwork.slugify(value)
  local text = tostring(value or ""):lower()
  text = text:gsub("[áàâãäå]", "a")
  text = text:gsub("[éèêë]", "e")
  text = text:gsub("[íìîï]", "i")
  text = text:gsub("[óòôõö]", "o")
  text = text:gsub("[úùûü]", "u")
  text = text:gsub("ç", "c")
  text = text:gsub("[^%w]+", "-")
  text = text:gsub("^%-+", ""):gsub("%-+$", "")
  return text
end

function artwork.httpGet(url, accept, cb)
  noctalia.http({
    url             = url,
    method          = "GET",
    headers         = { "Accept: " .. accept, "User-Agent: " .. USER_AGENT },
    follow_redirects = true,
  }, cb)
end

function artwork.radioBrowserCover(station, cb)
  local url = API_BASE .. "/json/stations/byurl?url=" .. noctalia.string.urlEncode(station.url)
  artwork.httpGet(url, "application/json", function(response)
    if not response.ok or response.status ~= 200 or type(response.body) ~= "string" then
      cb(nil)
      return
    end
    local ok, list = pcall(noctalia.json.decode, response.body)
    if not ok or type(list) ~= "table" then
      cb(nil)
      return
    end
    for _, entry in ipairs(list) do
      local favicon = type(entry) == "table" and entry.favicon or nil
      if type(favicon) == "string" and favicon ~= "" then
        cb(favicon)
        return
      end
    end
    cb(nil)
  end)
end

function artwork.zenoImage(body)
  -- Plain substring search is much cheaper than a pattern over the whole page,
  -- which matters for the runtime's small CPU budget per async callback.
  local marker = '"contentUrl":"'
  local at = string.find(body, marker .. "https://proxy.zeno.fm/content/stations/", 1, true)
  if at == nil then
    return nil
  end
  local start = at + #marker
  local stop = string.find(body, '"', start, true)
  if stop == nil then
    return nil
  end
  return string.sub(body, start, stop - 1)
end

function artwork.metaImage(body)
  -- Social-card tags live in <head>; scanning only the beginning keeps the work
  -- small even when the server returns a very large page.
  local head = string.sub(body, 1, 131072)
  return artwork.firstMatch(head, {
    '<meta[^>]-property="og:image"[^>]-content="([^"]+)"',
    "<meta[^>]-property='og:image'[^>]-content='([^']+)'",
    '<meta[^>]-content="([^"]+)"[^>]-property="og:image"',
    "<meta[^>]-content='([^']+)'[^>]-property='og:image'",
    '<meta[^>]-name="twitter:image"[^>]-content="([^"]+)"',
    '<link[^>]-rel="apple%-touch%-icon"[^>]-href="([^"]+)"',
  })
end

function artwork.zenoCover(station, cb)
  local host = tostring(station.url or ""):match("^https?://([^/]+)")
  if host == nil or not host:match("zeno%.fm$") then
    cb(nil)
    return
  end
  local slug = artwork.slugify(station.name)
  if slug == "" then
    cb(nil)
    return
  end
  artwork.httpGet("https://zeno.fm/radio/" .. slug .. "/", "text/html", function(response)
    if not response.ok or response.status ~= 200 or type(response.body) ~= "string" then
      cb(nil)
      return
    end
    local cover = artwork.zenoImage(response.body)
    if cover == nil then
      cover = artwork.metaImage(response.body)
    end
    if cover == nil or cover == "" then
      cb(nil)
      return
    end
    cb(artwork.htmlDecode(cover))
  end)
end

function artwork.websiteCover(station, cb)
  local root = tostring(station.url or ""):match("^(https?://[^/]+)")
  if root == nil then
    cb(nil)
    return
  end
  artwork.httpGet(root .. "/", "text/html", function(response)
    if not response.ok or response.status ~= 200 or type(response.body) ~= "string" then
      cb(nil)
      return
    end
    cb(artwork.absoluteUrl(root, artwork.metaImage(response.body)))
  end)
end

-- Best-effort artwork lookup for local radios. Radio streams have no standard
-- station-art field, so try radio-browser, provider pages (Zeno) and finally
-- the stream host's website. The manual cover URL always wins.
resolveAutoCover = function(station, onDone)
  onDone = onDone or function() end
  local cached = artwork.thumbFor(station.uuid)
  if cached ~= nil then
    onDone(cached)
    return
  end
  if type(station.cover) == "string" and station.cover ~= "" then
    ensureFavicon(station, onDone)
    return
  end
  if type(station.coverAuto) == "string" and station.coverAuto ~= "" then
    ensureFavicon(station, onDone)
    return
  end
  local jobs = artwork.jobs[station.uuid]
  if jobs ~= nil then
    table.insert(jobs, onDone)
    return
  end
  jobs = { onDone }
  artwork.jobs[station.uuid] = jobs

  local function finish(url)
    artwork.jobs[station.uuid] = nil
    if type(url) ~= "string" or url == "" then
      -- Clearing a cover while playing leaves mpv-mpris pointing at a deleted
      -- file; restart once so the widget drops the old artwork.
      if playingUuid == station.uuid and playerName == "mpv" and playingArtPath ~= nil then
        writePlaylist()
        startPlayerProcess(station, ensurePlayQueue(station), playerSession)
      end
      for _, cb in ipairs(jobs) do
        cb(nil)
      end
      return
    end
    -- A manual cover may have been typed while the lookup was in flight.
    if type(station.cover) == "string" and station.cover ~= "" then
      ensureFavicon(station, function(dest)
        for _, cb in ipairs(jobs) do
          cb(dest)
        end
      end)
      return
    end
    station.coverAuto = url
    saveCustomStations()
    ensureFavicon(station, function(dest)
      if dest ~= nil and playingUuid == station.uuid and playerName == "mpv" then
        writePlaylist()
        -- The artwork was found after playback started; restart so mpv-mpris
        -- picks up the new cover for this stream path.
        if playingArtPath ~= dest then
          startPlayerProcess(station, ensurePlayQueue(station), playerSession)
        end
      end
      perf.requestRender()
      for _, cb in ipairs(jobs) do
        cb(dest)
      end
    end)
  end

  local function tryWebsite()
    artwork.websiteCover(station, finish)
  end

  local function tryZeno()
    local host = tostring(station.url or ""):match("^https?://([^/]+)")
    local isZeno = host ~= nil and host:match("zeno%.fm$") ~= nil
    artwork.zenoCover(station, function(url)
      if url ~= nil then
        finish(url)
      elseif isZeno then
        -- Avoid falling back to Zeno's own generic social-card artwork.
        finish(nil)
      else
        tryWebsite()
      end
    end)
  end

  artwork.radioBrowserCover(station, function(url)
    if url ~= nil then
      finish(url)
    else
      tryZeno()
    end
  end)
end

ensurePlayQueue = function(station)
  if type(playQueue) == "table" then
    for i, entry in ipairs(playQueue) do
      if entry.uuid == station.uuid then
        return i
      end
    end
  end
  -- The source list did not contain the station (for example after restoring a
  -- runtime whose list was never fetched). Keep playback usable with a queue
  -- of one; skipping stays a no-op until another station is chosen.
  playQueue = { station }
  playQueueView = nil
  playQueueDone = true
  playQueueOffset = 1
  return 1
end

startPlayerProcess = function(station, queueIndex, session)
  playingArtPath = artwork.thumbFor(station.uuid)
  local pidFile = getDataDir() .. "/player.pid"
  local args = playerArgs
  local env = ""
  if playerName == "mpv" then
    args = args
      .. " --volume=" .. tostring(playerVolume)
      .. " --mute=" .. (playerMuted and "yes" or "no")
    local mprisScript, mprisFound = mprisScriptPath()
    if not mprisFound and not mprisMissingWarned then
      mprisMissingWarned = true
      noctalia.notifyError(tr("panel.mpris_missing_title"), tr("panel.mpris_missing_body"))
    end
    local mprisArg = ""
    if mprisScript ~= nil then
      mprisArg = " --script=" .. shellQuote(mprisScript)
    end
    local helperArg = ""
    local pluginDir = getPluginDir()
    if pluginDir ~= nil then
      local helper = pluginDir .. "/radio.lua"
      if noctalia.fileExists(helper) then
        helperArg = " --script=" .. shellQuote(helper)
      end
    end
    args = args
      .. mprisArg
      .. helperArg
      .. " --audio-client-name=" .. shellQuote(MEDIA_PLAYER_NAME)
      .. " --playlist=" .. shellQuote(playlistPath())
      -- Lua arrays are 1-based but mpv's playlist-start is 0-based.
      .. " --playlist-start=" .. tostring(math.max(0, (tonumber(queueIndex) or 1) - 1))
      .. " --loop-playlist=force"
    env = "WORLD_RADIO_SESSION=" .. shellQuote(session or "")
      .. " WORLD_RADIO_DATA=" .. shellQuote(getDataDir()) .. " "
  else
    -- ffplay cannot be adjusted while playing; the volume applies on the next start.
    args = args
      .. " -volume " .. tostring(playerMuted and 0 or playerVolume)
      .. " " .. shellQuote(station.url)
  end
  local cmd = string.format(
    "kill $(cat %s 2>/dev/null) 2>/dev/null; %s%s %s >/dev/null 2>&1 & echo $! > %s",
    shellQuote(pidFile), env, playerName, args, shellQuote(pidFile)
  )
  noctalia.runAsync(cmd)
end

local function playStation(station, sourceView)
  playingUuid = station.uuid
  playingName = station.name
  playingUrl = station.url
  playingStation = station
  playerSession = playerName == "mpv" and newSession() or nil
  ensureStationCountry(station)
  currentSongTitle = ""
  lastSongPoll = 0
  -- Drop the previous station's song so the mini player never flashes it
  -- while mpv connects to the new stream.
  pcall(noctalia.removeFile, songPath())
  startLivePulse()
  publishPlaying()
  if sourceView ~= nil then
    local src = viewList(sourceView)
    if src ~= nil and #src > 0 then
      playQueue = {}
      for i = 1, #src do
        playQueue[i] = src[i]
      end
      playQueueView = sourceView
      if sourceView == "country" then
        playQueueDone = stationsDone
        playQueueOffset = stationsOffset
      elseif sourceView == "genre" then
        playQueueDone = genreDone
        playQueueOffset = genreOffset
      elseif sourceView == "search" then
        playQueueDone = globalDone
        playQueueOffset = globalOffset
      else
        playQueueDone = true
        playQueueOffset = #src
      end
    end
  end

  local queueIndex = ensurePlayQueue(station)
  if playerName == "mpv" then
    writePlaylist()
  end
  render()
  savePlayingState()

  if playerName ~= "mpv" then
    startPlayerProcess(station, 1)
    return
  end

  local launchSession = playerSession
  local dest = artwork.thumbFor(station.uuid)
  if dest == nil and artSource(station) ~= "" and not failedFavicons[station.uuid] then
    -- The helper applies cover-art-files when each playlist entry loads. Download
    -- the starting station's logo first and refresh covers.txt so the media panel
    -- gets mpris:artUrl as soon as playback begins.
    ensureFavicon(station, function()
      if playingUuid == station.uuid and playerSession == launchSession then
        writePlaylist()
        startPlayerProcess(station, queueIndex, launchSession)
      end
    end)
    return
  end

  startPlayerProcess(station, queueIndex, launchSession)
  if dest == nil and artSource(station) == "" then
    resolveAutoCover(station, function(saved)
      if saved ~= nil and playingUuid == station.uuid and playerName == "mpv" then
        writePlaylist()
      end
    end)
  end
end

local function loadFavorites()
  local raw = noctalia.readFile(getDataDir() .. "/favorites.json")
  if raw == nil then
    return
  end
  local ok, val = pcall(noctalia.json.decode, raw)
  if ok and type(val) == "table" then
    favorites = val
  end
end

local function isFavorite(uuid)
  for _, f in ipairs(favorites) do
    if f.uuid == uuid then
      return true
    end
  end
  return false
end

local function saveFavorites()
  local ok, encoded = pcall(noctalia.json.encode, favorites)
  if ok and encoded ~= nil then
    noctalia.writeFile(getDataDir() .. "/favorites.json", encoded)
  end
end

local countryPending = {}
local countryFailed = {}

ensureStationCountry = function(station)
  if station == nil or station.uuid == nil then
    return
  end
  if station.countrycode ~= nil and station.countrycode ~= "" then
    return
  end
  if countryPending[station.uuid] or countryFailed[station.uuid] then
    return
  end
  countryPending[station.uuid] = true
  local url = string.format("%s/json/stations/byuuid?uuids=%s", API_BASE, noctalia.string.urlEncode(station.uuid))
  httpJson(url, function(data)
    countryPending[station.uuid] = nil
    local cc = (data ~= nil and data[1] ~= nil) and tostring(data[1].countrycode or "") or ""
    if cc == "" then
      countryFailed[station.uuid] = true
      return
    end
    station.countrycode = cc
    local changed = false
    for _, f in ipairs(favorites) do
      if f.uuid == station.uuid then
        f.countrycode = cc
        changed = true
      end
    end
    if changed then
      saveFavorites()
    end
    if playingUuid == station.uuid then
      publishPlaying()
    end
    render()
  end)
end

local function toggleFavorite(station)
  for i, f in ipairs(favorites) do
    if f.uuid == station.uuid then
      table.remove(favorites, i)
      saveFavorites()
      render()
      return
    end
  end
  table.insert(favorites, station)
  favAnimUuid = station.uuid
  favAnimStart = noctalia.nowMs()
  panel.setNeedsFrameTick(true)
  saveFavorites()
  render()
end

loadFavorites()

local function loadCustomStations()
  local raw = noctalia.readFile(getDataDir() .. "/custom-stations.json")
  if raw == nil then
    return
  end
  local ok, val = pcall(noctalia.json.decode, raw)
  if ok and type(val) == "table" then
    local clean = {}
    for _, s in ipairs(val) do
      if type(s) == "table" then
        table.insert(clean, s)
      end
    end
    customStations = clean
    for _, s in ipairs(customStations) do
      local dest = artwork.cachedThumb(s.uuid)
      if dest ~= nil then
        thumbs[s.uuid] = dest
      elseif artSource(s) ~= "" then
        loadFavicon(s)
      else
        -- Warm the cache for stations with no stored art, so starting one is
        -- immediate and already shows a cover in the media widget.
        resolveAutoCover(s, function()
          perf.requestRender()
        end)
      end
    end
  end
end

local function openCustom()
  perf.page, perf.wantNext = {}, {}
  view = "custom"
  errorMessage = ""
  customFormName = ""
  customFormUrl = ""
  customFormCover = ""
  customFormIndex = nil
  render()
end

local function openAddCustom()
  view = "add_custom"
  customFormName = ""
  customFormUrl = ""
  customFormCover = ""
  customFormIndex = nil
  render()
end

local function openEditCustom(index)
  local s = customStations[index]
  if s == nil then
    return
  end
  customFormIndex = index
  customFormName = s.name or ""
  customFormUrl = s.url or ""
  customFormCover = s.cover or ""
  view = "add_custom"
  render()
end

function artwork.syncStationRefs(station)
  if type(playQueue) == "table" then
    for _, entry in ipairs(playQueue) do
      if type(entry) == "table" and entry.uuid == station.uuid then
        entry.name = station.name
        entry.url = station.url
        entry.cover = station.cover
        entry.coverAuto = station.coverAuto
        entry.favicon = station.favicon
      end
    end
  end
  if playingUuid == station.uuid then
    playingStation = station
    playingName = station.name
    playingUrl = station.url
  end
end

local function saveCustomStation()
  local url = noctalia.string.trim(customFormUrl)
  if url == "" then
    return
  end
  local name = noctalia.string.trim(customFormName)
  if name == "" then
    name = url:match("^%a+://([^/:]+)") or url
  end
  local cover = noctalia.string.trim(customFormCover)
  local edited = nil
  if customFormIndex ~= nil then
    local candidate = customStations[customFormIndex]
    if type(candidate) == "table" then
      edited = candidate
    end
  end
  if edited ~= nil then
    local oldCover = type(edited.cover) == "string" and edited.cover or ""
    local oldUrl = tostring(edited.url or "")
    local oldName = tostring(edited.name or "")
    local coverChanged = oldCover ~= cover
    local urlChanged = oldUrl ~= url
    local nameChanged = oldName ~= name
    edited.name = name
    edited.url = url
    edited.cover = cover
    if coverChanged or (cover == "" and (urlChanged or nameChanged)) then
      edited.coverAuto = nil
      clearArt(edited)
    end
    artwork.syncStationRefs(edited)
    saveCustomStations()

    local function afterArt(dest)
      if playingUuid == edited.uuid then
        if coverChanged or urlChanged then
          writePlaylist()
        end
        savePlayingState()
        -- mpv-mpris caches mpris:artUrl per stream path, so a live cover edit
        -- only reaches the media widget after the player restarts.
        -- resolveAutoCover restarts by itself once it finds artwork; this only
        -- covers manual covers and stream URL changes.
        if playerName == "mpv" and (urlChanged or (coverChanged and cover ~= "")) then
          startPlayerProcess(edited, ensurePlayQueue(edited), playerSession)
        end
      end
      render()
    end

    if cover ~= "" then
      ensureFavicon(edited, afterArt)
    else
      resolveAutoCover(edited, afterArt)
    end
  else
    local station = {
      uuid = "custom-" .. tostring(os.time()) .. "-" .. tostring(#customStations + 1),
      name = name,
      url = url,
      favicon = "",
      cover = cover,
      coverAuto = nil,
      codec = "",
      bitrate = 0,
      votes = 0,
    }
    table.insert(customStations, station)
    saveCustomStations()
    if cover ~= "" then
      ensureFavicon(station, function() end)
    else
      resolveAutoCover(station, function() end)
    end
  end
  customFormIndex = nil
  view = "custom"
  render()
end

local function removeCustomStation(index)
  table.remove(customStations, index)
  saveCustomStations()
  render()
end

loadCustomStations()

local function countryCount(code)
  if countries == nil then
    return 0
  end
  for _, c in ipairs(countries) do
    if c.iso == code then
      return c.count
    end
  end
  return 0
end

local function statCard(label, value, onClick)
  local key = "stat-" .. label
  local isHovered = onClick ~= nil and hoveredKey == key
  local props = {
    key      = key,
    gap      = 2,
    padding  = 10,
    radius   = 8,
    fill     = isHovered and "surface_container/0.9" or "surface_container/0.65",
    align    = "center",
    justify  = "center",
    flexGrow = 1,
  }
  if onClick ~= nil then
    props.onClick = onClick
    props.onHover = function(isHovering)
      hoveredKey = isHovering and key or nil
      perf.requestRender()
    end
  end
  return ui.column(props, {
    ui.label({ text = value, fontSize = 20, fontWeight = "bold", color = "primary" }),
    ui.label({ text = label, fontSize = 11, color = "outline_variant" }),
  })
end

local function spinnerRow()
  return ui.row({ align = "center", justify = "center", gap = 8 }, {
    ui.glyph({ name = "loader-2", size = 18, color = "primary" }),
    ui.label({ text = tr("panel.loading"), fontSize = 12, color = "on_surface/0.7" }),
  })
end

local function centeredLabel(text, color)
  return ui.column({ flexGrow = 1, align = "center", justify = "center", padding = 32 }, {
    ui.label({ text = text, color = color or "outline_variant", textAlign = "center" }),
  })
end

local function countryCard(c)
  local key = "country-card-" .. c.iso
  local flag = flagEmoji(c.iso)
  local flagInner = (flag ~= "")
    and ui.label({ text = flag, fontSize = 14 })
    or ui.glyph({ name = "world", size = 14, color = "outline_variant" })
  local isHovered = (hoveredKey == key)
  return ui.column({
    key         = key,
    gap         = 4,
    padding     = 8,
    radius      = 8,
    fill        = isHovered and "surface_container/0.9" or "surface_container/0.5",
    align       = "center",
    justify     = "center",
    flexGrow    = 1,
    onClick     = function() selectCountry(c.iso, c.name) end,
    onHover     = function(isHovering)
      hoveredKey = isHovering and key or nil
      perf.requestRender()
    end,
  }, {
    ui.column({ width = 28, height = 28, radius = 7, fill = "surface_container/0.65", align = "center", justify = "center" }, { flagInner }),
    ui.label({ text = c.name, fontSize = 10, maxLines = 1, textAlign = "center" }),
    ui.column({ paddingH = 6, paddingV = 1, radius = 8, fill = "primary/0.15" }, {
      ui.label({ text = tostring(c.count), fontSize = 9, fontWeight = "bold", color = "primary" }),
    }),
  })
end

local function countryRow(c)
  local key = "country-row-" .. c.iso
  local flag = flagEmoji(c.iso)
  local flagInner = (flag ~= "")
    and ui.label({ text = flag, fontSize = 12 })
    or ui.glyph({ name = "world", size = 13, color = "outline_variant" })
  local flagWidget = ui.column({ width = 24, height = 24, radius = 6, fill = "surface_container/0.65", align = "center", justify = "center" }, { flagInner })
  local isHovered = (hoveredKey == key)
  return ui.row({
    key     = key,
    gap     = 8,
    align   = "center",
    paddingH = 6,
    paddingV = 1,
    radius  = 6,
    fill        = "surface_container/0.4",
    border      = "outline_variant",
    borderWidth = isHovered and 1 or 0,
    onClick = function() selectCountry(c.iso, c.name) end,
    onHover = function(isHovering)
      hoveredKey = isHovering and key or nil
      perf.requestRender()
    end,
  }, {
    flagWidget,
    ui.label({ text = c.name, fontSize = 12, flexGrow = 1, maxLines = 1 }),
    ui.label({ text = tostring(c.count), fontSize = 12, fontWeight = "bold", color = "outline_variant" }),
    ui.glyph({ name = "chevron-right", size = 13, color = "outline_variant" }),
  })
end

local function genreChip(g)
  local key = "genre-" .. g.tag
  local isActive = chipActive(g)
  local isHovered = (hoveredKey == key)
  return ui.row({
    key     = key,
    gap     = 4,
    paddingH = 8,
    paddingV = 4,
    radius  = 14,
    align   = "center",
    fill    = isActive and "primary/0.2" or (isHovered and "surface_container/0.8" or "surface_container/0.55"),
    onClick = function() selectGenre(g) end,
    onHover = function(isHovering)
      hoveredKey = isHovering and key or nil
      perf.requestRender()
    end,
  }, {
    ui.glyph({ name = g.icon, size = 11, color = isActive and "primary" or "outline_variant" }),
    ui.label({ text = g.name, fontSize = 10, color = isActive and "primary" or "on_surface" }),
  })
end

renderDashboard = function()
  local children = {}

  local totalStationsNum = totalStationsNumber()
  local totalCountriesNum = totalCountriesNumber()

  local t = 1
  if pulseStart >= 0 then
    t = math.min(1, (noctalia.nowMs() - pulseStart) / PULSE_MS)
    if t >= 1 then
      pulseStart = -1
      if playingUuid == nil and favAnimUuid == nil then
        panel.setNeedsFrameTick(false)
      end
    end
  end
  local eased = easeOutCubic(t)

  local totalStations
  if totalStationsNum ~= nil then
    totalStations = tostring(math.floor(eased * totalStationsNum))
  else
    totalStations = "..."
  end

  local totalCountries
  if totalCountriesNum ~= nil then
    totalCountries = tostring(math.floor(eased * totalCountriesNum))
  else
    totalCountries = "..."
  end

  table.insert(children, ui.row({ gap = 8 }, {
    ui.column({ flexGrow = 1, align = "stretch" }, { statCard(tr("panel.total_stations"), totalStations, openAllStations) }),
    ui.column({ flexGrow = 1, align = "stretch" }, { statCard(tr("panel.total_countries"), totalCountries, openAllCountries) }),
  }))

  table.insert(children, ui.input({
    key         = "global-search-" .. globalSearchKey,
    value       = globalSearch,
    controlSize = "sm",
    focused     = true,
    placeholder = tr("panel.search_global_placeholder"),
    onChange    = "onDashboardSearchRadio",
  }))

  local scrollChildren = {}

  if countries == nil and errorMessage ~= "" then
    table.insert(scrollChildren, centeredLabel(errorMessage, "on_surface/0.6"))
  elseif countries == nil and loading then
    table.insert(scrollChildren, ui.column({ flexGrow = 1, align = "center", justify = "center", padding = 24 }, { spinnerRow() }))
  elseif countries ~= nil then
    local q = noctalia.string.trim(query):lower()

    if q == "" then
      table.insert(scrollChildren, ui.row({
        key         = "genres-toggle",
        gap         = 6,
        align       = "center",
        paddingH    = 8,
        paddingV    = 6,
        radius      = 7,
        fill        = "surface_container/0.5",
        onClick     = function()
          genresExpanded = not genresExpanded
          render()
        end,
      }, {
        ui.label({ text = tr("panel.genres_title"), fontSize = 12, fontWeight = "bold", flexGrow = 1 }),
        ui.glyph({ name = genresExpanded and "chevron-up" or "chevron-down", size = 14, color = "outline_variant" }),
      }))
      if genresExpanded then
        local chipRows = {}
        for i = 1, #GENRES, 7 do
          local row = {}
          for j = i, math.min(i + 6, #GENRES) do
            table.insert(row, genreChip(GENRES[j]))
          end
          table.insert(chipRows, ui.row({ gap = 6, align = "center" }, row))
        end
        table.insert(scrollChildren, ui.column({ gap = 6 }, chipRows))
      end

      table.insert(scrollChildren, ui.row({
        key         = "decades-toggle",
        gap         = 6,
        align       = "center",
        paddingH    = 8,
        paddingV    = 6,
        radius      = 7,
        fill        = "surface_container/0.5",
        onClick     = function()
          decadesExpanded = not decadesExpanded
          render()
        end,
      }, {
        ui.label({ text = tr("panel.decades_title"), fontSize = 12, fontWeight = "bold", flexGrow = 1 }),
        ui.glyph({ name = decadesExpanded and "chevron-up" or "chevron-down", size = 14, color = "outline_variant" }),
      }))
      if decadesExpanded then
        local decadeRows = {}
        for i = 1, #DECADES, 7 do
          local row = {}
          for j = i, math.min(i + 6, #DECADES) do
            table.insert(row, genreChip(DECADES[j]))
          end
          table.insert(decadeRows, ui.row({ gap = 6, align = "center" }, row))
        end
        table.insert(scrollChildren, ui.column({ gap = 6 }, decadeRows))
      end

      if #countries > 0 then
        table.insert(scrollChildren, ui.separator({}))
        table.insert(scrollChildren, ui.label({ text = tr("panel.top_countries"), fontSize = 11, fontWeight = "bold", color = "outline_variant" }))
        local topN = {}
        for i = 1, math.min(TOP_COUNTRIES, #countries) do
          table.insert(topN, countryCard(countries[i]))
        end
        local cardRows = {}
        for i = 1, #topN, 4 do
          local row = {}
          for j = i, math.min(i + 3, #topN) do
            table.insert(row, topN[j])
          end
          table.insert(cardRows, ui.row({ gap = 6, align = "stretch" }, row))
        end
        table.insert(scrollChildren, ui.column({ gap = 6 }, cardRows))

        if #countries > TOP_COUNTRIES then
          table.insert(scrollChildren, ui.separator({}))
          local remainingCount = #countries - TOP_COUNTRIES
          table.insert(scrollChildren, ui.row({
            key         = "all-countries-toggle",
            gap         = 6,
            align       = "center",
            paddingH    = 8,
            paddingV    = 6,
            radius      = 7,
            fill        = "surface_container/0.5",
            onClick     = function()
              countriesExpanded = not countriesExpanded
              perf.page.dash = nil
              render()
            end,
          }, {
            ui.label({ text = tr("panel.all_countries", { count = tostring(remainingCount) }), fontSize = 12, fontWeight = "bold", flexGrow = 1 }),
            ui.glyph({ name = countriesExpanded and "chevron-up" or "chevron-down", size = 14, color = "outline_variant" }),
          }))
          if countriesExpanded then
            local rest = {}
            for i = TOP_COUNTRIES + 1, #countries do
              table.insert(rest, countries[i])
            end
            perf.addCountries(scrollChildren, "dash", rest, countryRow)
          end
        end
      end
    else
      local matches = {}
      for _, c in ipairs(countries) do
        if c.name:lower():find(q, 1, true) ~= nil then
          table.insert(matches, c)
        end
      end
      if #matches == 0 then
        table.insert(scrollChildren, centeredLabel(tr("panel.countries_empty")))
      else
        perf.addCountries(scrollChildren, "dash", matches, countryRow)
      end
    end
  end

  table.insert(children, ui.scroll({ key = "dash-" .. (perf.page.dash or 1), gap = 8, flexGrow = 1 }, scrollChildren))

  return children
end

local function stationArt(thumb, size, fallbackGlyph)
  local artSize = size or 26
  local glyphName = fallbackGlyph or "radio"
  local glyphSize = math.max(12, math.floor(artSize * 0.58))

  if thumb ~= nil then
    return ui.column({
      width    = artSize,
      height   = artSize,
      radius   = 4,
      overflow = "hidden",
      align    = "center",
      justify  = "center",
      minWidth = artSize,
      minHeight = artSize,
    }, {
      ui.image({ path = thumb, width = artSize, height = artSize, fit = "cover" }),
    })
  end

  return ui.column({
    width   = artSize,
    height  = artSize,
    radius  = 4,
    fill    = "surface_container/0.65",
    align   = "center",
    justify = "center",
    minWidth = artSize,
    minHeight = artSize,
  }, { ui.glyph({ name = glyphName, size = glyphSize, color = "outline_variant" }) })
end

local function stationRow(s, sourceView)
  loadFavicon(s)
  local isPlaying = playingUuid == s.uuid
  local thumb = artwork.thumbFor(s.uuid)
  local showFlag = (sourceView == "all_stations" or sourceView == "favorites" or sourceView == "genre")
  if showFlag then
    ensureStationCountry(s)
  end
  local stationFlag = showFlag and flagEmoji(s.countrycode) or ""
  local meta = {}
  if stationFlag ~= "" then
    table.insert(meta, stationFlag)
  end
  if s.codec ~= "" then
    table.insert(meta, s.codec)
  end
  if s.bitrate > 0 then
    table.insert(meta, tostring(s.bitrate))
  end
  local metaText = table.concat(meta, " · ")

  local isFavAnim = favAnimUuid == s.uuid
  local key = "station-" .. s.uuid
  local isHovered = (hoveredKey == key)

  local parts = {}
  table.insert(parts, stationArt(thumb, 26, "radio"))

  local labels = {
    ui.label({
      text      = s.name,
      fontSize  = 12,
      maxLines  = 1,
      minWidth  = 0,
      textAlign = "left",
    }),
  }
  if metaText ~= "" then
    table.insert(labels, ui.label({ text = metaText, fontSize = 11, color = "outline_variant" }))
  end
  table.insert(parts, ui.column({
    width = 0,
    flexGrow = 1,
    minWidth = 0,
    gap = 2,
    align = "start",
    justify = "center",
    minHeight = 34,
  }, labels))

  if s.votes > 0 then
    table.insert(parts, ui.label({ text = tostring(s.votes), fontSize = 11, color = "on_surface/0.45" }))
  end

  local faved = isFavorite(s.uuid)
  local starSize = isFavAnim and 17 or 13
  table.insert(parts, ui.button({
    glyph       = faved and "star-filled" or "star",
    glyphSize   = starSize,
    variant     = "ghost",
    controlSize = "sm",
    tooltip     = faved and tr("panel.unfavorite_tooltip") or tr("panel.favorite_tooltip"),
    onClick     = function() toggleFavorite(s) end,
  }))

  table.insert(parts, ui.button({
    glyph       = isPlaying and "square" or "player-play",
    variant     = isPlaying and "primary" or "ghost",
    controlSize = "sm",
    tooltip     = isPlaying and tr("panel.stop_tooltip") or tr("panel.play_tooltip"),
    onClick     = function()
      if isPlaying then
        stopPlayback()
      else
        playStation(s, sourceView)
      end
    end,
  }))

  return ui.row({
    key     = key,
    gap     = 6,
    align   = "center",
    paddingH = 6,
    paddingV = 1,
    radius  = 6,
    fill        = isPlaying and "primary/0.12" or (isHovered and "surface_container/0.55" or "surface_container/0.4"),
    border      = isPlaying and "primary/0.3" or "outline_variant",
    borderWidth = (isHovered or isPlaying) and 1 or 0,
    minHeight   = 40,
    height      = 40,
    onHover = function(isHovering)
      hoveredKey = isHovering and key or nil
      perf.requestRender()
    end,
  }, parts)
end

-- Adds one page of country rows (plus a pager) to `target`.
function perf.addCountries(target, pageKey, list, rowFn)
  local total = #list
  local per = perf.countriesPerPage
  local pages = math.max(1, math.ceil(total / per))
  local page = math.min(perf.page[pageKey] or 1, pages)
  perf.page[pageKey] = page
  for i = (page - 1) * per + 1, math.min(page * per, total) do
    table.insert(target, rowFn(list[i]))
  end
  if pages > 1 then
    table.insert(target, ui.row({ gap = 8, align = "center", justify = "center" }, {
      ui.button({
        glyph = "chevron-left", variant = "secondary", controlSize = "md", enabled = page > 1,
        onClick = function()
          perf.page[pageKey] = page - 1
          render()
        end,
      }),
      ui.label({ text = tostring(page) .. " / " .. tostring(pages), fontSize = 11, color = "outline_variant" }),
      ui.button({
        glyph = "chevron-right", variant = "secondary", controlSize = "md", enabled = page < pages,
        onClick = function()
          perf.page[pageKey] = page + 1
          render()
        end,
      }),
    }))
  end
end

-- Adds one page of station rows, plus a pager when there is more to show.
function perf.addPage(children, viewName, list, done, busy, onMore)
  local total = #list
  local pages = math.max(1, math.ceil(total / perf.rowsPerPage))
  local page = math.min(perf.page[viewName] or 1, pages)
  if perf.wantNext[viewName] and page < pages then
    page += 1
    perf.wantNext[viewName] = nil
  elseif not busy then
    perf.wantNext[viewName] = nil
  end
  perf.page[viewName] = page

  local rows = {}
  for i = (page - 1) * perf.rowsPerPage + 1, math.min(page * perf.rowsPerPage, total) do
    table.insert(rows, stationRow(list[i], viewName))
  end
  local scrollName = viewName == "all_stations" and "allstations" or viewName
  table.insert(children, ui.scroll({ key = "scroll-" .. scrollName .. "-" .. revealNonce .. "-" .. page, gap = 2, flexGrow = 1 }, rows))

  if pages == 1 and done then
    return
  end
  table.insert(children, ui.row({ gap = 8, align = "center", justify = "center" }, {
    ui.button({
      glyph       = "chevron-left",
      variant     = "secondary",
      controlSize = "md",
      enabled     = page > 1,
      onClick     = function()
        perf.page[viewName] = page - 1
        perf.wantNext[viewName] = nil
        render()
      end,
    }),
    ui.label({ text = tostring(page) .. " / " .. tostring(pages) .. (done and "" or "+"), fontSize = 11, color = "outline_variant" }),
    ui.button({
      glyph       = "chevron-right",
      variant     = "secondary",
      controlSize = "md",
      enabled     = page < pages or (not done and not busy),
      onClick     = function()
        if page < pages then
          perf.page[viewName] = page + 1
          render()
        else
          perf.wantNext[viewName] = true
          onMore()
        end
      end,
    }),
  }))
end

renderCountry = function()
  local children = {}

  local headerParts = {}
  local countryFlag = flagEmoji(selectedCode)
  if countryFlag ~= "" then
    table.insert(headerParts, ui.label({ text = countryFlag, fontSize = 20 }))
  end
  table.insert(headerParts, ui.column({ flexGrow = 1, gap = 0 }, {
    ui.label({ text = selectedName, fontSize = 15, fontWeight = "bold", maxLines = 1 }),
    ui.label({ text = tr("panel.station_count", { count = tostring(countryCount(selectedCode)) }), fontSize = 11, color = "outline_variant" }),
  }))
  table.insert(children, ui.row({ gap = 8, align = "center" }, headerParts))

  if stations == nil and loading then
    table.insert(children, ui.column({ flexGrow = 1, align = "center", justify = "center" }, { spinnerRow() }))
  elseif stations == nil and stationsErr then
    table.insert(children, centeredLabel(tr("panel.error_network"), "on_surface/0.6"))
  elseif stations ~= nil then
    table.insert(children, ui.input({
      key         = "station-search-" .. stationQueryKey,
      value       = stationQuery,
      controlSize = "sm",
      placeholder = tr("panel.search_stations_placeholder"),
      onChange    = "onStationSearch",
    }))
    local q = noctalia.string.trim(stationQuery):lower()
    local visible = {}
    for _, s in ipairs(stations) do
      if q == "" or s.name:lower():find(q, 1, true) ~= nil then
        table.insert(visible, s)
      end
    end
    if #visible == 0 and #stations == 0 then
      table.insert(children, centeredLabel(tr("panel.stations_empty")))
    elseif #visible == 0 then
      table.insert(children, centeredLabel(tr("panel.stations_none_match")))
    else
      perf.addPage(children, "country", visible, stationsDone, loading, onLoadMore)
    end
  end

  return children
end

renderGenre = function()
  local children = {}

  if selectedGenre ~= nil then
    local genreIcon = ui.glyph({ name = selectedGenre.icon, size = 16, color = "primary" })
    table.insert(children, ui.row({ gap = 8, align = "center" }, {
      genreIcon,
      ui.column({ flexGrow = 1, gap = 0 }, {
        ui.label({ text = selectedGenre.name, fontSize = 15, fontWeight = "bold", maxLines = 1 }),
        ui.label({ text = tr(selectedGenre.kind == "decade" and "panel.decade_stations" or "panel.genre_stations"), fontSize = 11, color = "outline_variant" }),
      }),
    }))
  end

  if genreStations == nil and genreLoading then
    table.insert(children, ui.column({ flexGrow = 1, align = "center", justify = "center" }, { spinnerRow() }))
  elseif genreStations == nil and genreErr then
    table.insert(children, centeredLabel(tr("panel.error_network"), "on_surface/0.6"))
  elseif genreStations ~= nil then
    table.insert(children, ui.input({
      key         = "genre-search-" .. genreQueryKey,
      value       = genreQuery,
      controlSize = "sm",
      placeholder = tr("panel.search_stations_placeholder"),
      onChange    = "onGenreSearch",
    }))
    local q = noctalia.string.trim(genreQuery):lower()
    local visible = {}
    for _, s in ipairs(genreStations) do
      if q == "" or s.name:lower():find(q, 1, true) ~= nil then
        table.insert(visible, s)
      end
    end
    if #visible == 0 and #genreStations == 0 then
      table.insert(children, centeredLabel(tr("panel.stations_empty")))
    elseif #visible == 0 then
      table.insert(children, centeredLabel(tr("panel.stations_none_match")))
    else
      perf.addPage(children, "genre", visible, genreDone, genreLoading, onLoadMoreGenre)
    end
  end

  return children
end

renderGlobalSearch = function()
  local children = {}

  table.insert(children, ui.row({ gap = 8, align = "center" }, {
    ui.glyph({ name = "search", size = 16, color = "primary" }),
    ui.column({ flexGrow = 1, gap = 0 }, {
      ui.label({ text = tr("panel.search_title"), fontSize = 15, fontWeight = "bold", maxLines = 1 }),
      ui.label({ text = tr("panel.search_subtitle"), fontSize = 11, color = "outline_variant" }),
    }),
  }))

  table.insert(children, ui.input({
    key         = "global-search-" .. globalSearchKey,
    value       = globalSearch,
    controlSize = "sm",
    focus       = true,
    placeholder = tr("panel.search_global_placeholder"),
    onChange    = "onGlobalSearchChanged",
  }))

  if globalResults == nil and globalLoading then
    table.insert(children, ui.column({ flexGrow = 1, align = "center", justify = "center" }, { spinnerRow() }))
  elseif globalResults == nil and globalErr then
    table.insert(children, centeredLabel(tr("panel.error_network"), "on_surface/0.6"))
  elseif globalResults == nil then
    table.insert(children, centeredLabel(tr("panel.search_hint")))
  elseif #globalResults == 0 then
    table.insert(children, centeredLabel(tr("panel.search_no_results")))
  else
      perf.addPage(children, "search", globalResults, globalDone, globalLoading, onLoadMoreGlobal)
  end

  return children
end

renderCountrySearch = function()
  local children = {}

  table.insert(children, ui.input({
    key         = "country-search-" .. queryKey,
    value       = query,
    controlSize = "md",
    focused     = true,
    placeholder = tr("panel.search_countries_placeholder"),
    onChange    = "onSearchCountries",
  }))

  local scrollChildren = {}
  if countries == nil and errorMessage ~= "" then
    table.insert(scrollChildren, centeredLabel(errorMessage, "on_surface/0.6"))
  elseif countries == nil and loading then
    table.insert(scrollChildren, ui.column({ flexGrow = 1, align = "center", justify = "center", padding = 24 }, { spinnerRow() }))
  elseif countries ~= nil then
    local q = noctalia.string.trim(query):lower()
    if q == "" then
      table.insert(scrollChildren, centeredLabel(tr("panel.search_countries_hint"), "outline_variant"))
    else
      local matches = {}
      for _, c in ipairs(countries) do
        if c.name:lower():find(q, 1, true) ~= nil then
          table.insert(matches, c)
        end
      end
      if #matches == 0 then
        table.insert(scrollChildren, centeredLabel(tr("panel.countries_empty")))
      else
        perf.addCountries(scrollChildren, "csearch", matches, countryRow)
      end
    end
  end
  table.insert(children, ui.scroll({ key = "csearch-" .. (perf.page.csearch or 1), gap = 2, flexGrow = 1 }, scrollChildren))

  return children
end

renderAllStations = function()
  local children = {}

  table.insert(children, ui.row({ gap = 8, align = "center" }, {
    ui.glyph({ name = "radio", size = 16, color = "primary" }),
    ui.column({ flexGrow = 1, gap = 0 }, {
      ui.label({ text = tr("panel.all_stations_title"), fontSize = 15, fontWeight = "bold", maxLines = 1 }),
      ui.label({ text = tr("panel.station_count", { count = allStations ~= nil and tostring(#allStations) or "..." }), fontSize = 11, color = "outline_variant" }),
    }),
  }))

  if allStations == nil and allLoading then
    table.insert(children, ui.column({ flexGrow = 1, align = "center", justify = "center" }, { spinnerRow() }))
  elseif allStations == nil and allErr then
    table.insert(children, centeredLabel(tr("panel.error_network"), "on_surface/0.6"))
  elseif allStations ~= nil then
    if #allStations == 0 then
      table.insert(children, centeredLabel(tr("panel.stations_empty")))
    else
      perf.addPage(children, "all_stations", allStations, allDone, allLoading, onLoadMoreAllStations)
    end
  end

  return children
end

renderAllCountries = function()
  local children = {}

  local total = (countries ~= nil) and #countries or 0
  table.insert(children, ui.row({ gap = 8, align = "center" }, {
    ui.glyph({ name = "world", size = 16, color = "primary" }),
    ui.column({ flexGrow = 1, gap = 0 }, {
      ui.label({ text = tr("panel.all_countries_title"), fontSize = 15, fontWeight = "bold", maxLines = 1 }),
      ui.label({ text = tr("panel.all_countries_subtitle", { shown = tostring(math.min((perf.page.allc or 1) * perf.countriesPerPage, total)), total = tostring(total) }), fontSize = 11, color = "outline_variant" }),
    }),
  }))

  local scrollChildren = {}
  if countries == nil and errorMessage ~= "" then
    table.insert(scrollChildren, centeredLabel(errorMessage, "on_surface/0.6"))
  elseif countries == nil and loading then
    table.insert(scrollChildren, ui.column({ flexGrow = 1, align = "center", justify = "center", padding = 24 }, { spinnerRow() }))
  elseif countries ~= nil then
    if #countries == 0 then
      table.insert(scrollChildren, centeredLabel(tr("panel.countries_empty")))
    else
      perf.addCountries(scrollChildren, "allc", countries, countryRow)
    end
  end
  table.insert(children, ui.scroll({ key = "allc-" .. (perf.page.allc or 1), gap = 2, flexGrow = 1 }, scrollChildren))

  return children
end

renderFavorites = function()
  local children = {}

  table.insert(children, ui.row({ gap = 8, align = "center" }, {
    ui.glyph({ name = "star-filled", size = 16, color = "warning" }),
    ui.column({ flexGrow = 1, gap = 0 }, {
      ui.label({ text = tr("panel.favorites_title"), fontSize = 15, fontWeight = "bold", maxLines = 1 }),
      ui.label({ text = tr("panel.favorites_count", { count = tostring(#favorites) }), fontSize = 11, color = "outline_variant" }),
    }),
  }))

  if #favorites == 0 then
    table.insert(children, centeredLabel(tr("panel.favorites_empty")))
  else
    perf.addPage(children, "favorites", favorites, true, false)
  end

  return children
end

local function customRow(s, index)
  local key = "custom-" .. s.uuid
  local isPlaying = playingUuid == s.uuid
  local isHovered = (hoveredKey == key)
  local labels = { ui.label({ text = s.name, fontSize = 12, maxLines = 1 }) }
  local art = artwork.thumbFor(s.uuid)
  local parts = {
    stationArt(art, 22, "radio"),
    ui.column({ flexGrow = 1, gap = 0 }, labels),
  }
  table.insert(parts, ui.button({
    glyph       = "pencil",
    variant     = "ghost",
    controlSize = "sm",
    tooltip     = tr("panel.edit_custom_tooltip"),
    onClick     = function() openEditCustom(index) end,
  }))
  table.insert(parts, ui.button({
    glyph       = "trash",
    variant     = "ghost",
    controlSize = "sm",
    tooltip     = tr("panel.remove_custom_tooltip"),
    onClick     = function() removeCustomStation(index) end,
  }))
  table.insert(parts, ui.button({
    glyph       = isPlaying and "square" or "player-play",
    variant     = isPlaying and "primary" or "ghost",
    controlSize = "sm",
    tooltip     = isPlaying and tr("panel.stop_tooltip") or tr("panel.play_tooltip"),
    onClick     = function()
      if isPlaying then
        stopPlayback()
      else
        playStation(s, "custom")
      end
    end,
  }))
  return ui.row({
    key     = key,
    gap     = 6,
    align   = "center",
    paddingH = 6,
    paddingV = 1,
    radius  = 6,
    fill        = isPlaying and "primary/0.12" or "surface_container/0.4",
    border      = isPlaying and "primary/0.3" or "outline_variant",
    borderWidth = (isHovered or isPlaying) and 1 or 0,
    onHover = function(isHovering)
      hoveredKey = isHovering and key or nil
      perf.requestRender()
    end,
  }, parts)
end

renderCustom = function()
  local children = {}

  table.insert(children, ui.row({ gap = 8, align = "center" }, {
    ui.glyph({ name = "broadcast", size = 16, color = "primary" }),
    ui.column({ flexGrow = 1, gap = 0 }, {
      ui.label({ text = tr("panel.custom_title"), fontSize = 15, fontWeight = "bold", maxLines = 1 }),
      ui.label({ text = tr("panel.custom_count", { count = tostring(#customStations) }), fontSize = 11, color = "outline_variant" }),
    }),
    ui.button({
      glyph       = "plus",
      variant     = "secondary",
      controlSize = "md",
      tooltip     = tr("panel.add_custom_tooltip"),
      onClick     = openAddCustom,
    }),
  }))

  if #customStations == 0 then
    table.insert(children, ui.column({ gap = 10, align = "center", padding = 32, flexGrow = 1, justify = "center" }, {
      ui.glyph({ name = "broadcast", size = 32, color = "outline_variant" }),
      ui.label({ text = tr("panel.custom_empty"), color = "outline_variant", textAlign = "center" }),
    }))
  else
    local rows = {}
    for i, s in ipairs(customStations) do
      table.insert(rows, customRow(s, i))
    end
    table.insert(children, ui.scroll({ key = "scroll-custom-" .. revealNonce, gap = 2, flexGrow = 1 }, rows))
  end

  return children
end

renderAddCustom = function()
  local children = {}

  local isEdit = customFormIndex ~= nil
  table.insert(children, ui.row({ gap = 8, align = "center" }, {
    ui.glyph({ name = isEdit and "pencil" or "plus", size = 16, color = "primary" }),
    ui.column({ flexGrow = 1, gap = 0 }, {
      ui.label({ text = isEdit and tr("panel.edit_custom_title") or tr("panel.add_custom_title"), fontSize = 15, fontWeight = "bold", maxLines = 1 }),
      ui.label({ text = tr("panel.add_custom_subtitle"), fontSize = 11, color = "outline_variant" }),
    }),
  }))

  table.insert(children, ui.input({
    key         = "custom-name-input",
    value       = customFormName,
    controlSize = "md",
    placeholder = tr("panel.add_custom_name_placeholder"),
    onChange    = function(value) customFormName = value or "" end,
  }))

  table.insert(children, ui.input({
    key         = "custom-url-input",
    value       = customFormUrl,
    controlSize = "md",
    placeholder = tr("panel.add_custom_url_placeholder"),
    onChange    = function(value) customFormUrl = value or "" end,
  }))

  table.insert(children, ui.input({
    key         = "custom-cover-input",
    value       = customFormCover,
    controlSize = "md",
    placeholder = tr("panel.add_custom_cover_placeholder"),
    onChange    = function(value) customFormCover = value or "" end,
  }))

  table.insert(children, ui.row({ gap = 8, align = "center" }, {
    ui.button({
      text         = tr("panel.add_custom_save"),
      variant      = "primary",
      controlSize  = "md",
      contentAlign = "center",
      onClick      = saveCustomStation,
    }),
    ui.button({
      text         = tr("panel.add_custom_cancel"),
      variant      = "ghost",
      controlSize  = "md",
      contentAlign = "center",
      onClick      = openCustom,
    }),
  }))

  return children
end

local function queueIndex()
  if playQueue == nil or playingUuid == nil then
    return 0
  end
  for i, s in ipairs(playQueue) do
    if s.uuid == playingUuid then
      return i
    end
  end
  return 0
end

local function skipPlaying(dir)
  local n = playQueue and #playQueue or 0
  if n < 2 then
    return
  end
  local idx = queueIndex()
  if idx == 0 then
    return
  end
  playStation(playQueue[((idx - 1 + dir) % n) + 1], playQueueView)
end

local function playRandomStation()
  local n = playQueue and #playQueue or 0
  if n == 0 then
    return
  end
  local idx = math.random(1, n)
  if n > 1 and playQueue[idx].uuid == playingUuid then
    idx = idx % n + 1
  end
  playStation(playQueue[idx], playQueueView)
end

local function pinPlaying(list)
  if list == nil or playingUuid == nil then
    return
  end
  for i = 1, #list do
    if list[i].uuid == playingUuid then
      if i > 1 then
        local s = list[i]
        table.remove(list, i)
        table.insert(list, 1, s)
      end
      return
    end
  end
end

local function gotoPlayingStation()
  perf.page, perf.wantNext = {}, {}
  if playingUuid == nil then
    return
  end
  errorMessage = ""
  hoveredKey = nil
  revealNonce = revealNonce + 1
  if (playingUuid or ""):match("^custom%-") ~= nil then
    view = "custom"
    pinPlaying(customStations)
  elseif playQueueView == "country" and selectedCode ~= nil then
    view = "country"
    if stations == nil then
      stations = playQueue
      stationsDone = playQueueDone
      stationsOffset = playQueueOffset
    end
    stationQuery = ""
    stationQueryKey = stationQueryKey + 1
    pinPlaying(stations)
  elseif playQueueView == "genre" then
    view = "genre"
    if selectedGenre == nil then
      selectedGenre = chipForPlayingStation()
    end
    if genreStations == nil then
      genreStations = playQueue
      genreDone = playQueueDone
      genreOffset = playQueueOffset
    end
    genreQuery = ""
    genreQueryKey = genreQueryKey + 1
    pinPlaying(genreStations)
  elseif playQueueView == "search" then
    view = "search"
    if globalResults == nil then
      globalResults = playQueue
      globalDone = playQueueDone
      globalOffset = playQueueOffset
    end
    pinPlaying(globalResults)
  elseif playQueueView == "all_stations" then
    view = "all_stations"
    if allStations == nil then
      allStations = playQueue
      allDone = playQueueDone
      allOffset = playQueueOffset
    end
    pinPlaying(allStations)
  elseif playQueueView == "favorites" then
    view = "favorites"
    pinPlaying(favorites)
  elseif playQueueView == "custom" then
    view = "custom"
    pinPlaying(customStations)
  else
    return
  end
  render()
end

renderMiniPlayer = function()
  if playingUuid == nil then
    return nil
  end
  panel.setNeedsFrameTick(true)
  local thumb = artwork.thumbFor(playingUuid)
  local parts = {}
  table.insert(parts, stationArt(thumb, 22, "radio"))
  local now = noctalia.nowMs() / 1000
  local wave = (math.sin(now / 0.8 * math.pi) + 1) / 2
  local alpha = math.floor((0.20 + 0.80 * wave) * 255)
  local liveColor = LIVE_GREEN .. string.format("%02x", alpha)
  local nameColor = "on_surface"
  local infoParts = {}
  local stationLabel = playingName
  if #stationLabel > 30 then
    stationLabel = string.sub(stationLabel, 1, 30) .. "…"
  end
  local miniFlag = flagEmoji(playingStation ~= nil and playingStation.countrycode or nil)
  local nameRowParts = {}
  if miniFlag ~= "" then
    table.insert(nameRowParts, ui.label({ text = miniFlag, fontSize = 11 }))
  end
  table.insert(nameRowParts, ui.label({ text = stationLabel, fontSize = 11, maxLines = 1, maxWidth = 370, color = nameColor }))
  table.insert(nameRowParts, ui.glyph({ name = "access-point", size = 12, color = liveColor }))
  table.insert(infoParts, ui.row({ gap = 4, align = "center", minWidth = 0 }, nameRowParts))
  if currentSongTitle ~= "" then
    local MARQUEE_VIEW = 34
    local CHAR_PX = 4
    local MARQUEE_PAUSE = 2.5
    local len = #currentSongTitle
    local marqueeText = currentSongTitle
    local marqueePad = 0
    if len > MARQUEE_VIEW then
      local scrollT = len / MARQUEE_SPEED
      local cycle = scrollT + MARQUEE_PAUSE
      local t = now % cycle
      if t < scrollT then
        local progress = t * MARQUEE_SPEED
        local charIdx = math.floor(progress)
        local frac = progress - math.floor(progress)
        marqueePad = math.floor((1 - frac) * CHAR_PX)
        marqueeText = string.sub(currentSongTitle, charIdx + 1, math.min(charIdx + MARQUEE_VIEW, len))
      else
        marqueeText = string.sub(currentSongTitle, 1, math.min(MARQUEE_VIEW, len))
      end
    end
    table.insert(infoParts, ui.row({ align = "center", minWidth = 0, paddingH = marqueePad }, {
      ui.label({
        key      = "song-title-marquee",
        text     = marqueeText,
        fontSize = 10,
        maxLines = 1,
        maxWidth = 370,
        color    = "on_surface/0.65",
      }),
    }))
  end
  local infoCol = ui.column({
    gap = 2,
    align = "start",
    flexGrow = 1,
    minWidth = 0,
    maxWidth = 260,
    flexShrink = 1,
  }, infoParts)

  local leftParts = {}
  for _, child in ipairs(parts) do
    table.insert(leftParts, child)
  end
  table.insert(leftParts, infoCol)

  local leftGroup = ui.row({
    gap = 6,
    align = "center",
    flexGrow = 1,
    minWidth = 0,
    maxWidth = 420,
    flexShrink = 1,
  }, leftParts)

  local hasQueue = (playQueue ~= nil and #playQueue > 1)
  local controls = {
    ui.button({
      glyph       = "player-skip-back",
      variant     = "ghost",
      controlSize = "sm",
      tooltip     = tr("panel.prev_tooltip"),
      enabled     = hasQueue,
      onClick     = function() skipPlaying(-1) end,
    }),
    ui.button({
      glyph       = "dice",
      variant     = "ghost",
      controlSize = "sm",
      tooltip     = tr("panel.random_tooltip"),
      enabled     = hasQueue,
      onClick     = playRandomStation,
    }),
    ui.button({
      glyph       = "player-skip-forward",
      variant     = "ghost",
      controlSize = "sm",
      tooltip     = tr("panel.next_tooltip"),
      enabled     = hasQueue,
      onClick     = function() skipPlaying(1) end,
    }),
  }

  local playingFaved = false
  if playingStation ~= nil then
    playingFaved = isFavorite(playingStation.uuid)
  end
  table.insert(controls, ui.button({
    glyph       = playingFaved and "star-filled" or "star",
    variant     = "ghost",
    controlSize = "sm",
    tooltip     = playingFaved and tr("panel.unfavorite_tooltip") or tr("panel.favorite_tooltip"),
    enabled     = (playingStation ~= nil),
    onClick     = function()
      if playingStation ~= nil then
        toggleFavorite(playingStation)
      end
    end,
  }))
  table.insert(controls, ui.button({
    glyph       = "playlist",
    variant     = "ghost",
    controlSize = "sm",
    tooltip     = tr("panel.goto_list_tooltip"),
    enabled     = (playQueue ~= nil),
    onClick     = gotoPlayingStation,
  }))
  table.insert(controls, ui.button({
    glyph       = "square",
    variant     = "primary",
    controlSize = "sm",
    tooltip     = tr("panel.stop_tooltip"),
    onClick     = stopPlayback,
  }))

  local controlCol = ui.row({
    gap = 6,
    align = "center",
    flexShrink = 0,
    marginLeft = "auto",
  }, controls)

  local silent = playerMuted or playerVolume == 0
  local volumeGlyph = "volume"
  if silent then
    volumeGlyph = "volume-off"
  elseif playerVolume < 50 then
    volumeGlyph = "volume-2"
  end
  local volumeRow = ui.row({
    gap   = 6,
    align = "center",
    width = "100%",
  }, {
    ui.button({
      glyph       = volumeGlyph,
      variant     = "ghost",
      controlSize = "sm",
      tooltip     = silent and tr("panel.unmute_tooltip") or tr("panel.mute_tooltip"),
      onClick     = toggleMute,
    }),
    ui.slider({
      key         = "wr-volume",
      min         = 0,
      max         = 100,
      step        = 1,
      value       = playerMuted and 0 or playerVolume,
      controlSize = "sm",
      flexGrow    = 1,
      onChange    = setVolume,
    }),
    ui.label({
      text      = silent and tr("panel.muted") or (tostring(playerVolume) .. "%"),
      fontSize  = 10,
      color     = silent and "on_surface/0.5" or "primary",
      width     = 40,
      textAlign = "end",
    }),
  })

  local topRow = ui.row({
    gap     = 6,
    align   = "center",
    justify = "space_between",
    width   = "100%",
  }, { leftGroup, controlCol })

  -- Keep a row as the outer box: as a direct child of the root column, a
  -- column would be stretched to fill spare panel height in short views.
  return ui.row({
    align       = "center",
    paddingH    = 8,
    paddingV    = 6,
    radius      = 8,
    fill        = "primary/0.12",
    border      = "primary/0.25",
    borderWidth = 1,
    width       = "100%",
  }, {
    ui.column({ gap = 2, flexGrow = 1, minWidth = 0 }, { topRow, volumeRow }),
  })
end

render = function()
  perf.dirty = false
  perf.lastRender = noctalia.nowMs()
  local children = {}

  local headerParts = {
    ui.glyph({ name = "radio", size = 18, color = "primary" }),
    ui.label({ text = tr("panel.title"), fontSize = 15, fontWeight = "bold", color = "on_surface", flexGrow = 1 }),
  }
  if view ~= "dashboard" then
    table.insert(headerParts, 2, ui.button({
      glyph       = "chevron-left",
      variant     = "ghost",
      controlSize = "md",
      tooltip     = tr("panel.back_tooltip"),
      onClick     = "onBack",
    }))
  end
  table.insert(headerParts, ui.button({
    glyph       = "search",
    variant     = "ghost",
    controlSize = "md",
    tooltip     = tr("panel.search_countries_placeholder"),
    onClick     = "onOpenCountrySearch",
  }))
  table.insert(headerParts, ui.button({
    glyph       = (#favorites > 0) and "star-filled" or "star",
    text        = (#favorites > 0) and tostring(#favorites) or nil,
    variant     = "outline",
    controlSize = "md",
    tooltip     = tr("panel.favorites_title"),
    onClick     = "onOpenFavorites",
  }))
  table.insert(headerParts, ui.button({
    glyph       = "broadcast",
    text        = (#customStations > 0) and tostring(#customStations) or nil,
    variant     = "outline",
    controlSize = "md",
    tooltip     = tr("panel.custom_title"),
    onClick     = openCustom,
  }))

  table.insert(children, ui.row({ gap = 6, align = "center" }, headerParts))
  table.insert(children, ui.separator({}))

  local body
  if view == "country" then
    body = renderCountry()
  elseif view == "genre" then
    body = renderGenre()
  elseif view == "favorites" then
    body = renderFavorites()
  elseif view == "custom" then
    body = renderCustom()
  elseif view == "add_custom" then
    body = renderAddCustom()
  elseif view == "search" then
    body = renderGlobalSearch()
  elseif view == "country_search" then
    body = renderCountrySearch()
  elseif view == "all_stations" then
    body = renderAllStations()
  elseif view == "all_countries" then
    body = renderAllCountries()
  else
    body = renderDashboard()
  end
  for _, el in ipairs(body) do
    table.insert(children, el)
  end

  local mini = renderMiniPlayer()
  if mini ~= nil then
    table.insert(children, ui.separator({}))
    table.insert(children, mini)
  end

  panel.render(ui.column({ key = "root-" .. view, gap = 8, padding = 12, flexGrow = 1, align = "stretch" }, children))
end

function onOpen(_context)
  perf.page, perf.wantNext = {}, {}
  restorePlayingState()
  local cachedCountries = readCachedJson("countries.json", COUNTRIES_CACHE_AGE)
  if cachedCountries ~= nil then
    countries = sanitizeCountries(cachedCountries)
  end
  local cachedStats = readCachedJson("stats.json", COUNTRIES_CACHE_AGE)
  if cachedStats ~= nil then
    stats = cachedStats
  end
  view = "dashboard"
  query = ""
  queryKey = queryKey + 1
  hoveredKey = nil
  beginStatsPulse()
  render()
  fetchCountries()
end

function onBack()
  perf.page, perf.wantNext = {}, {}
  if view == "add_custom" then
    customFormName = ""
    customFormUrl = ""
    customFormCover = ""
    customFormIndex = nil
    view = "custom"
  elseif view == "genre" then
    view = "dashboard"
    selectedGenre = nil
  elseif view == "search" then
    view = "dashboard"
    globalSearchNonce = globalSearchNonce + 1
    globalSearch = ""
    globalSearchKey = globalSearchKey + 1
    globalResults = nil
    globalOffset = 0
    globalDone = false
    globalErr = false
    globalLoading = false
  else
    view = "dashboard"
  end
  if view == "dashboard" then
    query = ""
    queryKey = queryKey + 1
    beginStatsPulse()
  end
  stations = nil
  genreStations = nil
  allStations = nil
  allOffset = 0
  allDone = false
  allErr = false
  allLoading = false
  allCountryShown = COUNTRIES_PAGE
  errorMessage = ""
  hoveredKey = nil
  render()
end

-- mpv is started detached so it can outlive the panel (and a shell restart),
-- but turning the plugin off or removing it must not leave it playing.
function onExit(_signal, reason)
  if reason ~= "disable" and reason ~= "uninstall" then
    return
  end
  local pidFile = shellQuote(getDataDir() .. "/player.pid")
  noctalia.runAsync(
    "pid=$(cat " .. pidFile .. " 2>/dev/null); "
    .. "case \"$(cat /proc/$pid/comm 2>/dev/null)\" in mpv|ffplay) kill \"$pid\" 2>/dev/null;; esac"
  )
  pcall(clearPlayingState)
end

function onStop()
  stopPlayback()
end

function onOpenFavorites()
  perf.page, perf.wantNext = {}, {}
  view = "favorites"
  errorMessage = ""
  render()
end

function onSearchCountries(value)
  perf.page.csearch = nil
  query = value or ""
  render()
end

function onStationSearch(value)
  perf.page, perf.wantNext = {}, {}
  stationQuery = value or ""
  render()
end

function onGenreSearch(value)
  perf.page, perf.wantNext = {}, {}
  genreQuery = value or ""
  render()
end

function onLoadMore()
  if stationsOffset > 0 then
    fetchStations(stationsOffset)
  end
end

function onOpenGlobalSearch()
  perf.page, perf.wantNext = {}, {}
  view = "search"
  errorMessage = ""
  globalSearch = ""
  globalSearchKey = globalSearchKey + 1
  globalResults = nil
  globalOffset = 0
  globalDone = false
  globalErr = false
  globalLoading = false
  globalSearchNonce = globalSearchNonce + 1
  render()
end

function onOpenCountrySearch()
  perf.page.csearch = nil
  view = "country_search"
  errorMessage = ""
  query = ""
  queryKey = queryKey + 1
  render()
end

function onDashboardSearchRadio(value)
  perf.page, perf.wantNext = {}, {}
  view = "search"
  globalSearch = value or ""
  globalSearchKey = globalSearchKey + 1
  globalResults = nil
  globalOffset = 0
  globalDone = false
  globalErr = false
  globalLoading = false
  globalSearchNonce = globalSearchNonce + 1
  render()
  noctalia.runAsync(string.format("sleep %.3f", SEARCH_DEBOUNCE_MS / 1000), function()
    fetchGlobalSearch(0)
  end)
end

function onGlobalSearchChanged(value)
  perf.page, perf.wantNext = {}, {}
  globalSearch = value or ""
  local q = noctalia.string.trim(globalSearch)
  if #q < 2 then
    globalSearchNonce = globalSearchNonce + 1
    globalResults = nil
    globalOffset = 0
    globalDone = false
    globalErr = false
    globalLoading = false
    render()
    return
  end
  globalSearchNonce = globalSearchNonce + 1
  local nonce = globalSearchNonce
  render()
  noctalia.runAsync(string.format("sleep %.3f", SEARCH_DEBOUNCE_MS / 1000), function()
    if globalSearchNonce == nonce then
      fetchGlobalSearch(0)
    end
  end)
end

function onLoadMoreGlobal()
  if globalOffset > 0 then
    fetchGlobalSearch(globalOffset)
  end
end

function onLoadMoreGenre()
  if genreOffset > 0 then
    fetchGenreStations(genreOffset)
  end
end

function onLoadMoreAllStations()
  if allOffset > 0 then
    fetchAllStations(allOffset)
  end
end

function onFrameTick(_deltaMs)
  if playingUuid ~= nil then
    local nowMs = noctalia.nowMs()
    if nowMs - lastSongPoll >= SONG_POLL_INTERVAL then
      lastSongPoll = nowMs
      pollSongTitle()
    end
  end
  local nowMs = noctalia.nowMs()
  if favAnimUuid ~= nil and nowMs - favAnimStart >= FAV_ANIM_MS then
    favAnimUuid = nil
    perf.dirty = true
  end
  if pulseStart >= 0 and view ~= "dashboard" then
    pulseStart = -1
  end
  -- The dashboard count-up runs at full rate. Everything else (mini player,
  -- finished downloads, hover) is rate limited, as each render rebuilds the list.
  local since = nowMs - perf.lastRender
  if pulseStart >= 0
    or (perf.dirty and since >= perf.dirtyEveryMs)
    or (playingUuid ~= nil and since >= perf.renderEveryMs) then
    render()
  end
  if favAnimUuid == nil and playingUuid == nil and pulseStart < 0 and not perf.dirty then
    panel.setNeedsFrameTick(false)
  end
end

function onConfigChanged()
  render()
end

-- Adopt station changes made outside the panel (native media Next/Previous, or
-- a wheel gesture on the bar widget). The sync service publishes the station it
-- reads from now.json, keyed by the mpv session started above.
noctalia.state.watch("playing", function(value)
  if type(value) ~= "table" then
    return
  end
  if playerSession == nil or playerSession == "" then
    return
  end
  if value.session ~= playerSession then
    return
  end
  local uuid = value.uuid
  if type(uuid) ~= "string" or uuid == "" or uuid == playingUuid then
    return
  end
  if type(playQueue) ~= "table" then
    return
  end
  local station = nil
  for _, entry in ipairs(playQueue) do
    if entry.uuid == uuid then
      station = entry
      break
    end
  end
  if station == nil then
    return
  end
  playingUuid = uuid
  playingName = tostring(station.name or "")
  playingUrl = tostring(station.url or "")
  playingStation = station
  currentSongTitle = ""
  ensureStationCountry(station)
  render()
end)
