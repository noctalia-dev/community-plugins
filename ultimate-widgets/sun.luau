--!nonstrict
local K = require("./lib/kit.luau")
local W, H = 280, 120

local function secs(iso)
    local h, m = iso:match("T(%d+):(%d+)")
    return tonumber(h) * 3600 + tonumber(m) * 60
end

local function render()
    local data = K.cacheFile("weather.json")
    local today, tomorrow
    for i, d in ipairs(data and data.snapshot and data.snapshot.forecast_days or {}) do
        if d.date_iso == os.date("%Y-%m-%d") then
            today, tomorrow = d, data.snapshot.forecast_days[i + 1]
        end
    end
    if not today then
        return K.show("sunrise", "Sun", { K.empty("sun-off", "Sunrise and sunset need Noctalia's weather to be on.") })
    end
    local t = os.date("*t")
    local now, rise, set = t.hour * 3600 + t.min * 60 + t.sec, secs(today.sunrise_iso), secs(today.sunset_iso)
    local p = (now - rise) / (set - rise)
    local up = p >= 0 and p <= 1
    local layers = {}
    local N = 40
    for i = 0, N do
        local a = math.pi * (1 - i / N)
        table.insert(
            layers,
            ui.box({
                key = "a" .. i,
                width = 4,
                height = 4,
                radius = 2,
                fill = (up and i / N <= p) and K.accent or "on_surface/0.15",
                translateX = math.cos(a) * (W / 2 - 16),
                translateY = H / 2 - 10 - math.sin(a) * (H - 26),
            })
        )
    end
    table.insert(
        layers,
        ui.box({ key = "horizon", width = W, height = 1, fill = "on_surface/0.2", translateY = H / 2 - 6 })
    )
    if up then
        local a = math.pi * (1 - p)
        table.insert(
            layers,
            ui.glyph({
                key = "sun",
                name = "sun-filled",
                size = 28,
                color = "tertiary",
                translateX = math.cos(a) * (W / 2 - 16),
                translateY = H / 2 - 10 - math.sin(a) * (H - 26),
            })
        )
    else
        table.insert(layers, ui.glyph({ key = "sun", name = "moon-stars", size = 28, color = "secondary" }))
    end
    local function clock(s)
        return K.clock(os.time({ year = t.year, month = t.month, day = t.day, hour = s // 3600, min = s % 3600 // 60 }))
    end
    local nextText
    if now < rise then
        nextText = "Sunrise in " .. K.span(rise - now)
    elseif now < set then
        nextText = "Sunset in " .. K.span(set - now)
    else
        nextText = "Sunrise in " .. K.span(86400 - now + (tomorrow and secs(tomorrow.sunrise_iso) or rise))
    end
    K.show(up and "sun" or "moon", nextText, {
        K.stack(W, H, layers, { clip = true }),
        K.row({
            K.row({
                K.glyph("sunrise", 20, "tertiary"),
                K.col({ K.note("Sunrise"), K.text(clock(rise), 14, "on_surface", "bold") }, { gap = 0 }),
            }),
            K.col(
                { K.note("Daylight"), K.text(K.span(set - rise), 14, "on_surface", "bold") },
                { gap = 0, align = "center" }
            ),
            K.row({
                K.glyph("sunset", 20, "tertiary"),
                K.col({ K.note("Sunset"), K.text(clock(set), 14, "on_surface", "bold") }, { gap = 0 }),
            }),
        }, { justify = "space_between" }),
    })
end

K.every(30, render)
function update()
    K.tick()
end
