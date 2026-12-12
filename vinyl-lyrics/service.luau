--!nonstrict

local lyrics = require("./lyrics.luau")
local track = require("./track.luau")
local capsule = track.capsule
local current
local previousTrack = noctalia.state.get("vinylTrack")
local candidateKey
local candidateSince
local missingSince
local lastAnnouncement = noctalia.state.get("vinylLastAnnouncement")
local artUrl
local downloadedArt
local downloadId = 0
local lastCoverAt
local timeout
local appearance
local dataDir = noctalia.pluginDataDir()
local offsetsPath = dataDir and (dataDir .. "/lyrics-offsets.json")
local historyPath = dataDir and (dataDir .. "/track-history.json")

local function readData(path)
    local raw = path and noctalia.readFile(path)
    if raw then
        local ok, stored = pcall(noctalia.json.decode, raw)
        if ok and type(stored) == "table" then return stored end
    end
    return {}
end

local function writeData(path, value)
    if not path then return true end
    local temporary = path .. ".tmp"
    return noctalia.writeFile(temporary, noctalia.json.encode(value)) and noctalia.renameFile(temporary, path)
end

local offsets = readData(offsetsPath)
local historyLimit = 6
local history = {}
local keptCovers = {}
local function historyCoverName(value)
    if type(value) ~= "string" then return nil end
    return value:match("^history%-cover%-%d+%-%d+%-128%.webp$")
        or value:match("^history%-cover%-%d+%-%d+%.webp$")
