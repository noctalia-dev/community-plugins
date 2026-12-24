--!nonstrict
local K = require("./lib/kit.luau")
local GLYPH = {
    mouse = "mouse",
    keyboard = "keyboard",
    headset = "headphones",
    headphones = "headphones",
    ["gaming-input"] = "device-gamepad-2",
    phone = "device-mobile",
    tablet = "device-tablet",
    touchpad = "hand-finger",
}
local LEVEL = { full = 100, high = 80, normal = 55, low = 20, critical = 5 }

local function refresh()
    K.run("LC_ALL=C upower -d", function(out)
        local list, cur, first = {}, nil, false
        for _, l in ipairs(K.lines(out)) do
            if l:sub(1, 7) == "Device:" then
                cur = { path = l }
                first = true
                if l:find("DisplayDevice", 1, true) or l:find("line_power", 1, true) then
                    cur = nil
                else
                    table.insert(list, cur)
                end
            elseif l:sub(1, 7) == "Daemon:" then
                cur = nil
            elseif cur then
                local key, value = l:match("^%s+([%a%-]+[%a%- ]*):%s+(.-)%s*$")
                if key then
                    cur[key] = value
                elseif not cur.kind then
                    cur.kind = l:match("^%s+([%a%-]+)$")
                end
            end
        end
        local rows = {}
        for _, d in ipairs(list) do
            if d["power supply"] ~= "yes" then
                -- Some devices only report a rough level, and their percentage is made up.
                local rough = (d.percentage or ""):find("ignored", 1, true) ~= nil
                local pct = tonumber((d.percentage or ""):match("%d+"))
                local level = d["battery-level"]
                if rough then
                    pct = LEVEL[level or ""]
                end
                local full, charging = d.state == "fully-charged", d.state == "charging"
                if full then
                    pct = 100
                end
                local color = not pct and K.muted or pct <= 20 and "error" or charging and "tertiary" or K.accent
                table.insert(
                    rows,
                    K.tile(
                        {
                            K.ring(
                                (pct or 0) / 100,
                                46,
                                K.glyph(GLYPH[d.kind or ""] or "battery-3", 20, color),
                                color,
                                4
                            ),
                            K.col(
                                {
                                    K.line(d.model or d.kind or "Device", 160, 13, "on_surface", "bold"),
                                    K.note(
                                        full and "Full"
                                            or charging and "Charging"
                                            or rough and level ~= "unknown" and level
                                            or "On battery"
                                    ),
                                },
                                { gap = 1 }
                            ),
                            K.space(),
                            K.text(pct and (rough and not full and "~" or "") .. pct .. "%" or "?", 16, color, "bold"),
                        },
                        { key = d.path, gap = 12 }
                    )
                )
            end
        end
        if #rows == 0 then
            rows = {
                K.empty(
                    "battery-3",
                    K.has("upower") and "No wireless devices report a battery." or "This widget needs upower."
                ),
            }
        end
        K.show("battery-3", "Device Batteries", rows, { gap = 6 })
    end)
end
K.every(60, refresh)
function update()
    K.tick()
end
