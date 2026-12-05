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
-- discord_rpc.py runs only while the setting is on. It is kept alive by a
-- control file that this service refreshes; when the setting is turned off
-- the file says enabled=false and the helper clears the presence and exits.
-- If Noctalia stops refreshing it, the helper notices and exits on its own.

local DISCORD_REFRESH_MS = 5000
local discordLastMs = nil
local discordWasEnabled = nil
local discordMissingIdLogged = false
local hasPython = noctalia.commandExists("python3")

local function shellQuote(s)
  return "'" .. tostring(s):gsub("'", "'\\''") .. "'"
end

local function discordHelperPath()
  local ok, dir = pcall(noctalia.pluginDir)
  if not ok or type(dir) ~= "string" or dir == "" then
    return nil
  end
  local path = dir .. "/discord_rpc.py"
  return noctalia.fileExists(path) and path or nil
end

local function writeDiscordControl(enabled, clientId)
  local ok, encoded = pcall(noctalia.json.encode, {
    enabled = enabled,
    client_id = clientId or "",
  })
  if ok and encoded ~= nil then
    noctalia.writeFile(getDataDir() .. "/discord-rpc.json", encoded)
  end
end

local function ensureDiscordHelper()
  local helper = discordHelperPath()
  if helper == nil or not hasPython then
    return
  end
  local pidFile = getDataDir() .. "/discord-rpc.pid"
  local cmd = string.format(
    "pid=$(cat %s 2>/dev/null); "
      .. "if [ -n \"$pid\" ] && grep -q discord_rpc.py /proc/$pid/cmdline 2>/dev/null; then exit 0; fi; "
      .. "python3 -I %s %s >%s 2>&1 & echo $! > %s",
    shellQuote(pidFile),
    shellQuote(helper),
    shellQuote(getDataDir()),
    shellQuote(getDataDir() .. "/discord-rpc.log"),
    shellQuote(pidFile)
  )
  noctalia.runAsync(cmd)
end

local function syncDiscord()
  local enabled = noctalia.getConfig("discord_rpc") == true
  local clientId = noctalia.string.trim(tostring(noctalia.getConfig("discord_client_id") or ""))
  if enabled and not clientId:match("^%d+$") then
    if not discordMissingIdLogged then
      discordMissingIdLogged = true
      noctalia.log("world-radio: Discord Rich Presence is on but the Discord application ID is empty or invalid")
    end
    enabled = false
  elseif enabled then
    discordMissingIdLogged = false
  end

  if not enabled then
    if discordWasEnabled ~= false then
      -- Also runs once at startup, so a helper left over from a previous
      -- session stops even if the option was turned off in between.
      writeDiscordControl(false, "")
      discordWasEnabled = false
    end
    return
  end

  local now = noctalia.nowMs()
  if discordWasEnabled ~= true or discordLastMs == nil or now - discordLastMs >= DISCORD_REFRESH_MS then
    discordWasEnabled = true
    discordLastMs = now
    writeDiscordControl(true, clientId)
    ensureDiscordHelper()
  end
end

function update()
  syncPlaying()
  pcall(syncDiscord)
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

function onIpc(event, payload)
  local ev = tostring(event or ""):lower()
  local arg = type(payload) == "string" and payload:lower() or ""
  if ev == "next" or ev == "skip" or arg == "next" then
    mprisCall("Next")
  elseif ev == "previous" or ev == "prev" or arg == "previous" or arg == "prev" then
    mprisCall("Previous")
  end
end
