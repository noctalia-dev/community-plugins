--!nonstrict
local K = require("./lib/kit.luau").sized()
local art, artFor, render = nil, nil, nil
local dir = noctalia.pluginDataDir() or "data"

local function loadArt(url)
    if url == artFor then
        return
    end
    artFor, art = url, nil
    if url:sub(1, 7) == "file://" then
        art = noctalia.string.urlDecode(url:sub(8))
    elseif url:sub(1, 4) == "http" then
        -- Two slots, so the image on screen is never overwritten while it is shown.
        local slot = dir .. "/art-" .. (noctalia.state.get("artslot") == 1 and 2 or 1)
        noctalia.state.set("artslot", slot:sub(-1) == "1" and 1 or 2)
        noctalia.download(url, slot, function(ok)
            if ok and url == artFor then
                art = slot
                render()
            end
        end)
    end
end

local function cover(size)
    return art and ui.image({ key = "art", path = art, width = size, height = size, radius = K.r(14), fit = "cover" })
        or ui.column(
            {
                key = "noart",
                width = size,
                height = size,
                radius = K.r(14),
                fill = K.alpha(K.accent, 0.16),
                align = "center",
                justify = "center",
            },
            { K.glyph("music", size * 0.42) }
        )
end
local function control(glyph, action, size, variant)
    return K.icon(glyph, function()
        K.msg("media", action)
    end, { key = action, variant = variant or "secondary", width = size, height = size, glyphSize = size * 0.45 })
end

function render()
    local p = noctalia.mediaPlayer()
    if not p then
        art, artFor = nil, nil
        return K.frame({ K.empty("music-off", "Nothing is playing.") })
    end
    loadArt(p.artUrl or "")
    local play = p.status == "Playing" and "player-pause" or "player-play"
    local title, artist = p.title ~= "" and p.title or "Unknown title", table.concat(p.artists or {}, ", ")
    if K.size == "small" then
        return K.frame({
            ui.row(
                { key = "top", width = K.iw, justify = "space_between" },
                {
                    cover(80),
                    ui.column(
                        { key = "side", height = 80, align = "center", justify = "space_between" },
                        { control(play, "toggle", 40, "primary"), control("player-skip-forward", "next", 32) }
                    ),
                }
            ),
            K.space(),
            K.line(title, K.iw, 13, "on_surface", "bold"),
            K.line(artist, K.iw, 11, K.accent, "medium"),
        }, { gap = 1 })
    end
    local medium = K.size == "medium"
    local w = medium and 162 or 308
    local seek = p.lengthMs > 0
            and K.col({
                K.slider(w, {
                    key = "seek",
                    min = 0,
                    max = math.floor(p.lengthMs / 1000),
                    step = 1,
                    value = math.floor(p.positionMs / 1000),
                    onChange = function(v)
                        -- "o" is a D-Bus object path; players without one cannot be asked to jump.
                        if (p.trackId or ""):sub(1, 1) == "/" then
                            K.run({
                                "busctl",
                                "--user",
                                "call",
                                p.busName,
                                "/org/mpris/MediaPlayer2",
                                "org.mpris.MediaPlayer2.Player",
                                "SetPosition",
                                "ox",
                                p.trackId,
                                string.format("%d", tonumber(v) * 1000000),
                            })
                        end
                    end,
                }),
                not medium and K.row({
                    K.note(K.hms(p.positionMs / 1000), 10),
                    K.space(),
                    K.note(K.hms(p.lengthMs / 1000), 10),
                }) or nil,
            }, { key = "seekbox", gap = 0, width = w })
        or nil
    local size = medium and 32 or 38
    local buttons = K.row(
        {
            control("player-skip-back", "previous", size),
            control(play, "toggle", size + 8, "primary"),
            control("player-skip-forward", "next", size),
        },
        { key = "buttons", justify = "center", gap = 10, width = w }
    )
    if medium then
        return K.frame({
            ui.row(
                { key = "sides", gap = 14 },
                {
                    cover(K.ih),
                    ui.column(
                        { key = "info", width = w, height = K.ih },
                        K.solid({
                            K.line(title, w, 14, "on_surface", "bold"),
                            K.line(artist, w, 12, K.accent, "medium"),
                            K.space(),
                            seek,
                            K.space(),
                            buttons,
                        })
                    ),
                }
            ),
        })
    end
    K.frame({
        ui.row(
            { key = "top", width = 308, justify = "space_between", align = "start" },
            {
                ui.column({ key = "l", width = 24, height = 24 }, {}),
                cover(150),
                K.icon("switch-horizontal", function()
                    K.msg("media", "next-player")
                end, { tooltip = "Next player" }),
            }
        ),
        K.space(),
        ui.column(
            { key = "names", align = "center", gap = 1 },
            { K.line(title, 300, 16, "on_surface", "bold"), K.line(artist, 300, 13, K.accent, "medium") }
        ),
        K.space(),
        seek,
        buttons,
    }, { gap = 2 })
end

-- With "Only while playing", the card stays for a moment after a pause, so play is still
-- in reach and the gap between two songs does not make it blink.
local LINGER = 10
local only, heard, visible = K.cfg("only_playing", false), 0, true
K.every(1, function()
    if only then
        local p = noctalia.mediaPlayer()
        local now = noctalia.nowMs() / 1000
        if p and p.status == "Playing" then
            heard = now
        end
        local show = now - heard < LINGER
        if show ~= visible then
            visible = show
            desktopWidget.setVisible(show)
        end
    end
    render()
end)
function update()
    K.tick()
end
