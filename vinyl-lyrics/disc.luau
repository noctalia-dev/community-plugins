--!nonstrict

local track = require("./track.luau")
local capsule = track.capsule
local artworkWidth = 62
local metadataWidth = capsule.expandedWidth - artworkWidth
local capsuleHeight = capsule.height - 4
local song = noctalia.state.get("vinylTrack") or {}
local playerState = noctalia.state.get("vinylPlayer")
local ignoreAnnouncementUntil = playerState and playerState.changedAt + capsule.playerMotionMs or 0
local expansionFrom = 0
local angle = 0
local lastExpansion
local lastFrame
local lastDraw = 0

local function trackExpansion(now)
    if not song.announceAt or song.announceAt < ignoreAnnouncementUntil then return 0 end
    return track.announcementExpansion(song, now, expansionFrom)
end

local function expansion(now)
    if playerState and (playerState.open or now < playerState.changedAt + capsule.playerMotionMs) then
        return track.playerExpansion(playerState, now)
    end
    return trackExpansion(now)
end

local function toggleHistory()
    if not (playerState and playerState.open) then return end
    noctalia.state.set("vinylHistoryToggle", noctalia.nowMs())
end

local function render(now, extended)
    local artwork
    if song.cover then
        artwork = ui.image({
            key = "cover-" .. tostring(song.startedAt), path = song.cover, width = 38, height = 38,
            fit = "cover", radius = 19, rotation = angle, border = "primary/0.82", borderWidth = 1,
        })
    else
        artwork = ui.glyph({ key = "placeholder", name = "music", size = 21, color = "primary" })
    end

    layer.render(ui.row({ flexGrow = 1, align = "center", justify = "end", clip = true }, {
        ui.row({
            key = "capsule", width = capsule.expandedWidth, height = capsuleHeight,
            translateX = (1 - extended) * capsule.expandedWidth,
            align = "center", justify = "end", radius = 16,
            fill = "surface_container/0.94", border = "outline_variant/0.60", borderWidth = 1,
        }, {
            ui.column({
                key = "metadata", width = metadataWidth, height = capsuleHeight, paddingH = 12, paddingV = 5,
                justify = "center", gap = 2, clip = true,
                tooltip = noctalia.tr("ui.history"), onClick = toggleHistory,
            }, {
                ui.label({
                    text = song.title or noctalia.tr("ui.no_track"), maxWidth = metadataWidth - 24, maxLines = 2,
                    fontSize = 13, fontWeight = "bold", color = "on_surface",
                }),
                ui.label({
                    text = song.artist or "", maxWidth = metadataWidth - 24, maxLines = 1,
                    fontSize = 10, color = "on_surface_variant",
                }),
            }),
            ui.column({
                key = "artwork", width = artworkWidth, height = capsuleHeight,
                align = "center", justify = "center",
            }, { artwork }),
        }),
    }))
    lastDraw, lastExpansion = now, extended
end

local function isSpinning()
    local player = noctalia.mediaPlayer()
    return song.cover and player and player.status == "Playing" and track.key(player) == song.key
end

function onFrameTick()
    local now = noctalia.nowMs()
    local extended = expansion(now)
    local announcementEnd = song.announceAt and song.announceAt >= ignoreAnnouncementUntil
        and track.announcementEnd(song) or 0
    local finished = now >= math.max(announcementEnd,
        (playerState and playerState.changedAt or 0) + capsule.playerMotionMs)
    if finished and extended == 0 then
        noctalia.layer.hide("disc")
        layer.setNeedsFrameTick(false)
        return
    end

    local spinning = extended > 0 and isSpinning()
    if spinning and lastFrame then angle = (angle + math.min(now - lastFrame, 50) * 0.055) % 360 end
    lastFrame = spinning and now or nil
    if extended ~= lastExpansion or (spinning and now - lastDraw >= 32) then render(now, extended) end
    if finished and not spinning then layer.setNeedsFrameTick(false) end
end

function update()
    if isSpinning() then layer.setNeedsFrameTick(true) end
end

noctalia.state.watch("vinylTrack", function(value)
    local now = noctalia.nowMs()
    local newAnnouncement = value.announceAt ~= song.announceAt
    if newAnnouncement then
        expansionFrom = trackExpansion(now)
    end
    if value.startedAt ~= song.startedAt then
        angle, lastFrame = 0, nil
    end
    local changed = newAnnouncement or value.key ~= song.key or value.cover ~= song.cover
    song = value
    if changed then
        render(now, expansion(now))
        layer.setNeedsFrameTick(true)
    end
end)
noctalia.state.watch("vinylPlayer", function(value)
    playerState = value
    ignoreAnnouncementUntil = value.changedAt + capsule.playerMotionMs
    layer.setNeedsFrameTick(true)
end)
noctalia.state.watch("vinylAppearance", function()
    local now = noctalia.nowMs()
    render(now, expansion(now))
end)
function onConfigChanged()
    track.refreshSettings()
end

noctalia.setUpdateInterval(180)
local now = noctalia.nowMs()
render(now, expansion(now))
layer.setNeedsFrameTick(true)
