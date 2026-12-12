--!nonstrict

local function key(player)
    if not player or player.status == "Stopped" or not player.title or player.title == "" then return nil end
    return table.concat({
        player.busName or "", player.trackId or "", player.title, (player.artists or {})[1] or "",
    }, "\31")
end

local function currentLine(lines, position)
    local first, last = 1, #lines
    while first <= last do
        local middle = math.floor((first + last) / 2)
        if lines[middle].time <= position then first = middle + 1 else last = middle - 1 end
    end
    return last
end

local function ease(value)
    local t = math.max(0, math.min(1, value))
    return t * t * (3 - 2 * t)
end

local function glide(value)
    local t = math.max(0, math.min(1, value))
    return t * t * t * (10 + t * (-15 + 6 * t))
end

local capsule = {
    expandedWidth = 350,
    topMargin = 160,
    height = 64,
    expandMs = 300,
    collapseMs = 300,
    rowHeight = 23,
    playerMotionMs = 240,
}
local function setting(key, default, minimum, maximum)
    local value = tonumber(noctalia.getConfig(key)) or default
    return math.max(minimum, math.min(maximum, value))
end

local function refreshSettings()
    capsule.holdMs = math.floor(setting("announcement_seconds", 4.2, 1, 15) * 1000 + 0.5)
    capsule.lyricRows = math.floor(setting("lyric_rows", 8, 6, 12))
    capsule.scrollStep = math.floor(setting("scroll_step", 10, 1, 24))
    capsule.playerHeight = 416 + (capsule.lyricRows - 8) * capsule.rowHeight
end
refreshSettings()

local function announcementEnd(song)
    return song.announceAt + capsule.expandMs + (song.announceHoldMs or capsule.holdMs) + capsule.collapseMs
end

local function playerExpansion(state, now)
    if not state then return 0 end
    local progress = glide((now - state.changedAt) / capsule.playerMotionMs)
    local target = state.open and 1 or 0
    local from = state.from or state.fromOpacity or target
    return from + (target - from) * progress
end

local function announcementExpansion(song, now, from)
    if not song.announceAt then return 0 end
    local elapsed = now - song.announceAt
    if elapsed < capsule.expandMs then
        return from + (1 - from) * glide(elapsed / capsule.expandMs)
    end
    return 1 - glide((elapsed - capsule.expandMs - (song.announceHoldMs or capsule.holdMs)) / capsule.collapseMs)
end

return {
    key = key, currentLine = currentLine, ease = ease, capsule = capsule,
    refreshSettings = refreshSettings, announcementEnd = announcementEnd,
    playerExpansion = playerExpansion, announcementExpansion = announcementExpansion, glide = glide,
}