end
for _, entry in ipairs(readData(historyPath)) do
    if type(entry) == "table" and type(entry.title) == "string" and type(entry.artist) == "string" then
        local cover = historyCoverName(entry.cover)
        if cover and noctalia.fileExists(dataDir .. "/" .. cover) then
            keptCovers[cover] = true
        else
            cover = nil
        end
        history[#history + 1] = { title = entry.title, artist = entry.artist, cover = cover }
        if #history == historyLimit then break end
    end
end
if dataDir then
    for _, name in ipairs(noctalia.listDir(dataDir) or {}) do
        if historyCoverName(name) and not keptCovers[name] then noctalia.removeFile(dataDir .. "/" .. name) end
    end
end
noctalia.state.set("vinylTrackHistory", history)
local historySong, historyEntry
local coverSequence = 0
local pendingHistoryCovers = {}
local canThumbnail = dataDir and noctalia.commandExists("magick")

local function offsetKey(player)
    return table.concat({ player.title, table.concat(player.artists or {}, ", "), player.album or "" }, "\31")
end

local function configureLayer(id, width, height, belowHeader, clickThrough)
    -- Layer-shell dimensions are compositor pixels. Declarative UI also applies ui_scale.
    local scale = tonumber(noctalia.getSetting("accessibility.ui_scale")) or 1
    noctalia.layer.configure(id, {
        anchors = { "top", "right" },
        margins = {
            top = capsule.topMargin + (belowHeader and math.ceil(capsule.height * scale) or 0),
            right = 0,
        },
        width = math.ceil(width * scale), height = math.ceil(height * scale),
        clickThrough = clickThrough,
    })
end

local function configurePlayerLayers(open)
    configureLayer("disc", capsule.expandedWidth, capsule.height, false, not open)
    configureLayer("player-body", capsule.expandedWidth, capsule.playerHeight, true)
end

local function refreshAppearance()
    local outputs = noctalia.outputs()
    local output = outputs[1]
    for _, candidate in ipairs(outputs) do
        if candidate.focused then
            output = candidate
            break
        end
    end
    local signature = table.concat({
        output and noctalia.wallpaperPath(output.name) or "",
        noctalia.getColor("surface_container") or "",
        noctalia.getColor("on_surface") or "",
        noctalia.getColor("primary") or "",
        tostring(noctalia.getSetting("accessibility.ui_scale")),
    }, "\31")
    if signature == appearance then return end
    appearance = signature
    local playerState = noctalia.state.get("vinylPlayer")
    configurePlayerLayers(playerState and playerState.open)
    if playerState and playerState.open then
        noctalia.layer.show("disc")
        noctalia.layer.show("player-body")
    elseif current and current.announceAt and noctalia.nowMs() < track.announcementEnd(current)
        and (not playerState or current.announceAt > playerState.changedAt + capsule.playerMotionMs) then
        noctalia.layer.show("disc")
    end
    noctalia.state.set("vinylAppearance", signature)
end

local function publish()
    noctalia.state.set("vinylTrack", current and table.clone(current) or {})
end

local function displayName(value)
    return (value or ""):match("^%s*(.-)%s*$"):lower()
end

local function publishHistory()
    noctalia.state.set("vinylTrackHistory", history)
    if writeData(historyPath, history) then return true end
    noctalia.log("Vinyl Lyrics: could not save track history")
    return false
end

local function saveHistoryCover(song)
    if not canThumbnail or song ~= historySong or not song.cover then return end
    local entry = historyEntry
    if pendingHistoryCovers[entry] or (entry.cover and entry.cover:match("%-128%.webp$")) then return end
    pendingHistoryCovers[entry] = true
    coverSequence = coverSequence + 1
    local name = string.format("history-cover-%d-%d-128.webp", noctalia.nowMs(), coverSequence)
    local destination = dataDir .. "/" .. name
    local accepted = noctalia.runAsync({
        "magick", "-limit", "thread", "1", "-limit", "memory", "64MiB", "-limit", "time", "4",
        song.cover .. "[0]", "-auto-orient", "-thumbnail", "128x128^", "-gravity", "center",
        "-extent", "128x128", "-strip", "-define", "webp:lossless=true", destination,
    }, function(result)
        pendingHistoryCovers[entry] = nil
        if result and result.exitCode == 0 then
            for _, item in ipairs(history) do
                if item == entry then
                    local previousCover = entry.cover
                    entry.cover = name
                    if publishHistory() and previousCover then noctalia.removeFile(dataDir .. "/" .. previousCover) end
                    return
                end
            end
        end
        noctalia.removeFile(destination)
    end)
    if not accepted then pendingHistoryCovers[entry] = nil end
end

local function rememberTrack(song)
    local latest = history[1]
    historySong = song
    if latest and displayName(latest.title) == displayName(song.title)
        and displayName(latest.artist) == displayName(song.artist) then
        historyEntry = latest
    else
        historyEntry = { title = song.title, artist = song.artist }
        table.insert(history, 1, historyEntry)
        local expired = #history > historyLimit and table.remove(history)
        if publishHistory() and expired and expired.cover then noctalia.removeFile(dataDir .. "/" .. expired.cover) end
    end
    saveHistoryCover(song)
end

local function checkAnnouncement(player, key, now)
    if player.status ~= "Playing" then
        candidateKey, candidateSince = nil, nil
        return
    end
    if candidateKey ~= key then
        candidateKey, candidateSince = key, now
        return
    end
    if now - candidateSince < 420 then return end
    if not current.historyRecorded then
        rememberTrack(current)
        current.historyRecorded = true
    end

    local title = displayName(player.title)
    local artist = displayName((player.artists or {})[1])
    if lastAnnouncement and title == lastAnnouncement.title
        and (artist == "" or lastAnnouncement.artist == "" or artist == lastAnnouncement.artist
            or now - lastAnnouncement.at < 2800) then
        if artist ~= "" and artist ~= lastAnnouncement.artist then
            lastAnnouncement.artist = artist
            noctalia.state.set("vinylLastAnnouncement", table.clone(lastAnnouncement))
        end
        return
    end
    lastAnnouncement = { title = title, artist = artist, at = now }
    noctalia.state.set("vinylLastAnnouncement", table.clone(lastAnnouncement))
    local playerState = noctalia.state.get("vinylPlayer")
    if playerState and playerState.open then return end

    current.announceAt, current.announceHoldMs = now, capsule.holdMs
    publish()
    configureLayer("disc", capsule.expandedWidth, capsule.height, false, true)
    noctalia.layer.show("disc")
end

local function removeCover(path)
    if path then noctalia.removeFile(path) end
end

local function loadCover(player)
    local url = player.artUrl or ""
    if artUrl == url then return end
    local now = noctalia.nowMs()
    if current.cover and lastCoverAt and now - lastCoverAt < 900 then return end
    artUrl = url
    downloadId = downloadId + 1
    local request, song = downloadId, current

    local function presentCover(path, temporary)
        removeCover(downloadedArt)
        downloadedArt = temporary and path or nil
        lastCoverAt = noctalia.nowMs()
        song.cover = path
        saveHistoryCover(song)
        publish()
    end

    local path = url
    if url:sub(1, 7) == "file://" then
        path = noctalia.string.urlDecode(url:sub(8))
    end
    if path:sub(1, 1) == "/" and noctalia.fileExists(path) then
        presentCover(path, false)
    elseif url:match("^https?://") then
        local directory = noctalia.pluginDataDir()
        if not directory then return end
        local cleanUrl = url:match("^[^?#]+") or url
        local extension = cleanUrl:match("%.([%w]+)$")
        if extension ~= "png" and extension ~= "webp" and extension ~= "jpeg" then extension = "jpg" end
        local destination = directory .. "/cover-" .. tostring(noctalia.nowMs()) .. "-" .. request .. "." .. extension
        noctalia.download(url, destination, function(ok)
            if not ok or current ~= song or request ~= downloadId then
                removeCover(destination)
                return
            end
            presentCover(destination, true)
        end)
    elseif path:sub(1, 1) == "/" then
        -- Some players publish the file URL before writing the cover.
        artUrl = nil
    end
end

local function lyricsPaused()
    return noctalia.state.get("vinylHistoryOpen") == true
end

local function loadLyrics(player, song)
    local sources, duration = lyrics.sources(player)
    local fallback, fallbackMaskCount, plainFallback
    local function present(found, status)
        local lines = {}
        for _, line in ipairs(found) do
            if line.text:find("%S") then table.insert(lines, line) end
        end
        song.lines, song.lyricsStatus = lines, #lines > 0 and (status or "ready") or "missing"
        publish()
    end

    local function try(index)
        if lyricsPaused() then
            song.lyricsStatus = "deferred"
            publish()
            return
        end
        local source = sources[index]
        if not source then
            if fallback then
                present(fallback)
            else
                present(plainFallback or {}, "plain")
            end
            return
        end

        local complete = false
        local function receive(result)
            if complete or current ~= song then return end
            complete = true
            timeout = nil
            local body = result.ok and noctalia.json.decode(result.body) or nil
            local found, sourceDuration, plain = source.parse(body, duration)
            plainFallback = plain or plainFallback
            local differentVersion = duration > 0 and sourceDuration and math.abs(sourceDuration - duration) > 5
            if differentVersion or not lyrics.hasUsableLyrics(found, duration > 0 and duration or (sourceDuration or 0)) then
                try(index + 1)
                return
            end
            local maskCount = lyrics.maskedWordCount(found)
            if maskCount == 0 then
                present(found)
                return
            end
            if not fallbackMaskCount or maskCount < fallbackMaskCount then
                fallback, fallbackMaskCount = found, maskCount
            end
            try(index + 1)
        end
        timeout = { at = noctalia.nowMs() + 4500, receive = receive }
        if not noctalia.http({ url = source.url, headers = { ["User-Agent"] = "Noctalia Vinyl Lyrics/1.0" } }, receive) then
            receive({ ok = false })
        end
    end
    try(1)
end

function update()
    refreshAppearance()
    local player = noctalia.mediaPlayer()
    local key = track.key(player)
    local now = noctalia.nowMs()
    if not key then
        candidateKey, candidateSince = nil, nil
        missingSince = missingSince or now
        if current and now - missingSince >= 900 then
            current, artUrl, timeout = nil, nil, nil
            publish()
            removeCover(downloadedArt)
            downloadedArt = nil
        end
        return
    end
    missingSince = nil
    if not current or key ~= current.key then
        local announceAt = current and current.announceAt
        local announceHoldMs = current and current.announceHoldMs
        if not current and previousTrack and displayName(previousTrack.title) == displayName(player.title) then
            announceAt = previousTrack.announceAt
            announceHoldMs = previousTrack.announceHoldMs
        end
        previousTrack = nil
        current = {
            key = key, title = player.title, artist = table.concat(player.artists or {}, ", "),
            album = player.album or "", lyricsStatus = "loading", lines = {}, startedAt = now,
            offsetKey = offsetKey(player),
            announceAt = announceAt, announceHoldMs = announceHoldMs,
        }
        current.lyricOffset = tonumber(offsets[current.offsetKey]) or 0
        artUrl, timeout, lastCoverAt = nil, nil, nil
        removeCover(downloadedArt)
        downloadedArt = nil
        publish()
        loadLyrics(player, current)
    elseif current.lyricsStatus == "deferred" and not lyricsPaused() then
        current.lyricsStatus = "loading"
        publish()
        loadLyrics(player, current)
    elseif timeout and now >= timeout.at then
        timeout.receive({ ok = false })
    end
    loadCover(player)
    checkAnnouncement(player, key, now)
end

function onIpc(event)
    if event ~= "toggle-player" and event ~= "close-player" then return end
    local now = noctalia.nowMs()
    local state = noctalia.state.get("vinylPlayer")
    if event == "close-player" and not (state and state.open) then return end
    local open = not (state and state.open)
    local reversing = state and now < state.changedAt + capsule.playerMotionMs
    local from = track.playerExpansion(state, now)
    if open and from == 0 and current and current.announceAt
        and (not state or current.announceAt > state.changedAt + capsule.playerMotionMs) then
        from = track.announcementExpansion(current, now, 0)
    end
    local needsShow = open and not reversing
    noctalia.state.set("vinylPlayer", {
        open = open, from = from, changedAt = now + (needsShow and 32 or 0),
    })
    if needsShow then
        configurePlayerLayers(true)
        noctalia.layer.show("disc")
        noctalia.layer.show("player-body")
    end
end

function onConfigChanged()
    track.refreshSettings()
    appearance = nil
    refreshAppearance()
end

noctalia.state.watch("vinylLyricOffsetRequest", function(request)
    if not current or type(request) ~= "table" or request.key ~= current.key then return end
    local delta = request.delta
    if delta ~= 100 and delta ~= -100 and delta ~= 0 then return end
    current.lyricOffset = delta == 0 and 0 or math.max(-5000, math.min(5000, current.lyricOffset + delta))
    offsets[current.offsetKey] = current.lyricOffset ~= 0 and current.lyricOffset or nil
    publish()
    if not writeData(offsetsPath, offsets) then
        noctalia.notifyError("Vinyl Lyrics", noctalia.tr("ui.offset_save_failed"))
    end
end)

noctalia.state.watch("vinylRetryLyricsRequest", function(request)
    if not current or type(request) ~= "table" or request.key ~= current.key
        or current.lyricsStatus == "loading" then return end
    local player = noctalia.mediaPlayer()
    if track.key(player) ~= current.key then return end
    current.lyricsStatus = "loading"
    publish()
    loadLyrics(player, current)
end)

noctalia.setUpdateInterval(180)
update()
noctalia.log("Vinyl Lyrics service loaded")
