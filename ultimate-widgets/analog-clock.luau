--!nonstrict
local K = require("./lib/kit.luau")
local size = K.cfg("size", 220)
local marks, showSec, showDate = K.cfg("marks", "bars"), K.cfg("show_seconds", true), K.cfg("show_date", true)
local R = size / 2

-- A bar on the clock face: `from`..`to` are distances from the center along `deg`.
local function spoke(key, deg, from, to, width, color)
    local a, mid = math.rad(deg), (from + to) / 2
    return ui.box({
        key = key,
        width = width,
        height = to - from,
        radius = width / 2,
        fill = color,
        rotation = deg,
        translateX = math.sin(a) * mid,
        translateY = -math.cos(a) * mid,
    })
end

local function render()
    local t = os.date("*t")
    local layers = {
        ui.box({
            key = "face",
            width = size,
            height = size,
            radius = R,
            fill = K.soft,
            border = K.alpha(K.accent, 0.35),
            borderWidth = 2,
        }),
    }
    for i = 0, 11 do
        local main = i % 3 == 0
        if marks == "numbers" then
            local a = math.rad(i * 30)
            table.insert(
                layers,
                K.text(
                    i == 0 and 12 or i,
                    size * (main and 0.085 or 0.065),
                    main and K.accent or K.muted,
                    main and "bold" or "normal",
                    { key = "n" .. i, translateX = math.sin(a) * R * 0.8, translateY = -math.cos(a) * R * 0.8 }
                )
            )
        elseif marks == "bars" then
            table.insert(
                layers,
                spoke(
                    "m" .. i,
                    i * 30,
                    R * (main and 0.78 or 0.84),
                    R * 0.92,
                    main and 4 or 2,
                    main and K.accent or K.muted
                )
            )
        elseif marks == "dots" then
            table.insert(
                layers,
                spoke(
                    "m" .. i,
                    i * 30,
                    R * 0.86 - (main and 4 or 2),
                    R * 0.86 + (main and 4 or 2),
                    main and 8 or 4,
                    main and K.accent or K.muted
                )
            )
        end
    end
    if showDate then
        table.insert(
            layers,
            ui.row(
                { paddingH = 8, paddingV = 2, radius = K.r(8), fill = K.alpha(K.accent, 0.18), translateY = R * 0.38 },
                { K.text(os.date("%a ") .. t.day, size * 0.055, K.accent, "bold") }
            )
        )
    end
    table.insert(layers, spoke("h", (t.hour % 12 + t.min / 60) * 30, -R * 0.12, R * 0.5, size * 0.036, "on_surface"))
    table.insert(layers, spoke("m", (t.min + t.sec / 60) * 6, -R * 0.12, R * 0.72, size * 0.026, K.accent))
    if showSec then
        table.insert(layers, spoke("s", t.sec * 6, -R * 0.18, R * 0.8, 2, "tertiary"))
    end
    table.insert(
        layers,
        ui.box({
            key = "hub",
            width = size * 0.06,
            height = size * 0.06,
            radius = size * 0.03,
            fill = showSec and "tertiary" or K.accent,
        })
    )
    desktopWidget.render(K.stack(size, size, layers, { padding = 0 }))
end

K.every(showSec and 1 or 10, render)
function update()
    K.tick()
end
