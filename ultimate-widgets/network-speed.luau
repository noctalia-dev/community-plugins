--!nonstrict
local K = require("./lib/kit.luau")
local bits = K.cfg("unit", "bytes") == "bits"
local rx, tx, total = {}, {}, { rx = 0, tx = 0 }
local last

local function speed(n)
    return bits and (K.bytes(n * 8):gsub("B$", "b") .. "/s") or K.bytes(n) .. "/s"
end
local function render()
    local s = noctalia.systemStats()
    if not s then
        return K.show(
            "network",
            "Network",
            { K.empty("network-off", "Turn on the system monitor in Noctalia's settings.") }
        )
    end
    local n, now = s.net, noctalia.nowMs()
    if last then
        local dt = math.min(5, (now - last) / 1000)
        total.rx += n.rxBytesPerSec * dt
        total.tx += n.txBytesPerSec * dt
    end
    last = now
    K.push(rx, n.rxBytesPerSec)
    K.push(tx, n.txBytesPerSec)
    local peak = 10240
    for i = 1, #rx do
        peak = math.max(peak, rx[i], tx[i])
    end
    local a, b = table.create(60 - #rx, 0), table.create(60 - #tx, 0)
    for i = 1, #rx do
        table.insert(a, rx[i] / peak)
        table.insert(b, tx[i] / peak)
    end
    K.show("network", "Network", {
        K.row({
            K.row({
                K.glyph("arrow-down", 18),
                K.col({ K.text(speed(n.rxBytesPerSec), 17, "on_surface", "bold"), K.note("Download") }, { gap = 0 }),
            }),
            K.row({
                K.glyph("arrow-up", 18, "tertiary"),
                K.col({ K.text(speed(n.txBytesPerSec), 17, "on_surface", "bold"), K.note("Upload") }, { gap = 0 }),
            }),
        }, { justify = "space_between" }),
        K.graph(a, K.accent, 60, { values2 = b, color2 = "tertiary" }),
        K.row({
            K.note("Since start: " .. K.bytes(total.rx) .. " down, " .. K.bytes(total.tx) .. " up"),
            K.space(),
            K.note("peak " .. speed(peak)),
        }),
    }, { width = 320 })
end

K.every(2, render)
function update()
    K.tick()
end
