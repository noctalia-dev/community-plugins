--!nonstrict
-- Shared helpers for Noctalia Spotify Player entries.

local M = {}

M.PLUGIN_ID = "jeffubitsa/spotify-player"
M.PANEL_ID = "jeffubitsa/spotify-player:player"

function M.daemonPort(): number
  local port = noctalia.getConfig("daemon_port")
  if type(port) == "number" and port >= 1024 and port <= 65535 then
    return math.floor(port)
  end
  return 19731
end

function M.baseUrl(): string
  return `http://127.0.0.1:{M.daemonPort()}`
end

function M.backendMode(): string
  local mode = noctalia.getConfig("backend_mode")
  if mode == "spicetify" or mode == "webapi" or mode == "auto" then
    return mode
  end
  return "auto"
end

function M.clientId(): string
  local cid = noctalia.getConfig("client_id")
  if type(cid) == "string" then
    return noctalia.string.trim(cid)
  end
  return ""
end

function M.searchLimit(): number
  local lim = noctalia.getConfig("search_limit")
  if type(lim) == "number" then
    return math.clamp(math.floor(lim), 5, 25)
  end
  return 10
end

function M.autoLaunchSpotify(): boolean
  return noctalia.getConfig("auto_launch_spotify") ~= false
end

function M.playbackEngine(): string
  local eng = noctalia.getConfig("playback_engine")
  if eng == "soloist" or eng == "spotify_desktop" or eng == "auto" then
    return eng
  end
  return "soloist"
end

function M.soloistName(): string
  local name = noctalia.getConfig("soloist_name")
  if type(name) == "string" and noctalia.string.trim(name) ~= "" then
    return noctalia.string.trim(name)
  end
  return "Noctalia"
end

function M.soloistApiKey(): string
  local key = noctalia.getConfig("soloist_api_key")
  if type(key) == "string" then
    return noctalia.string.trim(key)
  end
  return ""
end

local RU_TO_LATIN_KEY: { [string]: string } = {
  cyrillic_shorti = "q",
  cyrillic_tse = "w",
  cyrillic_u = "e",
  cyrillic_ka = "r",
  cyrillic_ie = "t",
  cyrillic_en = "y",
  cyrillic_ghe = "u",
  cyrillic_sha = "i",
  cyrillic_shcha = "o",
  cyrillic_ze = "p",
  cyrillic_ef = "a",
  cyrillic_yeru = "s",
  cyrillic_ve = "d",
  cyrillic_a = "f",
  cyrillic_pe = "g",
  cyrillic_er = "h",
  cyrillic_o = "j",
  cyrillic_el = "k",
  cyrillic_de = "l",
  cyrillic_ya = "z",
  cyrillic_che = "x",
  cyrillic_es = "c",
  cyrillic_em = "v",
  cyrillic_i = "b",
  cyrillic_te = "n",
  cyrillic_softsign = "m",
  ["й"] = "q", ["ц"] = "w", ["у"] = "e", ["к"] = "r", ["е"] = "t",
  ["н"] = "y", ["г"] = "u", ["ш"] = "i", ["щ"] = "o", ["з"] = "p",
  ["ф"] = "a", ["ы"] = "s", ["в"] = "d", ["а"] = "f", ["п"] = "g",
  ["р"] = "h", ["о"] = "j", ["л"] = "k", ["д"] = "l",
  ["я"] = "z", ["ч"] = "x", ["с"] = "c", ["м"] = "v", ["и"] = "b",
  ["т"] = "n", ["ь"] = "m",
}

local SYMBOL_TO_KEYSYM: { [string]: string } = {
  [" "] = "space",
  [","] = "comma",
  ["."] = "period",
  ["["] = "bracketleft",
  ["]"] = "bracketright",
  ["-"] = "minus",
  ["="] = "equal",
}

function M.normalizeKeyChord(raw: string?): string
  if type(raw) ~= "string" then
    return ""
  end
  if raw == " " then
    return "space"
  end
  local s = string.lower(noctalia.string.trim(raw))
  if s == "" then
    return ""
  end
  if SYMBOL_TO_KEYSYM[s] ~= nil then
    return SYMBOL_TO_KEYSYM[s]
  end
  if RU_TO_LATIN_KEY[s] ~= nil then
    return RU_TO_LATIN_KEY[s]
  end
  return s
end

function M.keyPlayPause(): string
  local k = M.normalizeKeyChord(noctalia.getConfig("key_play_pause"))
  return k ~= "" and k or "space"
end

function M.keyPrevTrack(): string
  local k = M.normalizeKeyChord(noctalia.getConfig("key_prev_track"))
  return k ~= "" and k or "q"
end

function M.keyNextTrack(): string
  local k = M.normalizeKeyChord(noctalia.getConfig("key_next_track"))
  return k ~= "" and k or "e"
end

