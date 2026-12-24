--!nonstrict
-- Reads the forecast Noctalia already downloads for its own weather widget.
local K = require("./lib/kit.luau").sized()
local CODES = {
    { 0, "Clear", "sun" },
    { 1, "Mostly clear", "sun" },
    { 2, "Partly cloudy", "cloud" },
    { 3, "Overcast", "cloud" },
    { 48, "Fog", "mist" },
    { 57, "Drizzle", "cloud-rain" },
    { 67, "Rain", "cloud-rain" },
    { 77, "Snow", "cloud-snow" },
    { 82, "Showers", "cloud-rain" },
    { 86, "Snow showers", "cloud-snow" },
    { 99, "Thunderstorm", "cloud-storm" },
}
local function look(code, night)
    for _, c in ipairs(CODES) do
        if code <= c[1] then
            return c[2], night and c[3] == "sun" and "moon" or c[3]
        end
    end
    return "Unknown", "cloud"
end
local WIND = { "N", "NE", "E", "SE", "S", "SW", "W", "NW" }

local function hours(temp, tall)
    local hourly = (K.cacheFile("forecast.json") or {}).hourly
    local cells, now = {}, os.date("%Y-%m-%dT%H:00")
    for i, t in ipairs(hourly and hourly.time or {}) do
        if #cells == 6 then
            break
        end
        if t >= now and i % 2 == (tonumber(now:sub(12, 13)) + 1) % 2 then
            local h = tonumber(t:sub(12, 13))
            local _, g = look(hourly.weather_code[i], hourly.is_day and hourly.is_day[i] == 0)
            local rain = hourly.precipitation_probability and hourly.precipitation_probability[i] or 0
            table.insert(
                cells,
                ui.column({ key = t, width = 47, align = "center", gap = 2 }, {
                    K.note(
                        #cells == 0 and "Now"
                            or K.is24() and string.format("%02d", h)
                            or ((h + 11) % 12 + 1) .. (h < 12 and "a" or "p"),
                        10
                    ),
                    K.glyph(g, 17, "on_surface"),
                    K.text(temp(hourly.temperature_2m[i]), 12, "on_surface", "bold"),
                    tall and K.text(rain .. "%", 9, rain >= 20 and "secondary" or "on_surface/0.3", "bold")
                        or ui.spacer({}),
                })
            )
        end
    end
    return #cells > 0 and K.tile(cells, { key = "hours", width = 308, justify = "center", gap = 1, padding = 6 }) or nil
end

local function forecast(list, temp, room, track)
    local rows, lo, hi = {}, math.huge, -math.huge
    for _, d in ipairs(list) do
        lo, hi = math.min(lo, d.temperature_min_c), math.max(hi, d.temperature_max_c)
    end
    for i, d in ipairs(list) do
        local y, m, dd = d.date_iso:match("(%d+)-(%d+)-(%d+)")
        local _, g = look(d.weather_code)
        local span = math.max(1, hi - lo)
        local from, width =
            (d.temperature_min_c - lo) / span * track,
            math.max(8, (d.temperature_max_c - d.temperature_min_c) / span * track)
        rows[i] = K.row({
            K.cell(
                d.date_iso == os.date("%Y-%m-%d") and "Today"
                    or os.date("%a", os.time({ year = y, month = m, day = dd, hour = 12 })),
                44,
                "start",
                12,
                "on_surface",
                "medium"
            ),
            K.glyph(g, 17),
            K.cell(temp(d.temperature_min_c), 34, "end", 12, K.muted),
            ui.row({ width = track, height = 6, radius = 3, fill = "on_surface/0.1", align = "center" }, {
                ui.box({
                    width = width,
                    height = 6,
                    radius = 3,
                    fill = K.accent,
                    translateX = math.min(from, track - width),
                }),
            }),
            K.cell(temp(d.temperature_max_c), 34, "start", 12, "on_surface", "bold"),
        }, { key = d.date_iso, gap = 8 })
    end
    return ui.column({ key = "days", height = room, justify = "space_between" }, rows)
