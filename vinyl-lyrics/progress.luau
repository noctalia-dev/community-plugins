--!nonstrict

local track = require("./track.luau")
local width = 260
local height = 22
local step = 100

local function call(player, method, signature, values, callback)
    local args = {
        "/usr/bin/busctl", "--user", "--timeout=2s", "--", "call",
        player.busName, "/org/mpris/MediaPlayer2", "org.mpris.MediaPlayer2.Player", method, signature,
    }
    for _, value in ipairs(values) do table.insert(args, tostring(value)) end
    return noctalia.runAsync(args, callback)
end

local function updateSeek(cursor, player, key, position, now)
    local pending = cursor.seek
    if not pending then return end
    if key ~= pending.key then
        cursor.seek = nil
        return
    end
    local elapsed = now - pending.sentAt
    local tolerance = 350 + (player.status == "Playing" and elapsed or 0)
    if elapsed >= 80 and math.abs(position - pending.target) <= tolerance then
        cursor.seek = nil
        noctalia.log("Vinyl Lyrics: seek confirmed")
    elseif elapsed > 1500 then
        cursor.seek = nil
        noctalia.notifyError("Vinyl Lyrics", noctalia.tr("ui.seek_timeout"))
    end
end

local function commit(cursor, key, requested)
    local player = noctalia.mediaPlayer()
    if not key or track.key(player) ~= key then return end

    local duration = player.lengthMs or 0
    if duration <= 0 then return end
    local target = math.max(0, math.min(duration - 1, math.floor(requested)))
    if math.abs(target - (player.positionMs or 0)) < step then return end
    if cursor.seek and cursor.seek.key == key and cursor.seek.target == target then return end

    local pending = { key = key, target = target, sentAt = noctalia.nowMs() }
    cursor.seek = pending
    if not cursor.plainLyrics then cursor.manualTarget = nil end
    if cursor.wake then cursor.wake() end
    noctalia.log("Vinyl Lyrics: seek requested at " .. tostring(target) .. " ms")
    local function onResult(result)
        if (not result or result.exitCode ~= 0) and cursor.seek == pending then
            cursor.seek = nil
            noctalia.notifyError("Vinyl Lyrics", noctalia.tr("ui.seek_failed"))
        end
    end
    local id = player.trackId or ""
    local accepted
    if id:match("^/[%w_/]+$") and id ~= "/org/mpris/MediaPlayer2/TrackList/NoTrack" then
        accepted = call(player, "SetPosition", "ox", { id, target * 1000 }, onResult)
    else
        local safeTarget = math.min(target, math.max(0, duration - 250))
        accepted = call(player, "Seek", "x", { math.floor((safeTarget - (player.positionMs or 0)) * 1000) }, onResult)
    end
    if not accepted then onResult(nil) end
end

local function draw(position, length, player, cursor, now)
    local key = length > 0 and player and (player.busName or ""):match("^org%.mpris%.MediaPlayer2%.")
        and track.key(player) or nil
    local preview = cursor.seekPreview
    if preview and preview.key ~= key then
        cursor.seekPreview, preview = nil, nil
    end
    updateSeek(cursor, player, key, position, now)

    local displayed = preview and preview.target or (cursor.seek and cursor.seek.target or position)
    displayed = math.max(0, math.min(length, math.floor(displayed / step + 0.5) * step))
    local function onChange(value)
        local requested = tonumber(value)
        if key and requested and math.abs(requested - displayed) >= step / 2 then
            cursor.seekPreview = { key = key, target = requested }
        end
    end
    local function onDragEnd()
        local saved = cursor.seekPreview
        cursor.seekPreview = nil
        if key and saved and saved.key == key then
            commit(cursor, key, saved.target)
        end
    end

    return ui.slider({
        key = "seek-bar", width = width, flexGrow = 1, height = height, min = 0, max = math.max(1, length),
        step = step, value = displayed, enabled = key ~= nil, onChange = onChange, onDragEnd = onDragEnd,
    })
end

return { draw = draw, seek = commit }