-- Unified Spotify player snapshot: prefers live native MPRIS when official
-- Spotify desktop is running, and seamlessly falls back to the Web API
-- remote_player snapshot (used for librespot or other Connect devices) with
-- smooth local position projection.
function M.currentPlayer(remote: any): { [string]: any }?
  local mp = noctalia.mediaPlayer()
  if M.isSpotifyPlayer(mp) and tostring(mp.title or "") ~= "" then
    return {
      source = "mpris",
      status = tostring(mp.status or "Stopped"),
      title = tostring(mp.title or ""),
      artist = M.joinArtists(mp.artists),
      album = tostring(mp.album or ""),
      trackId = M.extractTrackId(mp),
      mprisTrackId = tostring(mp.trackId or ""),
      artUrl = tostring(mp.artUrl or ""),
      coverPath = "",
      positionMs = math.floor(tonumber(mp.positionMs) or 0),
      lengthMs = math.floor(tonumber(mp.lengthMs) or 0),
      deviceName = "Spotify",
    }
  end
  if type(remote) == "table" and remote.active == true and tostring(remote.title or "") ~= "" then
    local basePos = math.floor(tonumber(remote.positionMs) or 0)
    local dur = math.floor(tonumber(remote.durationMs) or 0)
    local fetchedAt = tonumber(remote.fetchedAtMs) or 0
    local pos = basePos
    if remote.isPlaying == true and fetchedAt > 0 then
      local elapsed = math.max(0, noctalia.nowMs() - fetchedAt)
      pos = basePos + math.floor(elapsed)
      if dur > 0 and pos > dur then
        pos = dur
      end
    end
    return {
      source = "webapi",
      status = remote.isPlaying == true and "Playing" or "Paused",
      title = tostring(remote.title or ""),
      artist = tostring(remote.artists or ""),
      album = tostring(remote.album or ""),
      trackId = tostring(remote.trackId or ""),
      mprisTrackId = "",
      artUrl = tostring(remote.coverUrl or ""),
      coverPath = tostring(remote.coverPath or ""),
      positionMs = pos,
      lengthMs = dur,
      volume = tonumber(remote.volume),
      shuffle = remote.shuffle == true,
      shuffleMode = tostring(remote.shuffleMode or (remote.shuffle == true and "on" or "off")),
      loop = tostring(remote.loop or "None"),
      deviceName = tostring(remote.deviceName or ""),
    }
  end
  return nil
end

function M.formatMs(ms: number?): string
  if type(ms) ~= "number" or ms <= 0 then
    return "0:00"
  end
  local totalSec = math.floor(ms / 1000)
  local mins = math.floor(totalSec / 60)
  local secs = totalSec % 60
  return string.format("%d:%02d", mins, secs)
end

function M.joinArtists(artists: any): string
  if type(artists) == "string" then
    return artists
  end
  if type(artists) == "table" then
    local parts = {}
    for _, a in ipairs(artists) do
      if type(a) == "string" and a ~= "" then
        table.insert(parts, a)
      end
    end
    return table.concat(parts, ", ")
  end
  return ""
end

function M.isSpotifyPlayer(mp: any): boolean
  if type(mp) ~= "table" then
    return false
  end
  local bus = string.lower(tostring(mp.busName or ""))
  local id = string.lower(tostring(mp.identity or ""))
  local de = string.lower(tostring(mp.desktopEntry or ""))
  return bus:find("spotify", 1, true) ~= nil
    or id:find("spotify", 1, true) ~= nil
    or de:find("spotify", 1, true) ~= nil
end

function M.extractTrackId(mp: any): string
  if type(mp) ~= "table" then
    return ""
  end
  local url = tostring(mp.url or "")
  local fromUrl = url:match("track/([A-Za-z0-9]+)")
  if fromUrl then
    return fromUrl
  end
  local tid = tostring(mp.trackId or "")
  local fromTid = tid:match("track[:/]([A-Za-z0-9]+)")
  if fromTid then
    return fromTid
  end
  return ""
end

function M.truncateUtf8(str: string, maxChars: number): string
  if type(str) ~= "string" then
    return ""
  end
  local len = utf8.len(str)
  if len == nil then
    if #str <= maxChars then
      return str
    end
    return str:sub(1, maxChars - 1) .. "…"
  end
  if len <= maxChars then
    return str
  end
  local idx = utf8.offset(str, maxChars)
  if idx == nil then
    return str
  end
  return str:sub(1, idx - 1) .. "…"
end

function M.httpGetJson(path: string, callback: (data: any, err: string?) -> ())
  noctalia.http({
    url = M.baseUrl() .. path,
    method = "GET",
  }, function(resp)
    if not resp.ok then
      callback(nil, "Daemon unavailable")
      return
    end
    local decoded = noctalia.json.decode(resp.body)
    if resp.status >= 200 and resp.status < 300 and type(decoded) == "table" then
      callback(decoded, nil)
      return
    end
    local errMsg = (type(decoded) == "table" and decoded.error) or `HTTP {resp.status}`
    callback(nil, tostring(errMsg))
  end)
end

function M.httpPostJson(path: string, payload: { [string]: any }?, callback: ((data: any, err: string?) -> ())?)
  local body = noctalia.json.encode(payload or {}) or "{}"
  noctalia.http({
    url = M.baseUrl() .. path,
    method = "POST",
    headers = { "Content-Type: application/json" },
    body = body,
  }, function(resp)
    if callback == nil then
      return
    end
    if not resp.ok then
      callback(nil, "Daemon unavailable")
      return
    end
    local decoded = noctalia.json.decode(resp.body)
    if resp.status >= 200 and resp.status < 300 then
      callback(decoded or {}, nil)
      return
    end
    local errMsg = (type(decoded) == "table" and decoded.error) or `HTTP {resp.status}`
    callback(nil, tostring(errMsg))
  end)
end

return M
