--!nonstrict
local K = require("./lib/kit.luau").sized()
local cpu, mem, down, up = {}, {}, {}, {}

local function chart(name, value, series, color, w, h, scale)
    local v = series
    if scale then
        v = {}
        for i, x in ipairs(series) do
            v[i] = x / scale
        end
    end
    return ui.column(
        { key = name, width = w, gap = 2 },
        { K.row({ K.note(name), K.space(), K.text(value, 11, color, "bold") }), K.graph(v, color, h) }
    )
end

local function render()
    local s = noctalia.systemStats()
    if not s then
        return K.show(
            "dashboard",
            "System",
            {
                K.empty(
                    "dashboard",
                    K.size == "small" and "Turn on the system monitor."
                        or "Turn on the system monitor in Noctalia's settings."
                ),
            }
        )
    end
    local d = noctalia.diskStats("/")
    K.push(cpu, s.cpu.usagePercent / 100)
    K.push(mem, s.ram.usagePercent / 100)
    K.push(down, s.net.rxBytesPerSec)
    K.push(up, s.net.txBytesPerSec)
    local all = { { "CPU", s.cpu.usagePercent, "%", K.accent }, { "Memory", s.ram.usagePercent, "%", "secondary" } }
    if s.cpu.tempC then
        table.insert(all, { "Temp", s.cpu.tempC, "°", "tertiary" })
    end
    if d then
        table.insert(all, { "Disk", d.usagePercent, "%", K.accent })
    end
    local rate = K.row(
        {
            K.glyph("arrow-down", 13),
            K.note(K.bytes(s.net.rxBytesPerSec) .. "/s"),
            K.glyph("arrow-up", 13, "tertiary"),
            K.note(K.bytes(s.net.txBytesPerSec) .. "/s"),
            K.space(),
            K.note(string.format("load %.2f", s.loadAvg[1] or 0)),
        },
        { key = "rate", gap = 5 }
    )
    local rings = {}
    for i, g in ipairs(all) do
        local v, color = g[2] / 100, g[2] > 90 and "error" or g[4]
        local text = K.text(K.round(g[2]) .. g[3], 14, "on_surface", "bold", { baseline = "inkCentered" })
        rings[i] = K.size == "small"
                and K.ring(
                    v,
                    62,
                    K.col({ text, K.note(g[1] == "Memory" and "RAM" or g[1], 9) }, { gap = 1, align = "center" }),
                    color,
                    6
                )
            or K.col({ K.ring(v, 68, text, color, 7), K.note(g[1]) }, { align = "center", gap = 3, key = g[1] })
    end
    if K.size == "small" then
        return K.frame({ K.grid(rings, 2, 8) }, { align = "center", justify = "center" })
    end
    local ring = K.row(rings, { key = "rings", justify = "space_between", width = 308 })
    if K.size == "medium" then
        return K.frame({ ring, rate }, { gap = 12, justify = "center" })
    end
    local cpuChart = chart("CPU", K.round(s.cpu.usagePercent) .. "%", cpu, K.accent, 308, 46)
    local memChart = chart(
        "Memory",
        string.format("%.1f of %.1f GB", s.ram.usedMb / 1024, s.ram.totalMb / 1024),
        mem,
        "secondary",
        308,
        46
    )
    if K.size == "large" then
        return K.show("dashboard", "System", { ring, cpuChart, memChart, K.space(), rate }, { gap = 8 })
    end
    local peak = 1024
    for i = 1, #down do
        peak = math.max(peak, down[i], up[i])
    end
    local function fact(glyph, name, value)
        return K.tile(
            {
                K.glyph(glyph, 18),
                K.col({ K.note(name, 10), K.line(value, 104, 12, "on_surface", "bold") }, { gap = 0 }),
            },
            { key = name, width = 158, height = 52 }
        )
    end
    K.frame({
        ui.row({ key = "sides", gap = 28 }, {
            ui.column({ key = "left", width = 308, height = K.ih, justify = "space_between" }, {
                ui.row(
                    { key = "head", gap = 6, align = "center", height = 24 },
                    { K.glyph("dashboard", 15), K.text("System", 13, "on_surface", "bold") }
                ),
                ring,
                cpuChart,
                memChart,
            }),
            ui.column({ key = "right", width = 324, height = K.ih, justify = "space_between" }, {
                chart("Download", K.bytes(s.net.rxBytesPerSec) .. "/s", down, K.accent, 324, 62, peak),
                chart("Upload", K.bytes(s.net.txBytesPerSec) .. "/s", up, "tertiary", 324, 62, peak),
                K.grid(
                    {
                        fact("database", "Free space", d and K.bytes(d.availableBytes or 0) or "–"),
                        fact("activity", "Load", string.format("%.2f", s.loadAvg[1] or 0)),
                        s.cpu.freqMhz and fact("wave-sine", "Speed", string.format("%.1f GHz", s.cpu.freqMhz / 1000))
                            or fact("exchange", "Swap", string.format("%.1f GB", s.swap.usedMb / 1024)),
                        fact(
                            "clock-up",
                            "Up for",
                            K.span(tonumber((noctalia.readFile("/proc/uptime") or "0"):match("^%d+")))
                        ),
                    },
                    2,
                    8
                ),
            }),
        }),
    })
end

K.every(2, render)
function update()
    K.tick()
end
