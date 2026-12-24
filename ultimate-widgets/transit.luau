--!nonstrict
local K = require("./lib/kit.luau")
local stopName, max = K.cfg("stop", ""), K.cfg("count", 6)
local stop, list, err, job
local GLYPH = {
    BUS = "bus",
    COACH = "bus",
    TRAM = "train",
    SUBWAY = "train",
    SUBURBAN = "train",
    FERRY = "ship",
    AIRPLANE = "plane",
}

local function render()
    if stopName == "" then
        return K.show(
            "bus-stop",
            "Departures",
            { K.empty("bus-stop", "Set a stop in this widget's settings, with its city: Alexanderplatz Berlin.") }
        )
    end
    local rows, now = {}, os.time()
    for i, s in ipairs(list or {}) do
        local t = K.iso(s.place.departure or s.place.scheduledDeparture)
        if t and t >= now - 30 and #rows < max then
            local late = math.floor((t - (K.iso(s.place.scheduledDeparture) or t)) / 60)
            local mins = (t - now) // 60
            local off = s.cancelled or s.place.cancelled
            table.insert(
                rows,
                K.tile({
                    K.glyph(GLYPH[s.mode] or "train", 17),
                    K.badge(s.routeShortName and s.routeShortName ~= "" and s.routeShortName or s.displayName or "?"),
                    K.line(s.headsign or "", 120, 12),
                    K.space(),
                    off and K.badge("cancelled", "error")
                        or K.col(
                            {
                                K.text(
                                    mins < 1 and "now" or mins < 60 and mins .. " min" or K.clock(t),
                                    13,
                                    "on_surface",
                                    "bold"
                                ),
                                late > 0 and K.text("+" .. late .. " late", 10, "error") or nil,
                            },
                            { gap = 0, align = "end" }
                        ),
                }, { key = "d" .. i })
            )
        end
    end
    if #rows == 0 then
        rows = { K.empty("bus-stop", err or list and "No departures soon." or "Loading...") }
    end
    K.show("bus-stop", stop and stop.name or "Departures", rows, { gap = 6 })
end

local function fail(e)
    err = e
    if job then
        job.soon(60)
    end
    render()
end
local function departures()
    K.get("https://api.transitous.org/api/v1/stoptimes?n=" .. (max + 4) .. "&stopId=" .. K.enc(stop.id), function(d, e)
        if d then
            list, err = d.stopTimes or {}, nil
            render()
        else
            fail(e)
        end
    end)
end
local function fetch()
    if stopName == "" then
        return
    end
    if stop then
        return departures()
    end
    K.get("https://api.transitous.org/api/v1/geocode?text=" .. K.enc(stopName), function(d, e)
        for _, p in ipairs(d or {}) do
            if p.type == "STOP" then
                stop = { id = p.id, name = p.name }
                return departures()
            end
        end
        fail(e or "No stop found with that name.")
    end)
end

render()
job = K.every(60, fetch)
K.every(15, render)
function update()
    K.tick()
end
