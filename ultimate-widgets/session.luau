--!nonstrict
local K = require("./lib/kit.luau")
local armed, at
local ACTIONS = {
    { "lock", "Lock", "lock" },
    { "suspend", "Sleep", "zzz" },
    { "logout", "Log out", "logout", true },
    { "reboot", "Restart", "refresh", true },
    { "shutdown", "Shut down", "power", true },
}

local function render()
    local cells = {}
    for i, a in ipairs(ACTIONS) do
        local hot = armed == a[1]
        cells[i] = ui.column(
            {
                key = a[1],
                width = 56,
                height = 64,
                radius = K.r(12),
                align = "center",
                justify = "center",
                gap = 5,
                fill = hot and "error" or K.soft,
                onClick = function()
                    if a[4] and not hot then
                        armed, at = a[1], os.time()
                        return render()
                    end
                    armed = nil
                    render()
                    K.msg("session", a[1])
                end,
            },
            {
                K.glyph(a[3], 22, hot and "on_error" or a[4] and "error" or K.accent),
                K.text(hot and "Sure?" or a[2], 10, hot and "on_error" or "on_surface", hot and "bold" or "normal"),
            }
        )
    end
    K.show("power", "Session", { K.row(cells, { gap = 5 }) })
end

render()
K.every(1, function()
    if armed and os.time() - at >= 4 then
        armed = nil
        render()
    end
end)
function update()
    K.tick()
end
