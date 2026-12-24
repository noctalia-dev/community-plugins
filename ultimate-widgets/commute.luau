--!nonstrict
local K = require("./lib/kit.luau")
local places = K.cfg("places", {})
local mode = K.cfg("mode", "driving")
local mph = K.cfg("units", "metric") == "imperial"
local store = K.store("commute-places", { found = {} })
local result, job, render = {}, nil, nil
local OSRM = {
    driving = "https://router.project-osrm.org/route/v1/driving/",
    cycling = "https://routing.openstreetmap.de/routed-bike/route/v1/driving/",
    walking = "https://routing.openstreetmap.de/routed-foot/route/v1/driving/",
}

-- "Label=address", "address" or "Label=lat,lon"
local function parse(entry)
    local label, where = entry:match("^%s*([^=]+)=(.+)$")
    where = K.trim(where or entry)
    local lat, lon = where:match("^(-?%d+%.?%d*)%s*,%s*(-?%d+%.?%d*)$")
    return K.trim(label or where),
        where,
        lat and { lat = tonumber(lat), lon = tonumber(lon) } or store.data.found[where]
end

function render()
    local rows = {}
    for i, entry in ipairs(places) do
        local label = parse(entry)
        local r = result[i]
        table.insert(
            rows,
            K.tile(
                {
                    K.glyph("map-pin", 18),
                    K.line(label, 130, 13, "on_surface", "bold"),
                    K.space(),
                    type(r) == "table"
                            and K.col(
                                {
                                    K.text(K.span(r.sec), 15, K.accent, "bold"),
                                    K.note(K.round(r.m / (mph and 1609.34 or 1000), 1) .. (mph and " mi" or " km")),
                                },
                                { gap = 0, align = "end" }
                            )
                        or K.line(r or "Loading...", 110, 11, K.muted),
                },
                {
                    key = "p" .. i,
                    onClick = type(r) == "table"
                            and function()
                                K.open(
                                    string.format(
                                        "https://www.openstreetmap.org/directions?from=%.4f,%.4f&to=%.4f,%.4f",
                                        r.from.lat,
                                        r.from.lon,
                                        r.to.lat,
                                        r.to.lon
                                    )
                                )
                            end
                        or nil,
                }
            )
        )
    end
    if #rows == 0 then
        rows = {
            K.empty(
                "route",
                "Add places in this widget's settings, such as Work=1 Main St, Springfield. Travel time is from your location, without live traffic."
            ),
        }
    else
        table.insert(rows, K.note("Typical time, without live traffic"))
    end
    K.show(mode == "driving" and "car" or mode == "cycling" and "bike" or "walk", "Commute", rows, { gap = 6 })
end

local function route(i, from, to)
    K.get(
        string.format("%s%.4f,%.4f;%.4f,%.4f?overview=false", OSRM[mode], from.lon, from.lat, to.lon, to.lat),
        function(d, e)
            local r = d and d.routes and d.routes[1]
            result[i] = r and { sec = r.duration, m = r.distance, from = from, to = to } or e or "No route"
            render()
        end
    )
end

local function fetch()
    K.location(function(from)
        if not from then
            for i in ipairs(places) do
                result[i] = "Set a location"
            end
            return render()
        end
        for i, entry in ipairs(places) do
            local _, where, at = parse(entry)
            if at then
                route(i, from, at)
            else
                K.get(
                    "https://nominatim.openstreetmap.org/search?format=json&limit=1&q=" .. K.enc(where),
                    function(d, e)
                        if d and d[1] then
                            store.data.found[where] = { lat = tonumber(d[1].lat), lon = tonumber(d[1].lon) }
                            store.save()
                            route(i, from, store.data.found[where])
                        else
                            result[i] = e or "Address not found"
                            render()
                        end
                    end,
                    { headers = { "User-Agent: noctalia-ultimate-widgets/1.0" } }
                )
            end
        end
    end)
end

render()
job = K.every(3600, fetch)
function update()
    K.tick()
end
