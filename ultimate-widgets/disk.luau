--!nonstrict
local K = require("./lib/kit.luau")
local only = K.cfg("paths", {})

local function render()
    local rows, paths = {}, {}
    if #only > 0 then
        paths = only
    else
        for _, m in ipairs(noctalia.diskMounts()) do
            table.insert(paths, m.path)
        end
    end
    for i, path in ipairs(paths) do
        local d = noctalia.diskStats(path)
        if d and #rows < 8 then
            local full = d.usagePercent
            local color = full >= 90 and "error" or full >= 75 and "tertiary" or K.accent
            table.insert(
                rows,
                K.box({
                    K.row({
                        K.glyph(path == "/" and "server" or path:find("home") and "home" or "database", 16, color),
                        K.line(path == "/" and "System" or path, 130, 13, "on_surface", "bold"),
                        K.space(),
                        K.text(K.round(full) .. "%", 13, color, "bold"),
                    }),
                    K.bar(full / 100, color, { height = 8, radius = K.r(4) }),
                    K.row({ K.note(K.bytes(d.availableBytes) .. " free"), K.space(), K.note(K.bytes(d.totalBytes)) }),
                }, {
                    key = path,
                    onClick = function()
                        K.run({ "xdg-open", noctalia.expandPath(path) })
                    end,
                })
            )
        end
    end
    if #rows == 0 then
        rows = { K.empty("database", "No disks found.") }
    end
    K.show("database", "Storage", rows, { gap = 6 })
end

K.every(15, render)
function update()
    K.tick()
end
