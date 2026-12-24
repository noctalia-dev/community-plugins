--!nonstrict
local K = require("./lib/kit.luau")
local host, os_, kernel = "", "", (noctalia.readFile("/proc/sys/kernel/osrelease") or ""):gsub("%s", "")
host = (noctalia.readFile("/proc/sys/kernel/hostname") or ""):gsub("%s", "")
os_ = (noctalia.readFile("/etc/os-release") or ""):match('PRETTY_NAME="?([^"\n]+)') or "Linux"

local function render()
    local up = tonumber((noctalia.readFile("/proc/uptime") or "0"):match("^[%d.]+")) or 0
    local parts = { { up // 86400, "days" }, { up % 86400 // 3600, "hours" }, { up % 3600 // 60, "min" } }
    local cells = {}
    for i, p in ipairs(parts) do
        cells[i] = K.box(
            { K.text(p[1], 28, i == 1 and K.accent or "on_surface", "bold"), K.note(p[2]) },
            { width = 94, align = "center", gap = 0 }
        )
    end
    local function info(glyph, text)
        return K.row({ K.glyph(glyph, 15, K.muted), K.line(text, 270, 12) }, { key = glyph })
    end
    K.show(
        "arrow-big-up-lines",
        "Uptime",
        {
            K.row(cells, { gap = 9 }),
            K.col({
                info("device-desktop", host),
                info("versions", os_),
                info("terminal-2", "Linux " .. kernel),
                info(
                    "clock-play",
                    "Up since "
                        .. os.date("%a, %b %d ", os.time() - math.floor(up))
                        .. K.clock(os.time() - math.floor(up))
                ),
            }),
        }
    )
end

K.every(20, render)
function update()
    K.tick()
end
