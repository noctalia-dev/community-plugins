--!nonstrict
local K = require("./lib/kit.luau")
local store = K.store("stopwatch", { started = 0, total = 0, laps = {} })
local job, render

local function now()
    return noctalia.nowMs() / 1000
end
local function elapsed()
    local d = store.data
    return d.total + (d.started > 0 and now() - d.started or 0)
end
local function fmt(s)
    return K.hms(s) .. string.format(".%d", math.floor(s * 10) % 10)
end
local function done()
    store.save()
    job.set(store.data.started > 0 and 0.1 or 5)
    render()
end

function render()
    local d = store.data
    local t, running = elapsed(), d.started > 0
    local best, worst
    local splits = {}
    for i, at in ipairs(d.laps) do
        splits[i] = at - (d.laps[i - 1] or 0)
        if not best or splits[i] < splits[best] then
            best = i
        end
        if not worst or splits[i] > splits[worst] then
            worst = i
        end
    end
    local rows = {}
    for i = #d.laps, math.max(1, #d.laps - 4), -1 do
        local color = #splits > 1 and (i == best and "tertiary" or i == worst and "error") or "on_surface"
        table.insert(
            rows,
            K.row(
                {
                    K.note("Lap " .. i, 12),
                    K.space(),
                    K.text(fmt(splits[i]), 13, color, "medium"),
                    K.cell(fmt(d.laps[i]), 70, "end", 11, K.muted),
                },
                { key = "lap" .. i }
            )
        )
    end
    K.show("stopwatch", "Stopwatch", {
        K.text(fmt(t), 44, running and K.accent or "on_surface", "bold", { textAlign = "center" }),
        K.row({
            K.icon("refresh", function()
                store.data = { started = 0, total = 0, laps = {} }
                done()
            end, { variant = "secondary", width = 40, height = 40, enabled = t > 0 }),
            K.icon(running and "player-pause" or "player-play", function()
                if running then
                    d.total = elapsed()
                    d.started = 0
                else
                    d.started = now()
                end
                done()
            end, { variant = "primary", width = 52, height = 52, glyphSize = 22 }),
            K.icon("flag", function()
                table.insert(d.laps, elapsed())
                done()
            end, { variant = "secondary", width = 40, height = 40, enabled = running }),
        }, { justify = "center" }),
        #rows > 0 and K.col(rows, { gap = 4 }) or nil,
    })
end

store.changed = function()
    job.set(store.data.started > 0 and 0.1 or 5)
    render()
end
job = K.every(store.data.started > 0 and 0.1 or 5, function()
    render()
end)
function update()
    K.tick()
end
