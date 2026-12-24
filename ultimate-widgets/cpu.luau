--!nonstrict
local K = require("./lib/kit.luau")
local history = {}

local function render()
    local s = noctalia.systemStats()
    if not s then
        return K.show("cpu", "CPU", { K.empty("cpu-off", "Turn on the system monitor in Noctalia's settings.") })
    end
    local use = s.cpu.usagePercent
    K.push(history, use / 100)
    local hot = (s.cpu.tempC or 0) >= 85
    local bars = {}
    local cores = noctalia.cpuCores() or {}
    if #cores > 0 and K.cfg("show_cores", true) then
        local w = math.min(46, (K.W - (#cores - 1) * 4) / #cores)
        for i, c in ipairs(cores) do
            bars[i] = ui.column(
                {
                    key = "c" .. i,
                    width = w,
                    height = 40,
                    radius = math.min(w / 2, K.r(5)),
                    fill = "on_surface/0.08",
                    justify = "end",
                    clip = true,
                },
                {
                    ui.box({
                        width = w,
                        height = math.max(2, c * 0.4),
                        radius = math.min(w / 2, K.r(5)),
                        fill = c > 85 and "error" or K.accent,
                    }),
                }
            )
        end
    end
    K.show("cpu", "CPU", {
        K.row(
            {
                K.ring(
                    use / 100,
                    92,
                    K.text(K.round(use) .. "%", 20, "on_surface", "bold"),
                    use > 90 and "error" or K.accent,
                    9
                ),
                K.col({
                    s.cpu.tempC
                            and K.row(
                                {
                                    K.glyph("temperature", 15, hot and "error" or K.muted),
                                    K.text(K.round(s.cpu.tempC) .. "°C", 14, hot and "error" or "on_surface", "bold"),
                                },
                                { gap = 5 }
                            )
                        or nil,
                    s.cpu.freqMhz
                            and K.row(
                                {
                                    K.glyph("wave-sine", 15, K.muted),
                                    K.text(string.format("%.1f GHz", s.cpu.freqMhz / 1000), 14, "on_surface", "medium"),
                                },
                                { gap = 5 }
                            )
                        or nil,
                    K.row(
                        { K.glyph("activity", 15, K.muted), K.note(string.format("Load %.2f", s.loadAvg[1] or 0), 12) },
                        { gap = 5 }
                    ),
                }, { gap = 6 }),
            },
            { gap = 18 }
        ),
        K.graph(history, K.accent, 46),
        #bars > 0 and K.row(bars, { gap = 4, justify = "center" }) or nil,
    })
end

K.every(2, render)
function update()
    K.tick()
end
