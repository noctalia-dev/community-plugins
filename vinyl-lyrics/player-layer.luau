--!nonstrict

local track = require("./track.luau")
local playerUi = require("./player.luau")
local capsule = track.capsule
local clearDelayMs = 60
local song = noctalia.state.get("vinylTrack") or {}
local state = noctalia.state.get("vinylPlayer")
local function newCursor()
    return { wake = function() layer.setNeedsFrameTick(true) end }
end
local cursor = newCursor()
local lastContentDraw = 0
local body
local history = noctalia.state.get("vinylTrackHistory") or {}
local historyOpen = noctalia.state.get("vinylHistoryOpen") == true
local historyMotionMs = 300
local historyAddedAt
local closeHistory

local function historyAnimating(now)
    return state and state.open and historyOpen and historyAddedAt and now < historyAddedAt + historyMotionMs
end

local function render(now, refreshContent)
    local extent = track.playerExpansion(state, now)
    if refreshContent or not body then
        local motion = historyAddedAt and track.ease((now - historyAddedAt) / historyMotionMs) or 1
        body = playerUi.draw(song, noctalia.mediaPlayer(), cursor, now, historyOpen and history or nil, closeHistory, motion)
        lastContentDraw = now
    end
    layer.render(ui.column({
        flexGrow = 1, align = "end", justify = "start", clip = true,
    }, {
        ui.column({
            key = "player-slide", width = capsule.expandedWidth, height = capsule.playerHeight,
            translateX = (1 - extent) * capsule.expandedWidth,
        }, { body }),
    }))
end

closeHistory = function()
    historyOpen, historyAddedAt = false, nil
    noctalia.state.set("vinylHistoryOpen", false)
    render(noctalia.nowMs(), true)
    layer.setNeedsFrameTick(true)
end

function onFrameTick()
    local now = noctalia.nowMs()
    local duration = capsule.playerMotionMs
    local animating = state and now < state.changedAt + duration
    if not state or (not state.open and now >= state.changedAt + duration + clearDelayMs) then
        layer.setNeedsFrameTick(false)
        body = nil
        layer.render(ui.column({}, {}))
        noctalia.layer.hide("player-body")
        return
    end
    local lyricsMoving = not historyOpen and playerUi.isAnimating(cursor, now)
    if historyAnimating(now) then
        render(now, true)
    elseif animating then
        render(now, state.open and now - lastContentDraw >= 85)
    elseif lyricsMoving then
        if playerUi.isScrolling(cursor, now) or now - lastContentDraw >= 32 then render(now, true) end
    elseif state.open and not historyOpen and cursor.playingLyrics then
        if now - lastContentDraw >= 38 then render(now, true) end
    elseif state.open then
        render(now, true)
        layer.setNeedsFrameTick(not historyOpen and playerUi.isAnimating(cursor, now))
    else
        render(now, false)
    end
end

function update()
    local now = noctalia.nowMs()
    if not (state and state.open) or now < state.changedAt + capsule.playerMotionMs then return end
    if now - lastContentDraw >= 110 then
        render(now, true)
        if not historyOpen and (cursor.playingLyrics or playerUi.isAnimating(cursor, now)) then
            layer.setNeedsFrameTick(true)
        end
    end
end

function onIpc(event, direction)
    if event ~= "lyrics-scroll" or historyOpen or not (state and state.open) then return end
    local step = direction == "up" and -1 or direction == "down" and 1
    if not step then return end
    local now = noctalia.nowMs()
    if playerUi.scroll(cursor, step, now) then
        render(now, true)
        layer.setNeedsFrameTick(true)
    end
end

noctalia.state.watch("vinylTrack", function(value)
    local changedTrack = value.key ~= song.key
    local refreshContent = changedTrack or value.lyricsStatus ~= song.lyricsStatus or value.lyricOffset ~= song.lyricOffset
    if changedTrack then cursor = newCursor() end
    song = value
    if refreshContent and state and state.open and (changedTrack or not historyOpen) then render(noctalia.nowMs(), true) end
end)
noctalia.state.watch("vinylTrackHistory", function(value)
    local previous, latest = history[1], value[1]
    history = value
    if not (historyOpen and state and state.open) then return end
    local now = noctalia.nowMs()
    if latest and (not previous or previous.title ~= latest.title or previous.artist ~= latest.artist) then
        historyAddedAt = now
        layer.setNeedsFrameTick(true)
    end
    render(now, true)
end)
noctalia.state.watch("vinylHistoryToggle", function()
    if not (state and state.open) then return end
    if historyOpen then
        closeHistory()
    else
        historyOpen = true
        noctalia.state.set("vinylHistoryOpen", true)
        render(noctalia.nowMs(), true)
    end
end)
noctalia.state.watch("vinylPlayer", function(value)
    state = value
    if not state.open then historyAddedAt = nil end
    layer.setNeedsFrameTick(true)
end)
noctalia.state.watch("vinylAppearance", function()
    if state and state.open then render(noctalia.nowMs(), true) end
end)
function onConfigChanged()
    track.refreshSettings()
    cursor = newCursor()
    if state and state.open then render(noctalia.nowMs(), true) end
end

noctalia.setUpdateInterval(120)
if state and state.open then render(noctalia.nowMs(), true) end
layer.setNeedsFrameTick(true)
