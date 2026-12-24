--!nonstrict
local K = require("./lib/kit.luau")
local max = K.cfg("count", 6)

local function render()
    local list = noctalia.calendarEvents()
    if not list then
        return K.show(
            "calendar-event",
            "Agenda",
            {
                K.empty(
                    "calendar-off",
                    "No calendar yet. Connect one in Noctalia's settings.",
                    "Open settings",
                    function()
                        K.msg("settings-open", "calendar")
                    end
                ),
            }
        )
    end
    local now = noctalia.nowMs()
    local soon = {}
    for _, e in ipairs(list) do
        if e.endMs > now then
            table.insert(soon, e)
        end
    end
    table.sort(soon, function(a, b)
        return a.startMs < b.startMs
    end)
    local out, lastDay = {}, nil
    local today = K.today()
    for i, e in ipairs(soon) do
        if i > max then
            break
        end
        local s = os.date("*t", math.max(now, e.startMs) // 1000)
        local n = K.dayNumber(s.year, s.month, s.day)
        if n ~= lastDay then
            lastDay = n
            table.insert(
                out,
                K.text(
                    n == today and "Today"
                        or n == today + 1 and "Tomorrow"
                        or os.date("%A, %b ", math.max(now, e.startMs) // 1000) .. s.day,
                    11,
                    K.accent,
                    "bold",
                    { key = "day" .. n }
                )
            )
        end
        local live = e.startMs <= now
        local mins = (e.startMs - now) // 60000
        local time = e.allDay and "All day"
            or live and ("Until " .. K.clock(e.endMs // 1000))
            or K.clock(e.startMs // 1000) .. " to " .. K.clock(e.endMs // 1000)
        table.insert(
            out,
            K.tile({
                ui.box({ width = 4, height = 30, radius = 2, fill = e.colorHex ~= "" and e.colorHex or K.accent }),
                K.col(
                    {
                        K.line(e.title, 190, 13, "on_surface", "bold"),
                        K.line(time .. (e.location ~= "" and "  " .. e.location or ""), 190, 11, K.muted),
                    },
                    { gap = 1 }
                ),
                K.space(),
                (live and not e.allDay) and K.badge("now", "tertiary")
                    or (not e.allDay and mins < 60 and mins >= 0) and K.badge(mins .. "m", "error")
                    or nil,
                e.url ~= "" and K.icon("video", function()
                    K.open(e.url)
                end) or nil,
            }, { key = "ev" .. e.id .. e.startMs })
        )
    end
    if #out == 0 then
        out = { K.empty("calendar-smile", "Nothing coming up.") }
    end
    K.show("calendar-event", "Agenda", out, { gap = 6 })
end

K.every(20, render)
function update()
    K.tick()
end
