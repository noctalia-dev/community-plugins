--!nonstrict
local K = require("./lib/kit.luau")
local history = {}

local function render()
    local s = noctalia.systemStats()
    if not s then
        return K.show(
            "device-sd-card",
            "Memory",
            { K.empty("device-sd-card", "Turn on the system monitor in Noctalia's settings.") }
        )
    end
    local r = s.ram
    K.push(history, r.usagePercent / 100)
    local function gb(mb)
        return string.format("%.1f", mb / 1024)
    end
    K.show("device-sd-card", "Memory", {
        K.row(
            {
                K.ring(
                    r.usagePercent / 100,
                    92,
                    K.text(K.round(r.usagePercent) .. "%", 20, "on_surface", "bold"),
                    r.usagePercent > 90 and "error" or K.accent,
                    9
                ),
                K.col(
                    {
                        K.row(
                            {
                                K.text(gb(r.usedMb), 24, "on_surface", "bold"),
                                K.note("of " .. gb(r.totalMb) .. " GB", 12),
                            },
                            { gap = 5 }
                        ),
                        K.note(gb(r.totalMb - r.usedMb) .. " GB available", 12),
                    },
                    { gap = 2 }
                ),
            },
            { gap = 18 }
        ),
        K.graph(history, K.accent, 46),
        s.swap.totalMb > 0
                and K.col(
                    {
                        K.row({
                            K.note("Swap"),
                            K.space(),
                            K.note(gb(s.swap.usedMb) .. " / " .. gb(s.swap.totalMb) .. " GB"),
                        }),
                        K.bar(s.swap.usedMb / s.swap.totalMb, "secondary"),
                    },
                    { gap = 4 }
                )
            or nil,
    })
end

K.every(2, render)
function update()
    K.tick()
end
