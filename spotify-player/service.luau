--!nonstrict
-- Background service for Noctalia Spotify Player.
-- Supervises the local Python daemon, subscribes to real-time playback/cover
-- push events via noctalia.httpStream (/api/events) for near-zero latency UI
-- updates, pre-caches cover art & synced lyrics, and handles IPC.

local common = require("./common.luau")

noctalia.setUpdateInterval(1000)

local daemonUp = false
local daemonStarting = false
local startCooldown = 0
local pollTicks = 0
local remoteTicks = 0
local statusInFlight = false
local remoteInFlight = false
local lastTrackKey = ""
local lastCoverUrl = ""
local lyricsInFlight = false
local remotePlayer = nil
local eventStream = nil
local lastEventMs = 0

local updateNowPlayingAssets

local function log(msg: string)
  noctalia.log(`spotify-player: {msg}`)
end

local function syncConfigToDaemon()
  common.httpPostJson("/api/config", {
    mode = common.backendMode(),
    clientId = common.clientId(),
    playbackEngine = common.playbackEngine(),
    soloistName = common.soloistName(),
    soloistApiKey = common.soloistApiKey(),
    autoLaunchSpotify = common.autoLaunchSpotify(),
  }, function(data, err)
    if err == nil and type(data) == "table" then
      noctalia.state.set("daemon_status", data)
    end
  end)
end

local function stopEventStream()
  if eventStream ~= nil then
    eventStream.stop()
    eventStream = nil
  end
end

local function startEventStream()
  if eventStream ~= nil or not daemonUp then
    return
  end
  eventStream = noctalia.httpStream({
    url = common.baseUrl() .. "/api/events",
    method = "GET",
  }, function(line: string)
    if line == "" then
      return
    end
    local msg = noctalia.json.decode(line)
    if type(msg) ~= "table" then
      return
    end
    if msg.event == "now_playing" and type(msg.data) == "table" then
      local data = msg.data
      data.fetchedAtMs = noctalia.nowMs()
      lastEventMs = noctalia.nowMs()
      remotePlayer = data
      noctalia.state.set("remote_player", data)
      if type(data.coverPath) == "string" and data.coverPath ~= "" and noctalia.fileExists(data.coverPath) then
        lastCoverUrl = tostring(data.coverUrl or "")
        noctalia.state.set("now_cover", { url = lastCoverUrl, path = data.coverPath })
      end
      updateNowPlayingAssets()
    end
  end, function(_result)
    eventStream = nil
  end)
end

local function startDaemon()
  if daemonStarting or startCooldown > 0 then
    return
  end
  local pdir = noctalia.pluginDir()
  if not pdir or pdir == "" then
    return
  end
  local dataDir = noctalia.pluginDataDir() or ""
  local script = pdir .. "/backend/spotify_daemon.py"
  local argv = {
    "python3",
    script,
    "--port",
    tostring(common.daemonPort()),
    "--mode",
    common.backendMode(),
    "--playback-engine",
    common.playbackEngine(),
    "--soloist-name",
    common.soloistName(),
    "--auto-launch-spotify",
    common.autoLaunchSpotify() and "true" or "false",
  }
  local cid = common.clientId()
  if cid ~= "" then
    table.insert(argv, "--client-id")
    table.insert(argv, cid)
  end
  local solKey = common.soloistApiKey()
  if solKey ~= "" then
    table.insert(argv, "--soloist-api-key")
    table.insert(argv, solKey)
  end
  if dataDir ~= "" then
    table.insert(argv, "--data-dir")
    table.insert(argv, dataDir)
  end

  daemonStarting = true
  startCooldown = 5
  log(`starting local daemon on 127.0.0.1:{common.daemonPort()}`)
  local ok = noctalia.runAsync(argv)
  if not ok then
    daemonStarting = false
    log("failed to launch python3 spotify_daemon.py")
  end
end

local function pollDaemonStatus()
  if statusInFlight then
    return
  end
  statusInFlight = true
  common.httpGetJson("/api/status", function(data, err)
    statusInFlight = false
    if err == nil and type(data) == "table" and data.ok then
      local wasDown = not daemonUp
      daemonUp = true
      daemonStarting = false
      noctalia.state.set("daemon_up", true)
      noctalia.state.set("daemon_status", data)
      if wasDown then
        syncConfigToDaemon()
      end
      startEventStream()
    else
      daemonUp = false
      stopEventStream()
      noctalia.state.set("daemon_up", false)
      startDaemon()
    end
  end)
end

