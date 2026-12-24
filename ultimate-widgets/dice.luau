--!nonstrict
local K = require("./lib/kit.luau")
local sides, count, dice, rolling, log, render = 6, 2, { 6, 6 }, 0, {}, nil
local PIPS = { { 5 }, { 1, 9 }, { 1, 5, 9 }, { 1, 3, 7, 9 }, { 1, 3, 5, 7, 9 }, { 1, 3, 4, 6, 7, 9 } }

local function face(i, v, size)
    local layers = {
        ui.box({
            key = "f",
            width = size,
            height = size,
            radius = K.r(size / 4.5),
            fill = K.accent,
            rotation = rolling > 0 and math.random(-20, 20) or 0,
        }),
    }
    if sides == 6 then
        for _, p in ipairs(PIPS[v]) do
            table.insert(
                layers,
                ui.box({
                    key = "p" .. p,
                    width = size / 6,
                    height = size / 6,
                    radius = size / 12,
                    fill = K.on(K.accent),
                    translateX = ((p - 1) % 3 - 1) * size * 0.27,
                    translateY = ((p - 1) // 3 - 1) * size * 0.27,
                })
            )
        end
    else
        table.insert(layers, K.text(v, size * 0.4, K.on(K.accent), "heavy"))
    end
    return K.stack(size, size, layers, { key = "d" .. i })
end
local function throw()
    for i = 1, count do
        dice[i] = math.random(1, sides)
    end
end

function render()
    local total, faces = 0, {}
    for i = 1, count do
        total += dice[i]
        faces[i] = face(i, dice[i], count > 4 and 44 or 58)
    end
    K.show(
        "dice-5",
        "Dice",
        {
            ui.column({
                height = 78,
                align = "center",
                justify = "center",
                onClick = function()
                    rolling = 8
                end,
            }, { K.row(faces, { gap = 6 }) }),
            K.row(
                {
                    K.btn(rolling > 0 and "Rolling..." or "Roll", function()
                        rolling = 8
                    end, { variant = "primary", flexGrow = 1, height = 36 }),
                    K.text(rolling > 0 and "?" or total, 26, K.accent, "heavy"),
                },
                { gap = 14 }
            ),
            K.chips(
                { { 4, "d4" }, { 6, "d6" }, { 8, "d8" }, { 10, "d10" }, { 12, "d12" }, { 20, "d20" } },
                sides,
                function(s)
                    sides = s
                    log = {}
                    for i = 1, count do
                        dice[i] = s
                    end
                    render()
                end,
                { grow = true }
            ),
            #log > 0 and K.note("Last: " .. table.concat(log, ", ")) or nil,
        },
        {
            right = {
                K.icon("minus", function()
                    count = math.max(1, count - 1)
                    render()
                end),
                K.text(count, 13, "on_surface", "bold"),
                K.icon("plus", function()
                    count = math.min(6, count + 1)
                    dice[count] = sides
                    render()
                end),
            },
        }
    )
end
render()
K.every(0.08, function()
    if rolling <= 0 then
        return
    end
    rolling -= 1
    throw()
    if rolling == 0 then
        local t = 0
        for i = 1, count do
            t += dice[i]
        end
        table.insert(log, 1, t)
        if #log > 8 then
            table.remove(log)
        end
    end
    render()
end)
function update()
    K.tick()
end
