--!nonstrict
local K = require("./lib/kit.luau")
local data, err, job
local LEVELS = {
    { 50, "Good", "#4caf50" },
    { 100, "Moderate", "#fbc02d" },
    { 150, "Unhealthy for some", "#fb8c00" },
    { 200, "Unhealthy", "#e53935" },
    { 300, "Very unhealthy", "#8e24aa" },
    { math.huge, "Hazardous", "#7e0023" },
}
local PARTS =
    { { "pm2_5", "PM2.5", 15 }, { "pm10", "PM10", 45 }, { "ozone", "Ozone", 100 }, { "nitrogen_dioxide", "NO2", 25 } }

local function render()
    if not data then
        return K.show("lungs", "Air Quality", { K.empty("wind", err or "Loading...") })
    end
    local aqi = data.us_aqi or 0
    local level
    for _, l in ipairs(LEVELS) do
        if aqi <= l[1] then
            level = l
            break
        end
    end
    local rows = {}
    for _, p in ipairs(PARTS) do
        local v = data[p[1]] or 0
        -- The bar is full at twice the WHO daily guideline.
        table.insert(
            rows,
            K.row(
                {
                    K.cell(p[2], 48, "start", 12, K.muted),
                    K.bar(v / (p[3] * 2), v > p[3] and "error" or K.accent, { width = 160 }),
                    K.space(),
                    K.text(K.round(v), 12, "on_surface", "bold"),
                    K.note("µg/m³", 10),
                },
                { key = p[1] }
            )
        )
    end
    K.show("lungs", "Air Quality", {
        K.row(
            {
                K.ring(aqi / 300, 86, K.text(aqi, 26, "on_surface", "bold"), level[3], 9),
                K.col(
                    {
                        K.text(level[2], 16, level[3], "bold", { maxWidth = 180, maxLines = 2 }),
                        K.note("US air quality index"),
                    },
                    { gap = 2 }
                ),
            },
            { gap = 14 }
        ),
        K.col(rows, { gap = 7 }),
    })
end

local function fetch()
    K.location(function(l)
        if not l then
            err = "Set a location in Noctalia's settings first."
            return render()
        end
        K.get(
            string.format(
                "https://air-quality-api.open-meteo.com/v1/air-quality?latitude=%.2f&longitude=%.2f&current=us_aqi,pm2_5,pm10,ozone,nitrogen_dioxide",
                l.lat,
                l.lon
            ),
            function(d, e)
                if d and d.current then
                    data = d.current
                else
                    err = e
                    if job then
                        job.soon(60)
                    end
                end
                render()
            end
        )
    end)
end

render()
job = K.every(1800, fetch)
function update()
    K.tick()
end