local function pollRemotePlayer()
  if not daemonUp or remoteInFlight then
    return
  end
  -- If official Spotify desktop is providing MPRIS, no need to poll
  local mp = noctalia.mediaPlayer()
  if common.isSpotifyPlayer(mp) and tostring(mp.title or "") ~= "" then
    return
  end
  -- If Soloist real-time event stream delivered a live state recently, skip Web API polling
  if eventStream ~= nil and type(remotePlayer) == "table" and remotePlayer.source == "soloist" and (noctalia.nowMs() - lastEventMs) < 15000 then
    return
  end
  remoteInFlight = true
  common.httpGetJson("/api/now-playing", function(data, err)
    remoteInFlight = false
    if err == nil and type(data) == "table" then
      data.fetchedAtMs = noctalia.nowMs()
      remotePlayer = data
      noctalia.state.set("remote_player", data)
      updateNowPlayingAssets()
    end
  end)
end

updateNowPlayingAssets = function()
  local cur = common.currentPlayer(remotePlayer)
  if not cur then
    return
  end

  -- 1. Resolve local cover path for the playing track
  local artUrl = tostring(cur.artUrl or "")
  if type(cur.coverPath) == "string" and cur.coverPath ~= "" and noctalia.fileExists(cur.coverPath) then
    if artUrl ~= lastCoverUrl then
      lastCoverUrl = artUrl
      noctalia.state.set("now_cover", { url = artUrl, path = cur.coverPath })
    end
  elseif artUrl ~= "" and artUrl ~= lastCoverUrl and daemonUp then
    lastCoverUrl = artUrl
    common.httpGetJson("/api/cover?url=" .. noctalia.string.urlEncode(artUrl), function(data, err)
      if err == nil and type(data) == "table" and type(data.path) == "string" and data.path ~= "" then
        noctalia.state.set("now_cover", { url = artUrl, path = data.path })
      end
    end)
  end

  -- 2. Pre-fetch synced lyrics whenever the active track changes
  local artist = tostring(cur.artist or "")
  local title = tostring(cur.title or "")
  local album = tostring(cur.album or "")
  local lengthMs = math.floor(tonumber(cur.lengthMs) or 0)
  local trackId = tostring(cur.trackId or "")
  local trackKey = `{artist}||{title}||{trackId}`

  if title ~= "" and trackKey ~= lastTrackKey and daemonUp and not lyricsInFlight then
    lastTrackKey = trackKey
    lyricsInFlight = true
    noctalia.state.set("lyrics", {
      trackKey = trackKey,
      title = title,
      artist = artist,
      loading = true,
      synced = false,
      lines = {},
      plain = "",
      source = "",
    })
    local qs = "title=" .. noctalia.string.urlEncode(title)
      .. "&artist=" .. noctalia.string.urlEncode(artist)
      .. "&album=" .. noctalia.string.urlEncode(album)
      .. `&duration_ms={lengthMs}`
      .. "&track_id=" .. noctalia.string.urlEncode(trackId)
    common.httpGetJson("/api/lyrics?" .. qs, function(data, err)
      lyricsInFlight = false
      if trackKey ~= lastTrackKey then
        return
      end
      if err == nil and type(data) == "table" then
        noctalia.state.set("lyrics", {
          trackKey = trackKey,
          title = title,
          artist = artist,
          loading = false,
          synced = data.synced == true,
          lines = type(data.lines) == "table" and data.lines or {},
          plain = tostring(data.plain or ""),
          source = tostring(data.source or ""),
        })
      else
        noctalia.state.set("lyrics", {
          trackKey = trackKey,
          title = title,
          artist = artist,
          loading = false,
          synced = false,
          lines = {},
          plain = "",
          source = "",
        })
      end
    end)
  end
end

function update()
  if startCooldown > 0 then
    startCooldown -= 1
  end
  pollTicks += 1
  if not daemonUp or pollTicks >= 4 then
    pollTicks = 0
    pollDaemonStatus()
  end
  if daemonUp and eventStream == nil then
    startEventStream()
  end
  remoteTicks += 1
  if remoteTicks >= 3 then
    remoteTicks = 0
    pollRemotePlayer()
  end
  updateNowPlayingAssets()
end

function onConfigChanged()
  if daemonUp then
    syncConfigToDaemon()
  else
    startDaemon()
  end
end

function onIpc(event: string, _payload: string?)
  if event == "open" or event == "toggle" then
    noctalia.togglePanel(common.PANEL_ID)
  elseif event == "play-pause" then
    common.httpPostJson("/api/player", { action = "toggle" })
  elseif event == "next" then
    common.httpPostJson("/api/player", { action = "next" })
  elseif event == "previous" then
    common.httpPostJson("/api/player", { action = "previous" })
  elseif event == "refresh" then
    pollDaemonStatus()
    pollRemotePlayer()
  end
end

function onExit(_signal: number, reason: string)
  stopEventStream()
  if reason == "disable" or reason == "uninstall" or reason == "shutdown" then
    common.httpPostJson("/api/shutdown", {})
  end
end

pollDaemonStatus()
