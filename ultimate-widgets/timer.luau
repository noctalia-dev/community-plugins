--!nonstrict
local K = require("./lib/kit.luau")
K.useChime()
-- The end time is saved, so a running timer survives a reload.
local store = K.store("timer", { length = 300, left = 300, ends = 0 })
local render

local function set(sec)
    store.data = { length = sec, left = sec, ends = 0 }
    store.save()
    render()
end
local function toggle()
    local d = store.data
    if d.ends > 0 then
        d.left = math.max(0, d.ends - noctalia.nowMs() / 1000)
        d.ends = 0
    else
        if d.left <= 0 then
            d.left = d.length
        end
        d.ends = noctalia.nowMs() / 1000 + d.left
    end
    store.save()
    render()
end
local function adjust(by)
    local d = store.data
    if d.ends > 0 then
        d.ends = math.max(noctalia.nowMs() / 1000 + 1, d.ends + by)
    else
        d.left = math.max(10, d.left + by)
    end
    d.length = math.max(10, d.length + by)
    store.save()
    render()
end
local function custom()
    K.ask1("Timer length", "hourglass", "90, 5:00 or 1:30:00 (a plain number is minutes)", nil, function(v)
        local total
        if v:match("^%d+%.?%d*$") then
            total = tonumber(v) * 60
        elseif v:match("^%d+:%d%d$") or v:match("^%d+:%d%d:%d%d$") then
            total = 0
            for n in v:gmatch("%d+") do
                total = total * 60 + tonumber(n)
            end
        end
        if total and total > 0 and total <= 360000 then
            set(math.floor(total))
        else
            noctalia.notifyError("Not a timer length", v)
        end
    end, "Set")
end

function render()
    local d = store.data
    local running = d.ends > 0
    local left = running and d.ends - noctalia.nowMs() / 1000 or d.left
    if running and left <= 0 then
        d.ends, d.left, left, running = 0, 0, 0, false
        store.save()
        K.chime()
        noctalia.notify("Time's up", K.span(d.length) .. " timer finished")
    end
    local center = K.col(
        {
            K.text(K.hms(math.ceil(left)), 34, "on_surface", "bold"),
            K.note(running and "running" or left <= 0 and "done" or "ready"),
        },
        { gap = 0, align = "center" }
    )
    local presets = {}
    for _, m in ipairs({ 1, 3, 5, 10, 25, 60 }) do
        table.insert(presets, { m * 60, m .. "m" })
    end
    K.show("hourglass", "Timer", {
        K.row(
            { K.ring(left / math.max(1, d.length), 170, center, left < 10 and running and "error" or K.accent, 10) },
            { justify = "center" }
        ),
        K.row(
            {
                K.btn("-1m", function()
                    adjust(-60)
                end),
                K.icon("refresh", function()
                    set(d.length)
                end, { variant = "secondary", width = 40, height = 40 }),
                K.icon(
                    running and "player-pause" or "player-play",
                    toggle,
                    { variant = "primary", width = 52, height = 52, glyphSize = 22 }
                ),
                K.icon("keyboard", custom, { variant = "secondary", width = 40, height = 40 }),
                K.btn("+1m", function()
                    adjust(60)
                end),
            },
            { justify = "center" }
        ),
        K.chips(presets, d.length, set, { grow = true }),
    })
end

store.changed = render
K.every(0.5, function()
    if store.data.ends > 0 then
        render()
    end
end)
render()
function update()
    K.tick()
end
