--!nonstrict
local K = require("./lib/kit.luau")
local heads, spin, count, render = true, 0, { h = 0, t = 0 }, nil

function render()
    local squeeze = spin > 0 and math.max(0.08, math.abs(math.cos(spin * 0.9))) or 1
    local lift = spin > 0 and -math.sin(spin / 16 * math.pi) * 24 or 0
    local fill = heads and K.accent or "tertiary"
    local coin = K.stack(110, 110, {
        ui.box({
            key = "edge",
            width = 100,
            height = 100,
            radius = 50,
            fill = fill,
            scaleY = squeeze,
            translateY = lift,
        }),
        ui.box({
            key = "rim",
            width = 84,
            height = 84,
            radius = 42,
            fill = "surface/0",
            border = K.alpha(K.on(fill), 0.35),
            borderWidth = 3,
            scaleY = squeeze,
            translateY = lift,
        }),
        ui.glyph({
            key = "face",
            name = heads and "crown" or "feather",
            size = 42,
            color = K.on(fill),
            scaleY = squeeze,
            translateY = lift,
        }),
    })
    K.show(
        "coin",
        "Coin Flip",
        {
            ui.column({
                align = "center",
                gap = 6,
                onClick = function()
                    if spin == 0 then
                        spin = 16
                    end
                end,
            }, { coin, K.text(spin > 0 and "..." or heads and "Heads" or "Tails", 20, "on_surface", "bold") }),
            K.row({
                K.note("Heads " .. count.h),
                K.space(),
                K.btn("Flip", function()
                    if spin == 0 then
                        spin = 16
                    end
                end, { variant = "primary", width = 90 }),
                K.space(),
                K.note("Tails " .. count.t),
            }),
        },
        { width = 230 }
    )
end
render()
K.every(0.05, function()
    if spin <= 0 then
        return
    end
    spin -= 1
    if spin % 3 == 0 then
        heads = not heads
    end
    if spin == 0 then
        heads = math.random(2) == 1
        if heads then
            count.h += 1
        else
            count.t += 1
        end
    end
    render()
end)
function update()
    K.tick()
end