end

local function render()
    local unit = K.cfg("units", "auto")
    if unit == "auto" then
        unit = noctalia.getSetting("weather.unit") or "metric"
    end
    local metric = unit ~= "imperial"
    local function temp(c)
        return K.round(metric and c or c * 1.8 + 32) .. "°"
    end
    local data = K.cacheFile("weather.json")
    local snap = data and data.snapshot
    if not snap or not snap.current then
        return K.frame({
            K.empty(
                "cloud-off",
                K.size == "small" and "No weather yet."
                    or "No weather yet. Turn on weather and set a location in Noctalia's settings.",
                K.size == "small" and "Set up" or "Open settings",
                function()
                    K.msg("settings-open", "location")
                end
            ),
        })
    end
    local c = snap.current
    local label, glyph = look(c.weather_code, not c.is_day)
    local place = "Weather"
    if K.cfg("show_place", true) then
        K.location(function(l)
            if l and l.name ~= "" then
                place = l.name:match("^[^,]+")
            end
        end)
    end
    local list, today = {}, os.date("%Y-%m-%d")
    for _, d in ipairs(snap.forecast_days or {}) do
        if d.date_iso >= today and #list < 7 then
            table.insert(list, d)
        end
    end
    local range = list[1] and "H:" .. temp(list[1].temperature_max_c) .. "  L:" .. temp(list[1].temperature_min_c) or ""

    if K.size == "small" then
        return K.frame({
            K.line(place, K.iw, 13, "on_surface", "bold"),
            K.row(
                { K.text(temp(c.temperature_c), 38, "on_surface", "light"), K.space(), K.glyph(glyph, 34) },
                { gap = 4 }
            ),
            K.space(),
            K.line(label, K.iw, 12, "on_surface", "medium"),
            K.note(range),
        }, { gap = 2 })
    end
    local top = K.row(
        {
            K.glyph(glyph, 40),
            K.text(temp(c.temperature_c), 34, "on_surface", "bold"),
            K.space(),
            K.col(
                { K.line(place, 170, 13, "on_surface", "bold"), K.line(label .. "  ·  " .. range, 190, 11, K.muted) },
                { gap = 1, align = "end" }
            ),
        },
        { key = "top", gap = 10, width = 308, height = 46 }
    )
    if K.size == "medium" then
        return K.frame({ top, K.space(), hours(temp) }, { gap = 4 })
    end
    if K.size == "large" then
        while #list > 5 do
            table.remove(list)
        end
        return K.frame({ top, hours(temp, true), K.space(), forecast(list, temp, 146, 148) }, { gap = 8 })
    end
    local function detail(g, name, value)
        return K.tile(
            {
                K.glyph(g, 20),
                K.col({ K.note(name, 10), K.text(value, 13, "on_surface", "bold", { maxLines = 1 }) }, { gap = 0 }),
            },
            { key = name, width = 150, height = 66, padding = 10 }
        )
    end
    K.frame({
        ui.row({ key = "sides", gap = 28 }, {
            ui.column(
                { key = "left", width = 308, height = K.ih, justify = "space_between" },
                K.solid({
                    top,
                    hours(temp, true),
                    K.grid({
                        detail("temperature", "Feels like", temp(c.apparent_temperature_c)),
                        detail("droplet", "Humidity", K.round(c.relative_humidity_percent) .. "%"),
                        detail(
                            "wind",
                            "Wind",
                            K.round(metric and c.wind_speed_kmh or c.wind_speed_kmh * 0.6214)
                                .. (metric and " km/h " or " mph ")
                                .. WIND[math.floor(c.wind_direction_deg / 45 + 0.5) % 8 + 1]
                        ),
                        detail("uv-index", "UV index", c.uv_index and tostring(K.round(c.uv_index)) or "–"),
                    }, 2, 8),
                })
            ),
            ui.column({ key = "right", width = 324 }, { forecast(list, temp, K.ih, 164) }),
        }),
    })
end

K.every(60, render)
function update()
    K.tick()
end
