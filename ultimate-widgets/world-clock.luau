--!nonstrict
local K = require("./lib/kit.luau")
local zones = K.cfg("zones", {})

local function render()
    local now = os.time()
    local here = K.today()
    local rows = {}
    for i, entry in ipairs(zones) do
        -- "Zone" or "Zone=Label"
        local zone, label = entry:match("^%s*([^=]+)%s*=%s*(.+)$")
        zone = K.trim(zone or entry)
        if zone ~= "" and noctalia.isValidTimezone(zone) then
            local y, mo, d, h, m =
                noctalia.formatTime("{:%Y-%m-%d-%H-%M}", now, zone):match("(%d+)-(%d+)-(%d+)-(%d+)-(%d+)")
            h, m = tonumber(h), tonumber(m)
            local local_ = os.date("*t", now)
            local dayShift = K.dayNumber(tonumber(y), tonumber(mo), tonumber(d)) - here
            local diff = (dayShift * 24 + h - local_.hour) + (m - local_.min) / 60
            local when = dayShift == 0 and "Today" or dayShift == 1 and "Tomorrow" or "Yesterday"
            local off = diff == 0 and "same time" or string.format("%+gh", K.round(diff, 2))
            local day = h >= 6 and h < 18
            local time = K.is24() and string.format("%02d:%02d", h, m)
                or string.format("%d:%02d %s", (h + 11) % 12 + 1, m, h < 12 and "AM" or "PM")
            table.insert(
                rows,
                K.tile({
                    K.glyph(day and "sun" or "moon", 18, day and "tertiary" or "secondary"),
                    K.col(
                        {
                            K.line(label or zone:match("([^/]+)$"):gsub("_", " "), 140, 13, "on_surface", "bold"),
                            K.note(when .. ", " .. off),
                        },
                        { gap = 0 }
                    ),
                    K.space(),
                    K.text(time, 20, K.accent, "bold"),
                }, { key = "z" .. i })
            )
        else
            table.insert(
                rows,
                K.tile(
                    { K.glyph("alert-circle", 16, "error"), K.line("Unknown timezone: " .. zone, 240, 12) },
                    { key = "z" .. i }
                )
            )
        end
    end
    if #rows == 0 then
        rows = { K.empty("world", "Add timezones in this widget's settings, such as Europe/Paris.") }
    end
    K.show("world", "World Clock", rows, { gap = 6 })
end

K.every(5, render)
function update()
    K.tick()
end
