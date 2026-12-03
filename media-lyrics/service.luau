--!nonstrict
-- media-lyrics service: owns all media/lyrics logic, publishes snapshots.
--
-- Port of Clavis's lyrics stack (shell/Services/LyricsTrackService.qml +
-- shell/core/plugin/lyrics/src/lyrics.cpp) to Noctalia v5 Luau:
--   * Clavis MediaManager.active      -> Noctalia D-Bus aggregator
--                                        dev.noctalia.Mpris GetActivePlayer
--                                        (poll via busctl every 150 ms)
--   * Clavis.Lyrics providers         -> LRCLIB /api/get then /api/search
--   * Lyrics::parseLrc / indexForTime -> pure Luau ports below
--   * cache + local dir               -> pluginDataDir()/lyrics + configured dir
-- Publishes a snapshot table to noctalia.state("media") for the panel.

-- 150ms: the panel has no timer of its own (host never calls panel update(),
-- verified by probe) — it animates the marquee from watch("media") ticks.
-- 150ms keeps the scroll smooth (~0.2 char per tick at 24px/s) without
-- hammering MPRIS.
local POLL_MS = 150
local LRCLIB_UA = "media-lyrics/1.0.2 (Noctalia v5 plugin)"

-- Host-independent lyric logic (LRC parsing, NetEase placeholders/meta/rank,
-- UTF-8 sanitizers) — extracted so it can be unit-tested without the host.
local lyrics_lib = require("./lyrics_lib.luau")

-- NetEase Cloud Music fallback source (public endpoints, no auth): the
-- cloudsearch and song-lyric APIs need a browser User-Agent and a
-- music.163.com Referer — plain requests return an encrypted blob instead.
local NETEASE_UA = "Mozilla/5.0 (X11; Linux x86_64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0.0.0 Safari/537.36"
local NETEASE_REF = "https://music.163.com/"

-- ============================= utility =============================

local function trim(s)
  return noctalia.string.trim(s or "")
end

local function nowMs()
  local ok, v = pcall(function() return noctalia.nowMs() end)
  if ok and type(v) == "number" then return v end
  return os.time() * 1000
end

local function decode(s)
  if type(s) ~= "string" then return nil end
  -- pcall wrapper around the HOST decoder (a truncated/garbage body must not
  -- kill the async callback). NB: the wrapped call is noctalia.json.decode -
  -- wrapping `decode` itself recursed until the stack overflowed and EVERY
  -- decode returned nil (caught by run_scenarios.lua scenario 1).
  local ok, v = pcall(function() return noctalia.json.decode(s) end)
  if ok and type(v) == "table" then return v end
  return nil
end

-- Player filtering (allowlist/blocklist). Each setting is a comma-separated
-- list of identity or bus-name substrings (case-insensitive). allowlist
-- non-empty => only matching players pass; blocklist excludes matches.
local function playerAllowed(ident, busName)
  local allow = trim(noctalia.getConfig("player_allowlist") or "")
  local block = trim(noctalia.getConfig("player_blocklist") or "")
  if allow == "" and block == "" then return true end
  local hay = (ident .. " " .. busName):lower()
  if allow ~= "" then
    local matched = false
    for part in allow:gmatch("[^,]+") do
      if hay:find(trim(part):lower(), 1, true) then matched = true break end
    end
    if not matched then return false end
  end
  if block ~= "" then
    for part in block:gmatch("[^,]+") do
      if hay:find(trim(part):lower(), 1, true) then return false end
    end
  end
  return true
end

-- ============================= state =============================

local snapshot = {
  hasPlayer = false,
  playerName = "",
  title = "",
  artist = "",
  album = "",
  artUrl = "",
  artAspect = 1, -- width/height of the art file (1 when unknown)
  trackUrl = "",
  playing = false,
  canSeek = false,
  canGoNext = false,
  canGoPrev = false,
  shuffle = false,
  loopStatus = "None",
  lengthSec = 0,
  posSec = 0,
  posAtMs = 0, -- wall-clock ms when posSec was sampled (panel interpolates)
  -- lyrics block
  lyricsStatus = "idle", -- idle | loading | ready | empty | error
  lyricsError = "",
  lyricsProvider = "",
  synced = false,
  lyrics = {}, -- { { time = sec, text = "..." }, ... }  (time < 0 = unsynced)
  -- candidate list for the "choose lyrics" selector (LRCLIB search ties)
  lyricsCandidates = {}, -- { { title, artist, album, duration, synced, plain }, ... }
  lyricsVariantIndex = 0, -- 0 = automatic chain, N = picked candidate (1-based)
  -- effective offset (global + per-track override), kept fresh on every publish
  offsetMs = 0,
}

-- ============================= LRC parsing (port of Lyrics::parseLrc) =============================

