--!nonstrict
local K = require("./lib/kit.luau")
local MONTH = 29.530588853
local NAMES = {
    "New Moon",
    "Waxing Crescent",
    "First Quarter",
    "Waxing Gibbous",
    "Full Moon",
    "Waning Gibbous",
    "Last Quarter",
    "Waning Crescent",
}
local SIZE = 120

-- Days into the lunar month, counted from the new moon of 2000-01-06 18:14 UTC.
local function age(t)
    return ((t - 947182440) / 86400) % MONTH
end

local function render()
    local a = age(os.time())
    local phase = a / MONTH
    local lit = (1 - math.cos(2 * math.pi * phase)) / 2
    local south = K.cfg("hemisphere", "north") == "south"
    -- The disc is drawn in slices; each one is lit between the edge and the terminator.
    local R, layers =
        SIZE / 2, { ui.box({ key = "dark", width = SIZE, height = SIZE, radius = SIZE / 2, fill = "on_surface/0.1" }) }
    local edge = math.cos(2 * math.pi * phase)
    local step = 2
    for y = -R + step / 2, R - step / 2, step do
        local half = math.sqrt(R * R - y * y)
        local from, to
        if phase < 0.5 then
            from, to = half * edge, half
        else
            from, to = -half, -half * edge
        end
        if south then
            from, to = -to, -from
        end
        if to - from > 0.5 then
            table.insert(
                layers,
                ui.box({
                    key = "s" .. y,
                    width = to - from,
                    height = step + 0.6,
                    fill = K.accent,
                    translateX = (from + to) / 2,
                    translateY = y,
                })
            )
        end
    end
    for i, c in ipairs({ { -18, -20, 20 }, { 16, 10, 26 }, { -10, 26, 14 }, { 24, -26, 12 } }) do
        table.insert(
            layers,
            ui.box({
                key = "c" .. i,
                width = c[3],
                height = c[3],
                radius = c[3] / 2,
                fill = "scrim/0.12",
                translateX = c[1],
                translateY = c[2],
            })
        )
    end
    local full, new = (MONTH / 2 - a) % MONTH, MONTH - a
    local function days(n)
        return (n < 0.75 or n > MONTH - 0.75) and "today"
            or "in " .. math.floor(n + 0.5) .. (math.floor(n + 0.5) == 1 and " day" or " days")
    end
    K.show("moon", NAMES[math.floor(phase * 8 + 0.5) % 8 + 1], {
        K.row(
            {
                K.stack(SIZE, SIZE, layers),
                K.col({
                    K.text(K.round(lit * 100) .. "%", 28, K.accent, "bold"),
                    K.note("illuminated"),
                    K.text("Full " .. days(full), 12, "on_surface", "medium"),
                    K.text("New " .. days(new), 12, "on_surface", "medium"),
                }, { gap = 3 }),
            },
            { gap = 20 }
        ),
    }, { width = 260 })
end

K.every(600, render)
function update()
    K.tick()
end
