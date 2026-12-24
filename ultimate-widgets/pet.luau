--!nonstrict
local K = require("./lib/kit.luau")
local store = K.store(
    "pet",
    { name = "Nocto", food = 80, joy = 80, energy = 80, at = os.time(), born = os.time(), asleep = false, love = 0 }
)
local frame, act, actUntil, render = 0, nil, 0, nil
local S = 150

-- Needs change with real time, also while the computer is off, but never below 5:
-- the pet gets grumpy, it does not die.
local function age()
    local d = store.data
    local h = math.max(0, os.time() - d.at) / 3600
    d.at = os.time()
    d.food = math.clamp(d.food - h * 4, 5, 100)
    d.joy = math.clamp(d.joy - h * 3, 5, 100)
    d.energy = math.clamp(d.energy + h * (d.asleep and 25 or -3), 5, 100)
    if d.asleep and d.energy >= 100 then
        d.asleep = false
    end
end
local function does(what, fn)
    return function()
        local d = store.data
        age()
        if d.asleep and what ~= "sleep" then
            d.asleep = false
        end
        fn(d)
        act, actUntil = what, noctalia.nowMs() + 2500
        store.save()
        render()
    end
end

function render()
    local d = store.data
    local now = noctalia.nowMs()
    if now > actUntil then
        act = nil
    end
    local sad = math.min(d.food, d.joy) < 25
    local happy = act == "play" or act == "pet"
    local t = frame * 0.35
    local bob = d.asleep and math.sin(t * 0.4) * 2 or happy and -math.abs(math.sin(t * 2)) * 16 or math.sin(t) * 3
    local squash = d.asleep and 1 + math.sin(t * 0.4) * 0.03 or 1 + math.sin(t + 1) * 0.02
    local body = sad and "secondary" or K.accent
    local ink = K.on(body)
    local blink = d.asleep or frame % 28 < 2
    local L =
        { ui.box({ key = "shadow", width = 70 + bob, height = 9, radius = 5, fill = "scrim/0.25", translateY = 56 }) }
    local function part(key, w, h, r, fill, x, y, rot)
        table.insert(
            L,
            ui.box({
                key = key,
                width = w,
                height = h,
                radius = r,
                fill = fill,
                translateX = x,
                translateY = y + bob,
                rotation = rot or 0,
            })
        )
    end
    part("ear1", 22, 34, 11, body, -28, -36, -18 + (happy and math.sin(t * 3) * 10 or 0))
    part("ear2", 22, 34, 11, body, 28, -36, 18 - (happy and math.sin(t * 3) * 10 or 0))
    part("ear1i", 10, 20, 5, K.alpha(ink, 0.25), -28, -36, -18)
    part("ear2i", 10, 20, 5, K.alpha(ink, 0.25), 28, -36, 18)
    part("body", 92 * squash, 82 / squash, 40, body, 0, 8)
    part("belly", 52, 40, 20, K.alpha(ink, 0.12), 0, 24)
    part("foot1", 24, 12, 6, body, -20, 48)
    part("foot2", 24, 12, 6, body, 20, 48)
    if blink then
        part("eye1", 13, 3, 1.5, ink, -18, -2)
        part("eye2", 13, 3, 1.5, ink, 18, -2)
    else
        part("eye1", 12, 15, 6, ink, -18, -3)
        part("eye2", 12, 15, 6, ink, 18, -3)
        part("gl1", 4, 4, 2, body, -16, -7)
        part("gl2", 4, 4, 2, body, 20, -7)
    end
    part("ch1", 13, 7, 3.5, "error/0.45", -30, 9)
    part("ch2", 13, 7, 3.5, "error/0.45", 30, 9)
    if act == "feed" then
        part("mouth", 14, frame % 4 < 2 and 12 or 5, 6, ink, 0, 13)
    elseif sad then
        part("mouth", 12, 3, 1.5, ink, 0, 14)
    else
        part("mouth", happy and 14 or 10, happy and 8 or 4, happy and 4 or 2, ink, 0, 12)
    end
    local emote = d.asleep and "zzz"
        or act == "feed" and "cookie"
        or act == "play" and "ball-tennis"
        or act == "pet" and "heart-filled"
        or sad and (d.food < d.joy and "meat" or "mood-sad")
        or nil
    if emote then
        table.insert(
            L,
            ui.glyph({
                key = "emote",
                name = emote,
                size = 24,
                color = act == "pet" and "error" or "tertiary",
                translateX = 54,
                translateY = -44 + math.sin(t) * 5,
            })
        )
    end
    local function need(glyph, v)
        return K.row(
            {
                K.glyph(glyph, 14, v < 25 and "error" or K.muted),
                K.bar(v / 100, v < 25 and "error" or nil, { width = 68 }),
            },
            { gap = 5 }
        )
    end
    local days = math.max(0, (os.time() - d.born) // 86400)
    K.show(
        "paw",
        d.name,
        {
            ui.column(
                {
                    align = "center",
                    radius = K.r(16),
                    fill = K.soft,
                    onClick = does("pet", function(x)
                        x.joy = math.min(100, x.joy + 4)
                        x.love += 1
                    end),
                },
                { K.stack(S * 1.6, S, L) }
            ),
            K.row(
                { need("meat", d.food), need("mood-smile", d.joy), need("bolt", d.energy) },
                { justify = "space_between" }
            ),
            K.row({
                K.btn(
                    "Feed",
                    does("feed", function(x)
                        x.food = math.min(100, x.food + 22)
                    end),
                    { glyph = "cookie", flexGrow = 1 }
                ),
                K.btn(
                    "Play",
                    does("play", function(x)
                        x.joy = math.min(100, x.joy + 20)
                        x.energy = math.max(5, x.energy - 8)
                    end),
                    { glyph = "ball-tennis", flexGrow = 1 }
                ),
                K.btn(
                    d.asleep and "Wake" or "Sleep",
                    does("sleep", function(x)
                        x.asleep = not x.asleep
                    end),
                    { glyph = d.asleep and "sun" or "moon", flexGrow = 1 }
                ),
            }, { gap = 6 }),
        },
        {
            right = {
                K.note(days == 0 and "born today" or days .. (days == 1 and " day old" or " days old")),
                K.icon("pencil", function()
                    K.ask1("Name your pet", "paw", "Nocto", store.data.name, function(n)
                        store.data.name = n:sub(1, 24)
                        store.save()
                        render()
                    end)
                end, { width = 24, height = 24, glyphSize = 12 }),
            },
        }
    )
end

age()
store.changed = function()
    render()
end
K.every(0.12, function()
    frame += 1
    if act or frame % 2 == 0 then
        render()
    end
end)
K.every(120, function()
    age()
    store.save()
end)
function update()
    K.tick()
end
