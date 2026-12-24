--!nonstrict
local K = require("./lib/kit.luau")
K.useChime()
local store = K.store("alarms", { list = {}, ringing = 0, fired = "" })
local render
local DAYS = { daily = "Every day", weekdays = "Weekdays", weekends = "Weekends", once = "Once" }
local NEXT = { daily = "weekdays", weekdays = "weekends", weekends = "once", once = "daily" }

local function add()
    K.ask(
        "New alarm",
        "alarm-plus",
        {
            { key = "time", label = "Time", placeholder = "07:30 or 7:30 pm" },
            { key = "name", label = "Name (optional)", placeholder = "Wake up" },
        },
        function(v)
            local h, m, ap = v.time:lower():match("^%s*(%d%d?):(%d%d)%s*([ap]?)m?%s*$")
            h, m = tonumber(h), tonumber(m)
            if h and ap ~= "" and h >= 1 and h <= 12 then
                h = h % 12 + (ap == "p" and 12 or 0)
            elseif h and ap ~= "" then
                h = nil
            end
            if not h or h > 23 or m > 59 then
                return noctalia.notifyError("Alarm not added", "Write the time like 07:30 or 7:30 pm.")
            end
            table.insert(store.data.list, { h = h, m = m, name = K.trim(v.name), on = true, days = "daily" })
            table.sort(store.data.list, function(a, b)
                return a.h * 60 + a.m < b.h * 60 + b.m
            end)
            store.save()
            render()
        end,
        "Add"
    )
end

local function due(a, wday)
    local weekend = wday == 1 or wday == 7
    return a.on and (a.days == "daily" or a.days == "once" or (a.days == "weekends") == weekend)
end

local function check()
    local d, t = store.data, os.date("*t")
    local stamp = os.date("%Y%m%d%H%M")
    if d.fired ~= stamp then
        for i, a in ipairs(d.list) do
            if a.h == t.hour and a.m == t.min and due(a, t.wday) then
                d.fired, d.ringing = stamp, i
                if a.days == "once" then
                    a.on = false
                end
                store.save()
                noctalia.notify(a.name ~= "" and a.name or "Alarm", K.clock())
                break
            end
        end
    end
    if d.ringing > 0 then
        -- Rings for two minutes at most.
        local a = d.list[d.ringing]
        if not a or (t.hour * 60 + t.min - a.h * 60 - a.m) % 1440 >= 2 then
            d.ringing = 0
            store.save()
        elseif t.sec % 2 == 0 then
            K.chime()
        end
    end
    render()
end

function render()
    local d = store.data
    local rows = {}
    if d.ringing > 0 and d.list[d.ringing] then
        local a = d.list[d.ringing]
        table.insert(
            rows,
            K.box(
                {
                    K.glyph("bell-ringing", 32, "error"),
                    K.text(a.name ~= "" and a.name or "Alarm", 16, "on_surface", "bold"),
                    K.btn("Stop", function()
                        d.ringing = 0
                        store.save()
                        render()
                    end, { variant = "primary" }),
                },
                { align = "center", gap = 8, fill = "error/0.15" }
            )
        )
    end
    for i, a in ipairs(d.list) do
        local time = K.is24() and string.format("%02d:%02d", a.h, a.m)
            or string.format("%d:%02d %s", (a.h + 11) % 12 + 1, a.m, a.h < 12 and "AM" or "PM")
        table.insert(
            rows,
            K.tile({
                K.col(
                    {
                        K.text(time, 22, a.on and K.accent or K.muted, "bold"),
                        a.name ~= "" and K.line(a.name, 100, 11, K.muted) or nil,
                    },
                    { gap = 0 }
                ),
                K.space(),
                K.btn(DAYS[a.days], function()
                    a.days = NEXT[a.days]
                    store.save()
                    render()
                end, { variant = "ghost", height = 26, fontSize = 11 }),
                K.toggle(a.on, function(v)
                    a.on = v
                    store.save()
                    render()
                end),
                K.icon("x", function()
                    table.remove(d.list, i)
                    d.ringing = 0
                    store.save()
                    render()
                end, { width = 24, height = 24, glyphSize = 12 }),
            }, { key = "a" .. i })
        )
    end
    if #rows == 0 then
        rows = {
            K.empty(
                "alarm",
                "No alarms. They ring while you are logged in and the computer is awake.",
                "Add an alarm",
                add
            ),
        }
    end
    K.show("alarm", "Alarms", rows, { gap = 6, right = #d.list > 0 and { K.icon("plus", add) } or nil })
end

store.changed = render
K.every(1, check)
function update()
    K.tick()
end