-- Implementations live in lyrics_lib.luau (require'd above) so they can be
-- unit-tested without the host; these are thin re-exports for call sites that
-- reference the old local names.
local fractionalSeconds = lyrics_lib.fractionalSeconds
local isMetadataLine = lyrics_lib.isMetadataLine
local looksLikeMalformedTimestamp = lyrics_lib.looksLikeMalformedTimestamp
local parseLrc = lyrics_lib.parseLrc


-- ============================= cache / local lyrics =============================

local function sanitizePart(s)
  return lyrics_lib.sanitizePart(s)
end

local function cachePlan(artist, title)
  return lyrics_lib.cachePaths(noctalia.pluginDataDir(), artist, title)
end

local function loadCachedLyrics(artist, title)
  if noctalia.getConfig("use_cache") ~= true then return nil end
  local plan = cachePlan(artist, title)
  if not plan then return nil end
  local raw = noctalia.readFile(plan.file)
  if raw and trim(raw) ~= "" then return raw end
  return nil
end

local function cacheLyrics(artist, title, synced, plain)
  if noctalia.getConfig("use_cache") ~= true then return end
  local plan = cachePlan(artist, title)
  if not plan then return end
  local body = synced ~= "" and synced or plain
  if trim(body) == "" then return end
  -- the folder is created here, not at startup: only a successful lookup
  -- writes anything, and an empty cache directory would just be litter.
  noctalia.mkdirAll(plan.dir)
  noctalia.writeFile(plan.file, body)
end

local function offsetsPath()
  local d = noctalia.pluginDataDir()
  if not d or d == "" then return nil end
  return d .. "/offsets.json"
end

-- In-memory copy of offsets.json: ONE source of truth per VM. Reads and the
-- read-modify-write in adjustOffset hit this table, so rapid requests cannot
-- lose updates (callbacks run serialized on the host's timer). The file is
-- persistence only. The host exposes no rename, so tmp+rename atomicity is
-- unavailable; a torn write on crash degrades to {} on the next load and is
-- accepted. writeOffsets verifies its write and retries once.
local offsetsCache = nil

local function loadOffsets()
  if offsetsCache then return offsetsCache end
  local p = offsetsPath()
  local t = {}
  if p then
    local raw = noctalia.readFile(p)
    local d = raw and decode(raw) or nil
    if type(d) == "table" then t = d end
  end
  offsetsCache = t
  return t
end

local function writeOffsets(t)
  local p = offsetsPath()
  if not p then return end
  local base = noctalia.pluginDataDir()
  if base and base ~= "" then noctalia.mkdirAll(base) end
  local body = noctalia.json.encode(t or {})
  noctalia.writeFile(p, body)
  -- verify-and-retry: a silent writeFile failure must not drop an adjustment
  if noctalia.readFile(p) ~= body then
    noctalia.writeFile(p, body)
  end
end

local function getTrackOffset(key)
  if not key or key == "" then return nil end
  local v = loadOffsets()[key]
  if type(v) == "number" then return v end
  return nil
end

local function setTrackOffset(key, value)
  if not key or key == "" then return end
  writeOffsets(lyrics_lib.updateOffsetMap(loadOffsets(), key, value))
end

local function tryLocalLyrics(artist, title)
  local dirCfg = noctalia.getConfig("local_lyrics_dir")
  if not dirCfg or trim(dirCfg) == "" then return nil end
  local dir = noctalia.expandPath(dirCfg)
  local base = sanitizePart(artist)
  local candidates = {}
  if base ~= "" then
    candidates[#candidates + 1] = dir .. "/" .. base .. " - " .. sanitizePart(title) .. ".lrc"
  end
  candidates[#candidates + 1] = dir .. "/" .. sanitizePart(title) .. ".lrc"
  for _, path in ipairs(candidates) do
    local raw = noctalia.readFile(path)
    if raw and trim(raw) ~= "" then return raw end
  end
  return nil
end

-- Word-timed lyrics lookup (lrcmux.dev, aggregates enhanced LRCs): the only
-- source in the chain that carries per-word times, which is what the karaoke
-- sweep rides on.
local function lrcmuxUrl(artist, title, album, durationSec)
  local url = "https://api.lrcmux.dev/get?format=json&level=word"
    .. "&title=" .. noctalia.string.urlEncode(title)
    .. "&artist=" .. noctalia.string.urlEncode(artist)
  if album ~= "" then url = url .. "&album=" .. noctalia.string.urlEncode(album) end
  if durationSec and durationSec > 0 then
    url = url .. "&duration=" .. tostring(math.floor(durationSec + 0.5))
  end
  return url
end

-- ============================= lyrics pipeline =============================

local currentTrackKey = ""

local function snapshotKey()
  return lyrics_lib.trackKey(snapshot.playerName, snapshot.title, snapshot.artist, snapshot.lengthSec * 1e6)
end
local fetchGeneration = 0
-- Lyrics embedded in the player's own MPRIS metadata (xesam:asText), cached
-- per track key: the aggregator does not forward the field, so we fetch it
-- directly from the player bus once per track change.
local embeddedCache = ""
local embeddedCacheKey = ""

local lastPubSig = ""
local lastPubMs = 0
local pendingRepaint = false
local function currentOffsetMs()
  local global = tonumber(noctalia.getConfig("offset_ms")) or 0
  local override = getTrackOffset(snapshotKey())
  return lyrics_lib.effectiveOffsetMs(global, override)
end

-- Overlay surface lifetime (see overlay.luau): show while a track with
-- lyrics plays, hide on pause/stop/no lyrics. Old hosts without
-- noctalia.layer: a no-op, the panel and widgets are unaffected.
local overlayShown = false

local function updateOverlayVisibility()
  local want = lyrics_lib.overlayVisible({
    overlay_enabled = noctalia.getConfig("overlay_enabled"),
    playing = snapshot.playing == true,
    hasLyrics = #(snapshot.lyrics or {}) > 0,
    status = snapshot.lyricsStatus,
  })
  if want == overlayShown then return end
  overlayShown = want
  local api = noctalia.layer
  if type(api) ~= "table" then return end
  local fn = want and api.show or api.hide
  if type(fn) == "function" then pcall(fn, "overlay") end
end

local function publish()
  snapshot.offsetMs = currentOffsetMs()
  updateOverlayVisibility()
  noctalia.state.set("media", snapshot)
end

-- Publish on CHANGE (+2 s heartbeat), not on every 150 ms tick: the poll
-- re-set the same fields and every surface rebuilt its tree for nothing.
-- Position is in the signature at 1 s resolution so a seek still publishes.
local function publishIfChanged()
  local sig = table.concat({ snapshot.title, snapshot.artist, snapshot.album,
    snapshot.artUrl, tostring(snapshot.artAspect), tostring(snapshot.playing), tostring(math.floor(snapshot.posSec or 0)),
    tostring(snapshot.canSeek), tostring(snapshot.canGoNext), tostring(snapshot.canGoPrev),
    tostring(snapshot.hasPlayer), snapshot.lyricsStatus, tostring(#snapshot.lyrics),
    tostring(currentOffsetMs()) }, "\x1f")
  if sig ~= lastPubSig or (nowMs() - lastPubMs) > 2000 then
    lastPubSig = sig
    lastPubMs = nowMs()
    publish()
  end
end

local function acceptLyrics(provider, synced, plain, key)
  local raw = synced ~= "" and synced or plain
  if trim(raw) == "" then return false end
  -- per-track override lives in offsets.json; effective = global + override
  local globalOffset = tonumber(noctalia.getConfig("offset_ms")) or 0
  local override = getTrackOffset(key)
  local offsetMs = lyrics_lib.effectiveOffsetMs(globalOffset, override)
  -- pcall: a parse failure must reject this candidate, not kill the async
  -- callback — a dead callback unwinds past finishEmpty/finishError and the
  -- panel sticks on "Loading lyrics..." (community-plugins issue #1494).
  local ok, lines = pcall(parseLrc, raw, offsetMs)
  if not ok or type(lines) ~= "table" or #lines == 0 then return false end

  local hasSynced = false
  for _, l in ipairs(lines) do
    if l.time >= 0 then hasSynced = true break end
  end

  snapshot.lyrics = lines
  snapshot.lyricsStatus = "ready"
  snapshot.lyricsProvider = provider
  snapshot.synced = hasSynced
  snapshot.lyricsError = ""
  currentTrackKey = key
  publish()
  return true
end

-- Shell offline switch (`shell.offline_mode`): block network requests to
-- lyric providers. Cache, sidecar .lrc and embedded texts keep working as usual.
local function offlineMode()
  local ok, v = pcall(function() return noctalia.getSetting("shell.offline_mode") end)
  return ok and v == true
end

local function finishEmpty()
  snapshot.lyrics = {}
  snapshot.lyricsStatus = "empty"
  snapshot.lyricsProvider = ""
  snapshot.synced = false
  snapshot.lyricsError = ""
  publish()
end

local function finishError(msg)
  snapshot.lyrics = {}
  snapshot.lyricsStatus = "error"
  snapshot.lyricsProvider = ""
  snapshot.synced = false
  snapshot.lyricsError = msg
  publish()
end

-- Offline: local sources gave nothing and the shell turned the network off. A separate
-- status, so surfaces show "Offline" instead of "No lyrics found".
local function finishOffline()
  snapshot.lyrics = {}
  snapshot.lyricsStatus = "offline"
  snapshot.lyricsProvider = ""
  snapshot.synced = false
  snapshot.lyricsError = ""
  publish()
end

-- Per-word times make the karaoke sweep track the voice. When the text on
-- screen carries none, ask the word-timed source for the same recording and
-- swap it in ONLY when the lyrics match line for line: the text the configured
-- provider gave is never swapped for another variant.
local function tryWordUpgrade(artist, title, album, durationSec, key, gen, shownSynced)
  -- Offline: the upgrade to a word-timed copy is a network request (lrcmux).
  if offlineMode() then return end
  noctalia.runAsync({ "curl", "-sSf", "-m", "8", "--connect-timeout", "5", "-4",
    lrcmuxUrl(artist, title, album, durationSec) }, function(res)
    if gen ~= fetchGeneration or res.exitCode ~= 0 then return end
    local data = type(res.stdout) == "string" and decode(res.stdout) or nil
    local track = type(data) == "table" and data.track or nil
    if type(data) ~= "table" or type(data.lines) ~= "table"
      or not lyrics_lib.trackMatches({ title = title, artist = artist,
          durationSec = durationSec }, type(track) == "table" and track or {}) then
      return
    end
    local lrc = lyrics_lib.wordRowsToLrc(data.lines)
    if lrc == "" or not lrc:find("<%d+:%d%d") then return end
    if not lyrics_lib.textLooksSame(shownSynced, lrc) then return end
    if acceptLyrics("lrcmux", lrc, "", key) then
      cacheLyrics(artist, title, lrc, "")
    end
  end)
end

-- NetEase keeps placeholder "lyrics" for instrumentals / missing words
-- (e.g. "[00:00.000] 纯音乐，请欣赏" = "instrumental music, enjoy", or
-- "暂无歌词" = "no lyrics yet"). Those are NOT lyrics: treat the text as
-- empty so the chain keeps hunting / ends with a clean "no lyrics".
-- Implementation in lyrics_lib.luau (unit-tested).
local isPlaceholderLyrics = lyrics_lib.isPlaceholderLyrics

-- chain: local dir -> embedded (xesam:asText) -> cache -> LRCLIB exact ->
-- LRCLIB search -> NetEase fallback
-- Watchdog (community-plugins issue #1494): armed wherever lyricsStatus becomes
-- "loading" so a dead async callback (host CPU budget, guard drop) cannot leave
-- the panel stuck on "Loading lyrics...". gen/key token checks prevent a stale
-- watchdog from settling a newer load.
-- One timer pump instead of a spawned `sleep` process per deadline (the
-- watchdog and the post-navigate/post-command refreshes each spawned one; a
-- fast track flip left dozens of sleeping processes around). 0.5 s pump.
local timers = {}
local timerPump = false
local function after(ms, fn)
  timers[#timers + 1] = { at = nowMs() + ms, fn = fn }
  if timerPump then return end
  timerPump = true
  local function pump()
    timerPump = false
    local t = nowMs()
    local keep = {}
    for _, e in ipairs(timers) do
      if t >= e.at then pcall(e.fn) else keep[#keep + 1] = e end
    end
    timers = keep
    if #timers > 0 then
      timerPump = true
      noctalia.runAsync({ "sleep", "0.5" }, pump)
    end
  end
  noctalia.runAsync({ "sleep", "0.5" }, pump)
end

local function armLoadWatchdog(gen)
  -- 65 s watchdog: with -m 8 / --connect-timeout 5 the worst LEGAL chain
  -- (lrcmux + lrclib get + lrclib search + netease + 3 lyric fetches, eight
  -- requests) is ~64 s on a link that times out every time. 40 s would cut a
  -- chain that is still honestly working. A dead callback still cannot leave
  -- the panel on "Loading lyrics..." forever.
  after(65000, function()
    if not (snapshot.lyricsStatus == "loading") then return end
    -- Generation check ONLY: gen is the load's real identity (key drift must
    -- not bail an in-flight load).
    if gen ~= nil and gen ~= fetchGeneration then return end
    finishError(noctalia.tr("service.lyrics-unreachable"))
  end)
end

local function loadLyricsForTrack(artist, title, album, durationSec, key, embeddedText, trackUrl)
  fetchGeneration = fetchGeneration + 1
  local gen = fetchGeneration
  -- claim the track key up front: while the fetch is in flight, subsequent
  -- refreshPlayer() ticks must treat this track as UNCHANGED (otherwise every
  -- 500ms tick would invalidate the pending fetch and re-start it forever).
  currentTrackKey = key
  snapshot.trackUrl = trackUrl or snapshot.trackUrl or ""
  snapshot.lyricsStatus = "loading"
  publish()

  -- Arm the 45 s watchdog for THIS load (gen token check lives inside).
  armLoadWatchdog(gen)

  if trim(title) == "" then
    finishEmpty()
    return
  end

  -- 0) sidecar .lrc next to the audio file (user file wins over cache)
  local sidecarRaw = nil
  local sp = lyrics_lib.sidecarLyricPath(trackUrl)
  if sp then
    -- Guard: a sidecar is a regular file of sane size. A FIFO or a huge file
    -- at that path would block or blow the callback budget on readFile.
    local info = nil
    if type(noctalia.fileInfo) == "function" then
      local okInfo, got = pcall(noctalia.fileInfo, sp)
      info = okInfo and type(got) == "table" and got or nil
    end
    local readable = true
    if info then
      if info.isFile == false and info.type ~= nil and info.type ~= "file" then readable = false end
      if tonumber(info.size or 0) > 524288 then readable = false end
    end
    if readable then sidecarRaw = noctalia.readFile(sp) end
    if sidecarRaw and #sidecarRaw > 524288 then sidecarRaw = nil end
  end
  if sidecarRaw and acceptLyrics(noctalia.tr("provider.local"), sidecarRaw, "", key) then
    return
  end

  -- 1) local directory (default ~/.local/share/media-lyrics)
  local localRaw = tryLocalLyrics(artist, title)
  -- an unusable local file must fall through to the next source instead of
  -- returning with the load left unfinished (issue #1494)
  if localRaw and acceptLyrics(noctalia.tr("provider.local"), localRaw, "", key) then
    return
  end

  -- 1.5) lyrics embedded in the player's own metadata (xesam:asText):
  -- exact-track and zero-network; only when the player provides them.
  -- Placeholders are filtered like any other source.
  if embeddedText and trim(embeddedText) ~= "" and not isPlaceholderLyrics(embeddedText) then
    if acceptLyrics(noctalia.tr("provider.embedded"), embeddedText, "", key) then
      return
    end
  end

  -- 2) cache (skip entries that are NetEase-style placeholder text cached
  --    before the placeholder filter existed)
  local cached = loadCachedLyrics(title == "" and "" or artist, title)
  if cached and not isPlaceholderLyrics(cached) then
    acceptLyrics(noctalia.tr("provider.cache"), cached, "", key)
    -- Entries fetched before the word-timed source existed carry no word times.
    -- Show them at once, then quietly upgrade — once per track, because the
    -- upgraded text is re-cached with its markers.
    if not cached:find("<%d+:%d%d") then
      tryWordUpgrade(artist, title, album, durationSec, key, gen, cached)
    end
    return
  end

  -- 3) LRCLIB exact /api/get (fast endpoint), 4) /api/search fallback
  local getUrl = "https://lrclib.net/api/get?track_name=" .. noctalia.string.urlEncode(title)
    .. "&artist_name=" .. noctalia.string.urlEncode(artist)
  if album ~= "" then getUrl = getUrl .. "&album_name=" .. noctalia.string.urlEncode(album) end
  if durationSec and durationSec > 0 then
    getUrl = getUrl .. "&duration=" .. tostring(math.floor(durationSec + 0.5))
  end

  -- fetch via external curl: the built-in noctalia.http hangs against lrclib.net
  -- on this setup (curl=28 timeout, 30s, 0 bytes) while the curl CLI resolves
  -- IPv4 happily (~50ms). Force IPv4 and a short timeout.
  local function httpGetH(url, headers, cb)
    -- -f: 4xx/5xx -> non-zero exit (treated as fetch failure, not parse error).
    -- exitCode is passed through so callers can tell "HTTP miss" (curl -f
    -- exit 22) from a transport/network failure (DNS, timeout, conn reset).
    local argv = { "curl", "-sSf", "-m", "8", "--connect-timeout", "5", "-4" }
    for _, h in ipairs(headers) do
      argv[#argv + 1] = "-H"
      argv[#argv + 1] = h
    end
    argv[#argv + 1] = url
    noctalia.runAsync(argv, function(result)
      cb({ ok = result.exitCode == 0, status = result.exitCode == 0 and 200 or 0,
        body = result.stdout or "", exit = result.exitCode })
    end)
  end

  local function httpGet(url, cb)
    httpGetH(url, { "User-Agent: " .. LRCLIB_UA }, cb)
  end

  -- ── NetEase Cloud Music fallback (last resort, no auth) ──────────────────
  -- NetEase LRCs open with metadata credit lines (作词/作曲/编曲/Artist: …)
  -- that would render as lyric rows; drop them before parsing. The list and
  -- strip live in lyrics_lib.luau (unit-tested).
  local stripNetEaseMeta = lyrics_lib.stripNetEaseMeta

  -- Rank cloudsearch hits: exact/contains matches on title (3/1) and artist
  -- (2/1), plus a duration bonus (2/1) when cloudsearch `dt` (ms) matches the
  -- playing track's length — the timed version of a song is the one whose
  -- timestamps line up. Lives in lyrics_lib.luau (unit-tested).
  local rankNetEaseSongs = lyrics_lib.rankNetEaseSongs

  local function lrcIsSynced(text)
    return lyrics_lib.lrcIsSynced(text)
  end

  -- Accept a candidate and cache it on success. Returns success.
  local function acceptAndCache(provider, synced, plain)
    if acceptLyrics(provider, synced, plain, key) then
      cacheLyrics(artist, title, synced, plain)
      if synced ~= "" and not synced:find("<%d+:%d%d") then
        tryWordUpgrade(artist, title, album, durationSec, key, gen, synced)
      end
      return true
    end
    return false
  end

  local neteaseHeaders = {
    "User-Agent: " .. NETEASE_UA,
    "Referer: " .. NETEASE_REF,
  }

  -- Pick the closest cloudsearch hit, then fetch lyrics for up to 3
  -- candidates. SYNCHRONIZED LRC wins: a plain (untimed) NetEase text is
  -- kept as a fallback while better candidates are still hunted, and an
  -- LRCLIB plain-only hit stashed by the caller is used only when NetEase
  -- produced nothing at all.
  -- Online provider. A miss hands the accumulated plain-text stash to
  -- `nextFn`, so the LAST provider in the configured order is the one that
  -- settles the track (accepting a stash, or reporting empty / unreachable).
  local function fetchNetEase(nextFn, stash)
    if gen ~= fetchGeneration then return end
    -- stash = { provider, synced, plain } (a plain-only hit from the other source).
    local function settle(isError)
      if gen ~= fetchGeneration then return end
      nextFn(stash, isError)
    end
    local searchAttempt = 0
    local function trySearch(query)
      if gen ~= fetchGeneration then return end
      local searchUrl = "https://music.163.com/api/cloudsearch/pc?s="
        .. noctalia.string.urlEncode(query) .. "&type=1&offset=0&limit=10"
      httpGetH(searchUrl, neteaseHeaders, function(resp)
        if gen ~= fetchGeneration then return end
        if not resp.ok then
          settle(true)
          return
        end
        local data = type(resp.body) == "string" and decode(resp.body) or nil
        local songs = data and data.result and type(data.result.songs) == "table"
          and data.result.songs or nil
        if not songs or #songs == 0 then
          -- title-only missed: retry once with "artist title"
          if searchAttempt == 0 and artist ~= "" then
            searchAttempt = 1
            trySearch(artist .. " " .. title)
          else
            settle(false)
          end
          return
        end
        local ranked = rankNetEaseSongs(songs, artist, title, durationSec)
        local tried = 0
        local firstPlain = nil
        local anyNetworkError = false
        local function tryLyric(i)
          if gen ~= fetchGeneration then return end
          if i > #ranked or tried >= 3 then
            if firstPlain then
              nextFn(stash or { provider = "NetEase", synced = "", plain = firstPlain })
            else
              settle(anyNetworkError)
            end
            return
          end
          tried = tried + 1
          -- v1 with yv=1 returns the word-timed `yrc` alongside `lrc`.
          local lyricUrl = "https://music.163.com/api/song/lyric/v1?id="
            .. tostring(ranked[i].id) .. "&lv=1&yv=1&tv=-1"
          httpGetH(lyricUrl, neteaseHeaders, function(resp)
            if gen ~= fetchGeneration then return end
            if not (resp.ok and type(resp.body) == "string") then
              anyNetworkError = true
              tryLyric(i + 1)
              return
            end
            local d = decode(resp.body)
            -- word-timed yrc first: the karaoke sweep rides on per-word times
            local yrc = type(d) == "table" and type(d.yrc) == "table"
              and type(d.yrc.lyric) == "string" and d.yrc.lyric or ""
            local lrcRaw = type(d) == "table" and type(d.lrc) == "table"
              and type(d.lrc.lyric) == "string" and trim(d.lrc.lyric) or ""
            -- The rest is TEXT work: yrc->LRC, metadata strip, parse. On a
            -- word-timed lyric those measured 24.7 ms against the host's 25 ms
            -- per-callback CPU budget (issue #1692), so one dense track killed
            -- the callback and the chain reported a bogus network error. Run it
            -- in a FRESH callback: every callback starts with a clean budget.
            noctalia.runAsync({ "sleep", "0.02" }, function()
              if gen ~= fetchGeneration then return end
              local lrc = yrc ~= "" and lyrics_lib.yrcToLrc(yrc) or ""
              if lrc == "" then lrc = lrcRaw end
              if lrc == "" then
                tryLyric(i + 1)
                return
              end
              providerServed = true
              lrc = stripNetEaseMeta(lrc)
              if trim(lrc) == "" then
                tryLyric(i + 1)
                return
              end
              if isPlaceholderLyrics(lrc) then
                -- instrumental placeholder (纯音乐/暂无歌词): next candidate
                tryLyric(i + 1)
                return
              end
              if lrcIsSynced(lrc) then
                if not acceptAndCache("NetEase", lrc, "") then
                  tryLyric(i + 1)  -- parsed but unusable: next candidate
                end
                return
              end
              -- plain (untimed) LRC: keep as the fallback, keep hunting
              -- for a synced copy in the remaining candidates
              if not firstPlain then firstPlain = lrc end
              tryLyric(i + 1)
            end)
          end)
        end
        tryLyric(1)
      end)
    end
    if title ~= "" then
      trySearch(title)
    else
      settle(false)
    end
  end

  -- Word-timed source. Same contract as the others; a wrong recording is
  -- refused (strict match) and the chain moves on — a remix's timings over the
  -- original would desync every line.
  local function fetchLrcmux(nextFn, stash)
    if gen ~= fetchGeneration then return end
    httpGet(lrcmuxUrl(artist, title, album, durationSec), function(resp)
      if gen ~= fetchGeneration then return end
      if not resp.ok then
        nextFn(stash, resp.exit ~= 22)
        return
      end
      if type(resp.body) == "string" then
        local data = decode(resp.body)
        local track = type(data) == "table" and data.track or nil
        if type(data) == "table" and type(data.lines) == "table"
          and lyrics_lib.trackMatches({ title = title, artist = artist,
              durationSec = durationSec }, type(track) == "table" and track or {}) then
          local lrc = lyrics_lib.wordRowsToLrc(data.lines)
          if lrc ~= "" and acceptAndCache("lrcmux", lrc, "") then return end
        end
      end
      nextFn(stash)
    end)
  end

  -- Online provider. Same contract as fetchNetEase: a miss calls nextFn with
  -- the best plain text seen so far (its own, or the one it was handed).
  local function fetchLrclib(nextFn, stash)
  httpGet(getUrl, function(resp)
    if gen ~= fetchGeneration then return end
    local okData = nil
    if resp.ok and resp.status == 200 and type(resp.body) == "string" then
      local data = decode(resp.body)
      if type(data) == "table" and (trim(data.syncedLyrics or "") ~= "" or trim(data.plainLyrics or "") ~= "") then
        okData = { synced = trim(data.syncedLyrics or ""), plain = trim(data.plainLyrics or "") }
      end
    end

    if okData then
      local synced = trim(okData.synced or "")
      local plain = trim(okData.plain or "")
      if synced ~= "" then
        -- synced LRCLIB hit: done
        if not acceptAndCache("LRCLIB", synced, plain) then
          nextFn(stash)
        end
      elseif plain ~= "" then
        -- LRCLIB has only untimed text: hunt for a synced copy on NetEase
        -- first; the plain text is the fallback if NetEase has nothing.
        nextFn(stash or { provider = "LRCLIB", synced = "", plain = plain })
      else
        nextFn(stash)
      end
      return
    end

    -- Transport failure (DNS / timeout / connection), not an HTTP miss:
    -- curl -f exits 22 for 4xx/5xx; anything else means the request never
    -- completed. music.163.com is a different host, so try the NetEase
    -- fallback before giving up.
    if not resp.ok and resp.exit ~= 22 then
      nextFn(stash, true)
      return
    end

    -- search fallback
    local searchUrl = "https://lrclib.net/api/search?track_name=" .. noctalia.string.urlEncode(title)
      .. "&artist_name=" .. noctalia.string.urlEncode(artist)
    httpGet(searchUrl, function(resp2)
      if gen ~= fetchGeneration then return end
      if resp2.ok and resp2.status == 200 and type(resp2.body) == "string" then
        local list = decode(resp2.body)
        if type(list) == "table" and #list > 0 then
          -- Score every candidate; keep the top-scoring ones. If exactly one
          -- wins, accept it directly. If several tie, surface them in the
          -- snapshot so the panel can offer a "choose lyrics" selector.
          -- Only candidates that ARE this recording get in: title equal,
          -- duration within 5 s, artist matching. Without this filter a
          -- same-title live/remix version won a score-0 tie and its timings
          -- desynced the whole track (the other lyric plugins reject those).
          local matched = {}
          for _, cand in ipairs(list) do
            if lyrics_lib.trackMatches(
              { title = title, artist = artist, durationSec = durationSec },
              { title = cand.trackName, artist = cand.artistName,
                duration = cand.duration }) then
              matched[#matched + 1] = cand
            end
          end
          local best, bestScore = nil, -1
          local ties = {}
          for _, cand in ipairs(matched) do
            local score = 0
            if trim(cand.artistName or "") == artist then score = score + 2 end
            if trim(cand.trackName or "") == title then score = score + 2 end
            if trim(cand.syncedLyrics or "") ~= "" then score = score + 1 end
            if score > bestScore then best, bestScore, ties = cand, score, { cand }
            elseif score == bestScore then ties[#ties + 1] = cand end
          end
          if best then
            if #ties == 1 or bestScore == 0 then
              -- Single winner, or NO candidate matched artist/title (score 0):
              -- accept the single best directly. A score-0 tie would otherwise
              -- dump the whole search list into the selector and blow the
              -- panel's CPU budget rendering hundreds of buttons.
              local synced = trim(best.syncedLyrics or "")
              local plain = trim(best.plainLyrics or "")
              if synced ~= "" then
                if not acceptAndCache("LRCLIB", synced, plain) then
                  nextFn(stash or (plain ~= "" and
                    { provider = "LRCLIB", synced = "", plain = plain } or nil))
                end
              elseif plain ~= "" then
                nextFn(stash or { provider = "LRCLIB", synced = "", plain = plain })
              else
                nextFn(stash)
              end
            else
              -- Multiple top candidates: offer a manual choice. Cap the list
              -- at 8 so the selector stays cheap to render.
              local cands = {}
              local cap = math.min(#ties, 8)
              for i = 1, cap do
                local c = ties[i]
                cands[#cands + 1] = {
                  title = c.trackName or "",
                  artist = c.artistName or "",
                  album = c.albumName or "",
                  duration = c.duration or 0,
                  synced = trim(c.syncedLyrics or ""),
                  plain = trim(c.plainLyrics or ""),
                }
              end
              snapshot.lyricsCandidates = cands
              snapshot.lyricsStatus = "choose"
              snapshot.lyricsProvider = "LRCLIB"
              publish()
            end
            return
          end
        end
      end
      -- this source had no usable hit (or its own transport failed)
      nextFn(stash)
    end)
  end)
  end -- fetchLrclib

  -- Remote stage: the two online providers, in the configured order. The
  -- first one's miss hands its plain-text stash to the second, which settles
  -- the track: a stash wins, otherwise empty or unreachable.
  local function finalSettle(stash, isError)
    if stash then
      if not acceptAndCache(stash.provider, stash.synced, stash.plain) then
        finishEmpty()
      end
    elseif providerServed then
      -- A provider DID return lyric text, but no candidate survived parsing
      -- or matching. Saying "network error" here is a lie that sent users
      -- chasing their connection (issue #1692).
      finishError(noctalia.tr("service.lyrics-unusable"))
    elseif isError and cleanMisses == 0 then
      -- "unreachable" only when EVERY provider failed at the transport level.
      -- One slow provider (lrcmux times out at 4 s) among honest misses must
      -- report the truthful "No lyrics found" (VM test 2026-11-25).
      finishError(noctalia.tr("service.lyrics-unreachable"))
    else
      finishEmpty()
    end
  end
  local stages = { lrclib = fetchLrclib, netease = fetchNetEase, lrcmux = fetchLrcmux }
  local order = lyrics_lib.sourceOrder(noctalia.getConfig("source_order"))
  local stageIdx = 0
  local netErrors = 0
  local cleanMisses = 0
  -- set as soon as ANY provider hands back lyric text (even if it is later
  -- rejected), so the final message can tell "nothing came back" from
  -- "something came back and was unusable".
  local providerServed = false
  local function runStage(stash, isError)
    if gen ~= fetchGeneration then return end
    if isError then
      netErrors = netErrors + 1
    elseif stageIdx > 0 then
      cleanMisses = cleanMisses + 1
    end
    -- Fast-fail: two transport failures on an empty stash mean the network is
    -- down; stop chaining (one dead host alone must not abort: the next
    -- provider may answer).
    if netErrors >= 2 and stash == nil and snapshot.lyricsStatus == "loading" then
      finishError(noctalia.tr(providerServed and "service.lyrics-unusable"
        or "service.lyrics-unreachable"))
      return
    end
    stageIdx = stageIdx + 1
    local fn = stages[order[stageIdx]]
    if fn then
      fn(runStage, stash)
    else
      finalSettle(stash, isError)
    end
  end
  -- Offline: local sources (sidecar/catalog/embedded/cache) have already run
  -- above — what remains is the network, which shell offline_mode forbids.
  if offlineMode() then
    finishOffline()
  else
    runStage(nil, false)
  end
end

local function invalidateLyrics()
  fetchGeneration = fetchGeneration + 1
  snapshot.lyrics = {}
  snapshot.lyricsStatus = "idle"
  snapshot.lyricsProvider = ""
  snapshot.synced = false
  snapshot.lyricsError = ""
  -- variant picker state is per-track: drop the list and the active marker.
  snapshot.lyricsCandidates = {}
  snapshot.lyricsCandidatesKey = ""
  snapshot.lyricsVariantIndex = 0
end

-- ===================== lyric variant picker (on the fly) =====================

-- Candidate list for the "lyrics variants" selector, kept in the snapshot so
-- the user can re-open the list and switch again WITHOUT re-running the fetch
-- chain. The currently playing lyrics are never touched by opening the list;
-- lyricsVariantIndex (0 = the automatic chain, N = picked candidate) marks the
-- active row so the panel can highlight it.
function publishVariantList(cands)
  snapshot.lyricsCandidates = cands
  -- Stamp the list with the track it belongs to: a late answer must never
  -- install candidates over a DIFFERENT track (clicking a stale row cached
  -- foreign words under the new track's key - the audits' cache poisoning).
  snapshot.lyricsCandidatesKey = snapshotKey()
  snapshot.lyricsStatus = "choose"
  publish()
end

-- Build the selector list on demand: the automatic chain picks ONE source
-- (local / embedded / cache / LRCLIB exact / NetEase) and stops, so the full
-- LRCLIB search result is fetched only when the user opens the picker. The
-- "Default" row (restore automatic chain) is rendered by the panel from
-- lyricsProvider; here we only deliver real alternatives.
local variantPickGeneration = 0

function openLyricChoices()
  -- Need an actual track to search for.
  local artist, title = snapshot.artist, snapshot.title
  if trim(title) == "" then return end

  local pickGen = variantPickGeneration + 1
  variantPickGeneration = pickGen
  local openKey = snapshotKey()

  local searchUrl = "https://lrclib.net/api/search?track_name=" .. noctalia.string.urlEncode(title)
    .. "&artist_name=" .. noctalia.string.urlEncode(artist)
  noctalia.runAsync({ "curl", "-sSf", "-m", "8", "--connect-timeout", "5", "-4", "-H", "User-Agent: " .. LRCLIB_UA, searchUrl },
    function(result)
      if pickGen ~= variantPickGeneration then return end
      -- the track changed while the search was in flight: drop the stale list
      if snapshotKey() ~= openKey then return end
      local cands = {}
      if result.exitCode == 0 and type(result.stdout) == "string" then
        local list = decode(result.stdout)
        if type(list) == "table" then
          local seen = {}
          for _, c in ipairs(list) do
            local synced = trim(c.syncedLyrics or "")
            local plain = trim(c.plainLyrics or "")
            if synced ~= "" or plain ~= "" then
              -- dedupe identical texts (same lyrics re-listed per album)
              local sig = (synced ~= "") and synced or ("P:" .. plain)
              if not seen[sig] then
                seen[sig] = true
                cands[#cands + 1] = {
                  title = c.trackName or "", artist = c.artistName or "",
                  album = c.albumName or "", duration = c.duration or 0,
                  synced = synced, plain = plain,
                  -- First lyric lines, so the picker is not a list of names:
                  -- two candidates of the same song look identical otherwise.
                  preview = lyrics_lib.previewLines(synced ~= "" and synced or plain, 2),
                  wordTimed = synced:find("<%d+:%d%d") ~= nil,
                }
              end
            end
          end
        end
      end
      -- Cap the list so the selector stays cheap to render.
      while #cands > 8 do cands[#cands] = nil end
      publishVariantList(cands)
    end)
end

-- Apply a picked variant WITHOUT clearing the list, so the user can switch
-- again immediately. Index 0 = "Default" row: re-run the automatic chain
-- (same as the reload button). NOTE: acceptAndCache is a closure inside
-- loadLyricsForTrack and is NOT visible here — use file-level acceptLyrics
-- + cacheLyrics with the current track key instead.
function applyLyricVariant(idx)
  if idx == 0 then
    -- "Default": re-run the automatic chain for this track.
    local key = snapshotKey()
    snapshot.lyricsVariantIndex = 0
    loadLyricsForTrack(snapshot.artist, snapshot.title, snapshot.album, snapshot.lengthSec, key,
      (embeddedCacheKey == key) and embeddedCache or "")
    return
  end
  -- The list is valid only for the track it was fetched for.
  if (snapshot.lyricsCandidatesKey or "") ~= snapshotKey() then return end
  local cand = (snapshot.lyricsCandidates or {})[idx]
  if not cand then return end
  local synced, plain = trim(cand.synced or ""), trim(cand.plain or "")
  if synced == "" and plain == "" then return end -- nothing to apply
  -- Same key format as refreshPlayer (lengthUs integer), so the 150 ms poll
  -- keeps treating this track as UNCHANGED and does not restart the chain.
  local key = snapshotKey()
  local body, extra = synced, plain
  if synced == "" then body, extra = plain, "" end
  if acceptLyrics("LRCLIB", body, extra, key) then
    snapshot.lyricsVariantIndex = idx
    cacheLyrics(snapshot.artist, snapshot.title, body, extra)
  end
  -- keep snapshot.lyricsCandidates intact: the picker can be re-opened and
  -- the user can switch to another variant at any time.
end

-- ============================= MPRIS via busctl =============================

local GET_ACTIVE = { "busctl", "--user", "--json=short", "call", "dev.noctalia.Mpris",
  "/dev/noctalia/Mpris", "dev.noctalia.Mpris", "GetActivePlayer" }

-- All players (aa{sv}): used to fall back to the next allowed player when the
-- active one is filtered out by the allowlist/blocklist.
local GET_PLAYERS = { "busctl", "--user", "--json=short", "call", "dev.noctalia.Mpris",
  "/dev/noctalia/Mpris", "dev.noctalia.Mpris", "GetPlayers" }

-- Some MPRIS players expose lyrics via xesam:asText in their own Metadata;
-- the Noctalia aggregator does not forward that field, so ask the player bus
-- directly (argv-only busctl, once per track change). The reply is a
-- Properties.Get variant: {type="v", data=[{type="a{sv}", data={...}}]}.
local function fetchEmbeddedLyrics(busName, cb)
  if busName == "" then cb("", "") return end
  local argv = { "busctl", "--user", "--json=short", "call", busName,
    "/org/mpris/MediaPlayer2", "org.freedesktop.DBus.Properties", "Get", "ss",
    "org.mpris.MediaPlayer2.Player", "Metadata" }
  noctalia.runAsync(argv, function(r)
    if r.exitCode ~= 0 then cb("", "") return end
    local payload = decode(r.stdout or "")
    local outer = payload and payload.data
    if type(outer) ~= "table" then cb("", "") return end
    local inner = outer[1]
    local fields = (type(inner) == "table" and type(inner.data) == "table") and inner.data or nil
    if type(fields) ~= "table" then cb("", "") return end
    local v = fields["xesam:asText"]
    local lyrics = ""
    if type(v) == "table" and v.type == "s" then lyrics = tostring(v.data or "") end
    local u = fields["xesam:url"]
    local url = ""
    if type(u) == "table" and u.type == "s" then url = tostring(u.data or "") end
    cb(lyrics, url)
  end)
end

local function parseBusctlVariant(v)
  if type(v) ~= "table" or v.type == nil then return nil end
  local t, d = v.type, v.data
  if t == "s" then return d end
  if t == "b" then return d == true end
  if t == "x" or t == "d" or t == "i" or t == "u" then return tonumber(d) end
  if t == "as" and type(d) == "table" then return table.concat(d, ", ") end
  return d
end

local function clearPlayer()
  if snapshot.hasPlayer or snapshot.title ~= "" then
    snapshot.hasPlayer = false
    snapshot.title, snapshot.artist, snapshot.album, snapshot.artUrl = "", "", "", ""
    snapshot.trackUrl = ""
    snapshot.playing = false
    invalidateLyrics()
    publish()
  end
end

local refreshInFlight = false
local refreshStartedMs = 0

-- ── artwork resolution ─────────────────────────────────────────────────────
-- MPRIS art_url is either a local path (file:// URI, e.g. mpv/zen) or an HTTP(S)
-- URL (Spotify, Apple Music, web players -> i.scdn.co, etc). ui.image only
-- renders LOCAL files, so a remote URL must be downloaded first. Without this
-- the host logged:
--   [ui-tree] ui tree: image failed to load '<pluginDir>/https://i.scdn.co/...'
-- and the panel showed an empty cover box (issue #705).
local ART_DIR = "/art"
local artCache = {} -- remote url -> local path (per-session memo, avoids re-download)
local artInflight = {} -- url -> true: in-flight download dedup (one per URL)
local artFailed = {} -- url -> fail time: negative cache (no retry storm)
local ART_RETRY_MS = 60000

local function isRemoteArt(url)
  return type(url) == "string" and (url:match("^https?://") ~= nil)
end

local function artDir()
  local dir = noctalia.pluginDataDir()
  if not dir then return nil end
  return dir .. ART_DIR
end

local function artDestFor(url, ext)
  local dir = artDir()
  if not dir then return nil end
  -- Stable per-URL name (djb2, hex): the old alternating cover-0/cover-1 slots
  -- let a third concurrent download overwrite an unfinished one (burst
  -- prev/next) and artCache then mapped a URL to a foreign picture.
  local h = 5381
  for i = 1, #url do h = (h * 33 + url:byte(i)) % 4294967296 end
  return dir .. "/art-" .. string.format("%08x", h) .. ext
end

-- Art aspect (w/h), parsed once per file: ui.image sizes itself from the
-- container width and derives the height from the SOURCE aspect, so a square
-- panel needs the number to fill the frame for non-square covers.
local artAspectCache = {}
local function aspectFor(path)
  if not path or path == "" then return 1 end
  local hit = artAspectCache[path]
  if hit then return hit end
  local ok, asp = pcall(lyrics_lib.imageAspect, path)
  asp = (ok and type(asp) == "number" and asp > 0.05 and asp < 20) and asp or 1
  artAspectCache[path] = asp
  return asp
end

-- Publish a snapshot carrying a concrete local path (or "" while unresolved).
local function publishArt(path)
  snapshot.artUrl = path or ""
  snapshot.artAspect = aspectFor(snapshot.artUrl)
  publish()
end

-- Resolve an MPRIS art_url to a filesystem path ui.image can render.
-- syncFn(path) is called immediately with the known-local value (or "" for a
-- remote URL still being fetched) so the caller keeps its normal control flow.
local function resolveArt(url, key, syncFn)
  if type(url) ~= "string" or url == "" then
    syncFn("")
    return
  end
  -- file:// URI or a bare local path -> already renderable
  if not isRemoteArt(url) then
    -- Percent-decode the path (file:///a%20b.png must resolve to "a b.png";
    -- a bare gsub keeps the escapes and the cover silently disappears).
    syncFn(lyrics_lib.fileUriToPath(url) or (url:gsub("^file://", "")))
    return
  end
  -- remote: serve a memoized copy when we already downloaded this exact URL
  local memo = artCache[url]
  if memo and noctalia.fileExists(memo) then
    syncFn(memo)
    return
  end
  if artInflight[url] then
    -- already downloading this exact URL: do not start a second copy
    syncFn("")
    return
  end
  local dir = artDir()
  if not dir then
    syncFn("")
    return
  end

  -- hand the UI the cached path instantly, then refresh after the download
  syncFn("")

  -- Negative cache: a URL that just failed is not retried for 60 s (the old
  -- loop restarted the download on EVERY 150 ms tick after a failure).
  if artFailed[url] and (nowMs() - artFailed[url]) < ART_RETRY_MS then
    return
  end

  local ext = url:match("%.png") and ".png" or url:match("%.webp") and ".webp"
    or url:match("%.jpe?g") and ".jpg" or ".jpg"
  local destination = artDestFor(url, ext)
  if not destination then return end

  artInflight[url] = true
  noctalia.mkdirAll(dir)
  noctalia.download(url, destination, function(ok)
    artInflight[url] = nil
    if not ok or not noctalia.fileExists(destination) then
      artFailed[url] = nowMs()
      return
    end
    artCache[url] = destination
    -- same track still playing? then show the art we just fetched
    if currentTrackKey == key then publishArt(destination) end
  end)
end

-- Apply a single player's fields to the snapshot and (on track change) load
-- lyrics. Shared by the active-player path and the allowlist fallback.
-- Declared BEFORE refreshPlayer so it is a visible upvalue there.
-- Normalize a raw GetActivePlayer field table (variant-encoded) into the
-- plain contract applyPlayer consumes. Separate so the sync path can hand
-- lyrics_lib.parseMediaPlayerResponse output over DIRECTLY: the old fake
-- D-Bus shim re-encoded plain fields into variants and applyPlayer decoded
-- them again (the double parse both audits flagged).
local function normalizeBusctlFields(f)
  f = f or {}
  local title = parseBusctlVariant(f.title) or ""
  local artist = parseBusctlVariant(f.artists) or ""
  -- yt-music puts artist into title when xesam:artist is empty
  local ft, fa = lyrics_lib.splitTitleArtist(title, artist)

  -- Transport caps: unknown = enabled (MPRIS caps are optional; the command
  -- path refreshes them after the call). Strict "== true" disabled both
  -- buttons whenever the host omitted the fields (owner report).
  local function cap(v)
    if v == nil then return true end
    return v == true
  end

  return {
    title = ft,
    artist = fa,
    album = parseBusctlVariant(f.album) or "",
    artUrl = parseBusctlVariant(f.art_url) or "",
    trackUrl = parseBusctlVariant(f.track_url) or parseBusctlVariant(f.url) or parseBusctlVariant(f.xesam_url) or "",
    playing = (parseBusctlVariant(f.playback_status) == "Playing"),
    lengthUs = tonumber(parseBusctlVariant(f.length_us)) or 0,
    posUs = tonumber(parseBusctlVariant(f.position_us)) or 0,
    identity = parseBusctlVariant(f.identity) or parseBusctlVariant(f.bus_name) or "",
    busName = parseBusctlVariant(f.bus_name) or "",
    canSeek = cap(parseBusctlVariant(f.can_seek)),
    canGoNext = cap(parseBusctlVariant(f.can_go_next)),
    canGoPrev = cap(parseBusctlVariant(f.can_go_previous)),
    shuffle = parseBusctlVariant(f.shuffle) == true,
    loopStatus = parseBusctlVariant(f.loop_status) or "None",
  }
end

-- Plain-fields contract: title/artist split, seconds-based units accepted.
local function applyPlayer(n)
    -- yt-music folds "Artist - Title" into xesam:title with an empty artist.
    -- Split CENTRALLY so the mediaPlayer() path — which hands plain fields over
    -- directly, bypassing normalizeBusctlFields — gets the same treatment
    -- (VM test 2026-11-25: the panel showed the folded pair unsplit).
    local title, artist = lyrics_lib.splitTitleArtist(n.title or "", n.artist or "")
    local album = n.album or ""
    local rawArtUrl = n.artUrl or ""
    local playing = n.playing == true
    local lengthUs = n.lengthUs or math.floor((n.lengthSec or 0) * 1e6 + 0.5)
    local posUs = n.posUs or math.floor((n.posSec or 0) * 1e6 + 0.5)
    local ident = n.identity or ""
    local busName = n.busName or ""
    local canSeek = n.canSeek ~= false
    local canNext = n.canGoNext ~= false
    local canPrev = n.canGoPrev ~= false
    local shuffle = n.shuffle == true
    local loopStatus = n.loopStatus or "None"

    local key = lyrics_lib.trackKey(ident, title, artist, lengthUs)
    local trackChanged = (not snapshot.hasPlayer) or (currentTrackKey ~= key)
    -- Collapse MPRIS metadata drift (e.g. "Big Dawgs" -> "Big Dawgs (feat. Kalmi)",
    -- artist "" -> "X", length 0 -> 190s) onto the same track: no reload.
    if trackChanged and snapshot.hasPlayer then
      local oldClaim = { title = snapshot.title, artist = snapshot.artist, durationSec = snapshot.lengthSec }
      local newClaim = { title = title, artist = artist, durationSec = lengthUs / 1e6 }
      if lyrics_lib.sameClaim(oldClaim, newClaim) then trackChanged = false end
    end

    -- art may be a remote URL: resolve to a local file (async) before rendering
    resolveArt(rawArtUrl, key, function(path)
      snapshot.artUrl = path
      snapshot.artAspect = aspectFor(path)
    end)

    snapshot.hasPlayer = true
    snapshot.playerName = ident
    snapshot.title = title
    snapshot.artist = artist
    snapshot.album = album
    snapshot.trackUrl = n.trackUrl or n.track_url or ""
    snapshot.playing = playing
    snapshot.canSeek = canSeek
    snapshot.canGoNext = canNext
    snapshot.canGoPrev = canPrev
    snapshot.shuffle = shuffle
    snapshot.loopStatus = loopStatus
    snapshot.lengthSec = lengthUs / 1e6
    snapshot.posSec = posUs / 1e6
    snapshot.posAtMs = nowMs()

    if trackChanged then
      -- claim the key up front: the embedded-metadata fetch below is async,
      -- and without the claim the next 150 ms poll would see a "new" track
      -- and restart the whole load forever.
      currentTrackKey = key
      invalidateLyrics()
      snapshot.lyricsStatus = "loading"
      publish()
      -- Watchdog #1494 insurance for the fetchEmbeddedLyrics callback: if it
      -- dies (host CPU budget / guard drop) loadLyricsForTrack is never reached.
      armLoadWatchdog(fetchGeneration)
      fetchEmbeddedLyrics(busName, function(raw, url)
        -- A stale callback from a PREVIOUS track must not re-claim its old
        -- key (rapid prev/next: this closure captured the old track's key and
        -- regressed currentTrackKey, gluing the panel to the walked-past
        -- track). The key is current only if nothing newer claimed it.
        if currentTrackKey ~= key then return end
        embeddedCache = raw or ""
        embeddedCacheKey = key
        loadLyricsForTrack(artist, title, album, snapshot.lengthSec, key, raw or "", url or "")
      end)
    else
      -- Metadata drift collapsed onto the same track. DO NOT re-claim
      -- currentTrackKey here: the in-flight fetch callback and the watchdog
      -- both compare against the CLAIMED key, and re-claiming orphans them -
      -- the callback drops, loadLyricsForTrack never runs and "loading" hangs
      -- forever (deepseek probe_drift reproduced this). The drifted fields
      -- were already updated above; the claim stays with the load that owns it.
      publishIfChanged()
    end
end

local function refreshPlayer()
  -- Sync path: noctalia.mediaPlayer() (plugin_api 51) — no busctl, no callback.
  do
    local ok, resp = pcall(function() return noctalia.mediaPlayer() end)
    if ok then
      local n = lyrics_lib.parseMediaPlayerResponse(resp)
      if n and (n.identity ~= "" or n.busName ~= "" or n.title ~= "") then
        -- parseMediaPlayerResponse output IS the plain contract - pass it
        -- through untouched (the fake-D-Bus shim that re-encoded these fields
        -- into variants just to decode them again is gone).
        applyPlayer(n)
        return
      end
    end
  end
  -- The in-flight guard must SELF-HEAL... when the async callback is lost —
  -- host spawn saturation during a burst of track flips — a plain boolean
  -- stayed set forever, the poll died and the snapshot froze on one track
  -- while the interpolated clock kept running (owner: "the plugin hung on a track,
  -- the time ran away"). A refresh stuck longer than 5 s is presumed dead and
  -- the poll re-arms.
  if refreshInFlight and (nowMs() - refreshStartedMs) < 5000 then return end
  refreshInFlight = true
  refreshStartedMs = nowMs()
  noctalia.runAsync(GET_ACTIVE, function(result)
    refreshInFlight = false
    if result.exitCode ~= 0 or trim(result.stdout or "") == "" then
      clearPlayer()
      return
    end

    -- busctl --json=short wraps the reply: { type = "ba{sv}", data = [ found, fields ] }
    local payload = decode(result.stdout)
    local body = payload and payload.data
    if type(body) ~= "table" or type(body[1]) ~= "boolean" then return end
    if not body[1] or type(body[2]) ~= "table" then
      clearPlayer()
      return
    end

    local f = body[2]
    -- ONLY the player identity is needed here (allowlist decision); every
    -- other field is parsed inside applyPlayer(f) - parsing them here too was
    -- a duplicated 10-line block that drifted apart (incl. a second
    -- splitTitleArtist).
    local ident = parseBusctlVariant(f.identity) or parseBusctlVariant(f.bus_name) or ""
    local busName = parseBusctlVariant(f.bus_name) or ""

    -- Player allowlist/blocklist: if the active player is filtered out, fall
    -- back to the first allowed player from the full list (e.g. Yandex is
    -- blocked but zen is running). If none is allowed, show the empty state.
    if not playerAllowed(ident, busName) then
      noctalia.runAsync(GET_PLAYERS, function(res)
        if res.exitCode ~= 0 then clearPlayer() return end
        local pl = decode(res.stdout or "")
        -- GetPlayers returns aa{sv} wrapped as data = [ [player1, player2, ...] ]
        local list = pl and pl.data and pl.data[1]
        if type(list) ~= "table" then clearPlayer() return end
        for _, p in ipairs(list) do
          local pIdent = parseBusctlVariant(p.identity) or parseBusctlVariant(p.bus_name) or ""
          local pBus = parseBusctlVariant(p.bus_name) or ""
          if playerAllowed(pIdent, pBus) then
            applyPlayer(normalizeBusctlFields(p))
            return
          end
        end
        clearPlayer()
      end)
      return
    end

    applyPlayer(normalizeBusctlFields(f))
  end)
end

-- ============================= command channel =============================

local function busctlCall(method, argType, argValue)
  local argv = { "busctl", "--user", "call", "dev.noctalia.Mpris", "/dev/noctalia/Mpris",
    "dev.noctalia.Mpris", method }
  -- busctl requires the D-Bus signature for typed arguments ("Too few
  -- parameters for signature" otherwise); methods without args need none.
  if argType then
    argv[#argv + 1] = argType
    argv[#argv + 1] = tostring(argValue)
  end
  noctalia.runAsync(argv)
end

-- Track navigation is a thin wrapper over the busctl command: the return value
-- is a boolean the player reports (true = handled). MPRIS spec: Next()/Previous()
-- are optional; some players (e.g. Spotify) reject them, so we update the
-- snapshot's can_go_next/can_go_prev AFTER the call rather than trusting the
-- initial metadata. This keeps the transport buttons honest across players and
-- systems. (PlayPauseActive is nearly universal and rarely rejected; we refresh
-- state afterward anyway.)
local function navigate(direction)
  local method = (direction == "prev") and "PreviousActive" or "NextActive"
  busctlCall(method)
  -- after a navigation the player's caps may have changed (e.g. reached the
  -- start/end of a shuffled queue): refresh promptly so buttons re-enable.
  local gen = fetchGeneration
  after(500, function()
    if gen == fetchGeneration then refreshPlayer() end
  end)
end

noctalia.state.watch("panel_cmd", function(value)
  if type(value) ~= "table" or value.action == nil then return end
  local a = value.action
  if a == "toggle" then
    busctlCall("PlayPauseActive")
  elseif a == "next" then
    navigate("next")
  elseif a == "prev" then
    navigate("prev")
  elseif a == "shuffle" then
    busctlCall("SetShuffleActive", "b", tostring(not snapshot.shuffle))
  elseif a == "loop" then
    local order = { None = "Playlist", Playlist = "Track", Track = "None" }
    local nextLoop = order[snapshot.loopStatus] or "None"
    busctlCall("SetLoopStatusActive", "s", nextLoop)
  elseif a == "seekTo" then
    local sec = tonumber(value.sec)
    if sec then
      -- SetPositionActive is ABSOLUTE (like MPRIS SetPosition); SeekActive
      -- is RELATIVE (MPRIS Seek) and would jump by the timestamp, not to it.
      busctlCall("SetPositionActive", "x", math.floor(sec * 1e6 + 0.5))
    end
  end
  -- refresh promptly after a command
  local gen = fetchGeneration
  after(350, function()
    if gen == fetchGeneration then refreshPlayer() end
  end)
end)

noctalia.state.watch("panel_req", function(value)
  if type(value) ~= "table" then return end
  if value.action == "refresh" then
    refreshPlayer()
  elseif value.action == "reloadLyrics" then
    -- same track key format as refreshPlayer (lengthUs integer, not float)
    local key = snapshotKey()
    loadLyricsForTrack(snapshot.artist, snapshot.title, snapshot.album, snapshot.lengthSec, key,
      (embeddedCacheKey == key) and embeddedCache or "")
  elseif value.action == "openLyricChoices" then
    -- User opened the lyrics-variant picker: fetch LRCLIB search candidates
    -- on demand and publish the list without touching the playing lyrics.
    -- Offline: candidates come from the network only — there is nothing to search.
    if not offlineMode() then
      openLyricChoices()
    end
  elseif value.action == "adjustOffset" then
    -- per-track offset: delta ms (or reset to global). Rebuild timeline.
    local key = snapshotKey()
    if value.reset then
      setTrackOffset(key, nil)
    else
      local cur = getTrackOffset(key) or 0
      setTrackOffset(key, cur + (tonumber(value.delta) or 0))
    end
    onConfigChanged()
  elseif value.action == "chooseLyrics" then
    -- User picked a variant from the "choose lyrics" selector. index 0 =
    -- "Default" (restore the automatic chain); 1-based into
    -- snapshot.lyricsCandidates otherwise. The list is kept so the picker
    -- can be re-opened and the variant switched again at any time.
    applyLyricVariant(tonumber(value.index) or 0)
  elseif value.action == "exportLrc" then
    -- Save the current lyrics as a .lrc file: sidecar next to a local audio
    -- file, otherwise the configured folder / the plugin data dir. An
    -- existing .lrc is never overwritten (the owner's file wins).
    local lines = snapshot.lyrics or {}
    local body = lyrics_lib.serializeLrc(lines)
    local localDir = noctalia.getConfig("local_lyrics_dir")
    if type(localDir) == "string" and localDir ~= "" then localDir = noctalia.expandPath(localDir) end
    local path = lyrics_lib.exportLrcPath(snapshot.trackUrl, snapshot.artist, snapshot.title, noctalia.pluginDataDir(), localDir)
    if path and path ~= "" then
      local exists = false
      local okr, raw = pcall(function() return noctalia.readFile(path) end)
      if okr and type(raw) == "string" and raw ~= "" then exists = true end
      if not exists then
        local fe = nil
        local feok = pcall(function() fe = noctalia.fileExists(path) end)
        if feok and fe == true then exists = true end
      end
      -- "Show in folder" button: plugin_api 56 calls the handler by its global
      -- name (a closure in `options` is not callable across the host boundary).
      -- Old shells reject action options - the first call tries with buttons,
      -- the retry falls back to a plain toast (same pattern as 19e06b7).
      local opts = {
        actions = {
          { id = "reveal", label = noctalia.tr("export.show-in-folder") },
        },
        onAction = "onExportNotifyAction",
        context = path,
      }
      local function toast(trkey)
        local okn = pcall(function() noctalia.notify(noctalia.tr(trkey), path, opts) end)
        if not okn then
          pcall(function() noctalia.notify(noctalia.tr(trkey), path) end)
        end
      end
      if exists then
        toast("export.already-exists")
      else
        local wok = pcall(function() noctalia.writeFile(path, body) end)
        if wok then
          toast("export.success")
        else
          pcall(function() noctalia.notify(noctalia.tr("export.error"), path) end)
        end
      end
    end
  elseif value.action == "repaint" then
    -- The panel changed a local flag (hover). Publish NOT here, but on its own
    -- tick: state.set from a pointer callback must not rebuild the panel tree
    -- in the same dispatch.
    pendingRepaint = true
  end
end)

-- Handler for the "Show in folder" button of export notifications (plugin_api 56
-- calls it by global name, so the name survives a hot reload).
function onExportNotifyAction(id, ctx)
  if id == "reveal" and type(ctx) == "string" and ctx ~= "" then
    local fn = noctalia.revealPath
    if type(fn) ~= "function" then fn = noctalia.openPath end
    if type(fn) == "function" then pcall(fn, ctx) end
  end
end

-- ============================= lifecycle =============================

function onConfigChanged()
  -- Settings changed (e.g. offset_ms): rebuild the timeline through ONE chain.
  -- The old version fired refreshPlayer AND a direct load in parallel - two
  -- chains raced and both wrote the cache.
  local artist, title = snapshot.artist, snapshot.title
  invalidateLyrics()
  if title ~= "" then
    local key = lyrics_lib.trackKey(snapshot.playerName, title, artist, snapshot.lengthSec * 1e6)
    loadLyricsForTrack(artist, title, snapshot.album, snapshot.lengthSec, key,
      (embeddedCacheKey == key) and embeddedCache or "")
  else
    refreshPlayer()
  end
end

function onEnable()
  overlayShown = false
  publish()
  updateOverlayVisibility()
  refreshPlayer()
end

local suspended = false

function onSuspend()
  suspended = true
  pcall(function() noctalia.setUpdateInterval(0) end)
end

function onResume()
  suspended = false
  pcall(function() noctalia.setUpdateInterval(POLL_MS) end)
  refreshPlayer()
  publish()
  -- Coming back from suspend the player may have moved on and a lookup may
  -- have died with the network. Re-run it once, after the link is up.
  local gen = fetchGeneration
  after(3000, function()
    if gen ~= fetchGeneration then return end
    if snapshot.lyricsStatus == "loading" or snapshot.lyricsStatus == "error" then
      local key = snapshotKey()
      loadLyricsForTrack(snapshot.artist, snapshot.title, snapshot.album,
        snapshot.lengthSec, key, (embeddedCacheKey == key) and embeddedCache or "")
    end
  end)
end

function update()
  if suspended then return end
  refreshPlayer()
  if pendingRepaint then
    pendingRepaint = false
    lastPubMs = nowMs()
    publish()
  end
end

noctalia.setUpdateInterval(POLL_MS)