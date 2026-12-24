--!nonstrict
local K = require("./lib/kit.luau")
local url, key, kind = (K.cfg("url", ""):gsub("/+$", "")), K.cfg("key", ""), K.cfg("kind", "moonraker")
local s, err, job, render = nil, nil, nil, nil
local HEAD = key ~= "" and { "X-Api-Key: " .. key } or nil

function render()
    if url == "" then
        return K.show(
            "cube-3d-sphere",
            "3D Printer",
            {
                K.empty(
                    "cube-3d-sphere",
                    "Add the address of your Klipper (Moonraker) or OctoPrint printer in this widget's settings."
                ),
            }
        )
    end
    if not s then
        return K.show("cube-3d-sphere", "3D Printer", { K.empty("cube-3d-sphere", err or "Connecting...") })
    end
    local function temp(glyph, name, now, want)
        return K.tile(
            {
                K.glyph(glyph, 18, want > 0 and "error" or K.muted),
                K.col(
                    {
                        K.note(name, 10),
                        K.text(
                            K.round(now) .. "°" .. (want > 0 and " / " .. K.round(want) .. "°" or ""),
                            13,
                            "on_surface",
                            "bold"
                        ),
                    },
                    { gap = 0 }
                ),
            },
            { flexGrow = 1 }
        )
    end
    K.show("cube-3d-sphere", "3D Printer", {
        K.row(
            {
                K.ring(s.progress, 86, K.round(s.progress * 100) .. "%", nil, 8),
                K.col(
                    {
                        K.text(s.state, 16, "on_surface", "bold"),
                        s.file ~= "" and K.line(s.file, 190, 11, K.muted) or nil,
                        s.left and K.note(K.span(s.left) .. " left", 12) or nil,
                    },
                    { gap = 2 }
                ),
            },
            { gap = 14 }
        ),
        K.row({ temp("flame", "Nozzle", s.nozzle, s.nozzleWant), temp("square", "Bed", s.bed, s.bedWant) }),
    }, { right = { K.icon("external-link", function()
        K.open(url)
    end) } })
end
local function fail(e)
    err, s = e, nil
    render()
end
render()
job = K.every(5, function()
    if url == "" then
        return
    end
    if kind == "moonraker" then
        K.get(url .. "/printer/objects/query?print_stats&virtual_sdcard&extruder&heater_bed", function(d, e)
            local x = d and d.result and d.result.status
            if not x then
                return fail(e or "Unexpected answer")
            end
            local p, done = x.virtual_sdcard and x.virtual_sdcard.progress or 0, x.print_stats.print_duration or 0
            local ex, bed = x.extruder or {}, x.heater_bed or {}
            s = {
                state = (x.print_stats.state:gsub("^%l", string.upper)),
                file = x.print_stats.filename or "",
                progress = p,
                left = x.print_stats.state == "printing" and p > 0.01 and done / p - done or nil,
                nozzle = ex.temperature or 0,
                nozzleWant = ex.target or 0,
                bed = bed.temperature or 0,
                bedWant = bed.target or 0,
            }
            render()
        end, { headers = HEAD })
    else
        K.get(url .. "/api/job", function(d, e)
            if not d then
                return fail(e)
            end
            K.get(url .. "/api/printer?exclude=sd", function(t)
                local a = t and t.temperature or {}
                local n, b = a.tool0 or {}, a.bed or {}
                s = {
                    state = d.state or "Offline",
                    file = d.job and d.job.file and d.job.file.name or "",
                    progress = (d.progress and d.progress.completion or 0) / 100,
                    left = d.progress and d.progress.printTimeLeft or nil,
                    nozzle = n.actual or 0,
                    nozzleWant = n.target or 0,
                    bed = b.actual or 0,
                    bedWant = b.target or 0,
                }
                render()
            end, { headers = HEAD })
        end, { headers = HEAD })
    end
end)
function update()
    K.tick()
end
