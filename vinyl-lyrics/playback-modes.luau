--!nonstrict

local interface = "org.mpris.MediaPlayer2.Player"
local object = "/org/mpris/MediaPlayer2"
local properties = { "LoopStatus", "Shuffle" }
local followingLoop = { None = "Playlist", Playlist = "Track", Track = "None" }
local current

local function get(entry, property)
    local mode = entry[property]
    if mode.pending then return end
    mode.pending = true
    local accepted = noctalia.runAsync({
        "/usr/bin/busctl", "--user", "--timeout=2s", "get-property", entry.bus, object, interface, property,
    }, function(result)
        mode.pending = false
        if not result or result.exitCode ~= 0 then return end
        local output = result.stdout or ""
        if property == "LoopStatus" then
            local value = output:match('^s%s+"(%a+)"')
            mode.value = followingLoop[value] and value or nil
        else
            local value = output:match("^b%s+(%a+)")
            if value == "true" or value == "false" then mode.value = value == "true" end
        end
    end)
    if not accepted then mode.pending = false end
end

local function read(player, now)
    local bus = player and player.busName
    if not bus or not bus:match("^org%.mpris%.MediaPlayer2%.") then return nil end
    if not current or current.bus ~= bus then
        current = { bus = bus, LoopStatus = {}, Shuffle = {}, refreshAt = 0 }
    end
    if now >= current.refreshAt then
        current.refreshAt = now + 2500
        for _, property in ipairs(properties) do get(current, property) end
    end
    return current
end

local function toggle(entry, property)
    local player = noctalia.mediaPlayer()
    if not player or not entry or player.busName ~= entry.bus then return end
    local mode = entry[property]
    if mode.pending or mode.value == nil then return end
    local loop = property == "LoopStatus"
    local value = loop and followingLoop[mode.value] or not mode.value
    mode.pending = true
    local accepted = noctalia.runAsync({
        "/usr/bin/busctl", "--user", "--timeout=2s", "set-property", entry.bus, object, interface,
        property, loop and "s" or "b", tostring(value),
    }, function(result)
        mode.pending = false
        if not result or result.exitCode ~= 0 then
            noctalia.notifyError("Vinyl Lyrics", noctalia.tr("ui.transport_failed"))
            return
        end
        get(entry, property)
    end)
    if not accepted then mode.pending = false end
end

return { read = read, toggle = toggle }
