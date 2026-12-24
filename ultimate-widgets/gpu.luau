--!nonstrict
local K = require("./lib/kit.luau")
local history, name = {}, nil
noctalia.setGpuMonitoring(true)

local function render()
    local s = noctalia.systemStats()
    local g = s and s.gpu or {}
    if not (g.usagePercent or g.tempC or g.vramTotalBytes) then
        return K.show(
            "device-desktop-analytics",
            "GPU",
            {
                name and K.line(name, 290, 12, K.muted) or nil,
                K.empty("device-desktop-analytics", "This graphics driver does not report usage or temperature."),
            }
        )
    end
    if g.usagePercent then
        K.push(history, g.usagePercent / 100)
    end
    K.show("device-desktop-analytics", "GPU", {
        name and K.line(name, 290, 11, K.muted) or nil,
        K.row(
            {
                g.usagePercent and K.ring(
                    g.usagePercent / 100,
                    92,
                    K.text(K.round(g.usagePercent) .. "%", 20, "on_surface", "bold"),
                    nil,
                    9
                ) or nil,
                K.col({
                    g.tempC and K.row(
                        {
                            K.glyph("temperature", 15, K.muted),
                            K.text(K.round(g.tempC) .. "°C", 16, "on_surface", "bold"),
                        },
                        { gap = 5 }
                    ) or nil,
                    g.vramTotalBytes
                            and g.vramUsedBytes
                            and K.note(K.bytes(g.vramUsedBytes) .. " of " .. K.bytes(g.vramTotalBytes) .. " VRAM", 12)
                        or nil,
                }),
            },
            { gap = 18 }
        ),
        g.usagePercent and K.graph(history, K.accent, 46) or nil,
        g.vramTotalBytes and g.vramUsedBytes and K.bar(g.vramUsedBytes / g.vramTotalBytes, "secondary") or nil,
    })
end

K.run("lspci 2>/dev/null | grep -iE 'vga|3d controller|display'", function(out)
    local l = K.lines(out)[1]
    name = l and (l:match("%[([^%]]+)%]") or l:gsub("^.-: ", ""):gsub("%s*%(rev.*$", "")) or nil
    render()
end)
K.every(2, render)
function update()
    K.tick()
end
