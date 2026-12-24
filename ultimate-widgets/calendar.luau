--!nonstrict
local K = require("./lib/kit.luau").sized()
local offset, picked = 0, nil
local monday = K.cfg("week_start", "sunday") == "monday"

local function eventsByDay()
    local out = {}
    for _, e in ipairs(noctalia.calendarEvents() or {}) do
        local s = os.date("*t", e.startMs // 1000)
        local first = K.dayNumber(s.year, s.month, s.day)
        local f = os.date("*t", math.max(e.startMs, e.endMs - 1) // 1000)
        for n = first, math.min(first + 60, K.dayNumber(f.year, f.month, f.day)) do
            out[n] = out[n] or {}
            table.insert(out[n], e)
        end
    end
    return out
end

local render
local function go(by)
    offset = by == 0 and 0 or offset + by
    picked = nil
    render()
end

-- A month as rows of cells; `small` drops the event dots and the clicks.
local function month(y, m, today, events, w, h, small)
    local first = K.dayNumber(y, m, 1)
    local length = K.dayNumber(m == 12 and y + 1 or y, m == 12 and 1 or m + 1, 1) - first
    local before = first - K.dayNumber(m == 1 and y - 1 or y, m == 1 and 12 or m - 1, 1)
    local lead = (first + 4 - (monday and 1 or 0)) % 7 -- 1970-01-01 was a Thursday
    local names = monday and { "Mo", "Tu", "We", "Th", "Fr", "Sa", "Su" }
        or { "Su", "Mo", "Tu", "We", "Th", "Fr", "Sa" }
    local cells = {}
    for i, n in ipairs(names) do
        cells[i] = K.cell(small and n:sub(1, 1) or n, w, "center", small and 9 or 11, K.muted, "bold")
    end
    for i = 0, math.ceil((lead + length) / 7) * 7 - 1 do
        local n = first + i - lead
        local d = n - first + 1
        local inside = d >= 1 and d <= length
        if d < 1 then
            d += before
        elseif d > length then
            d -= length
        end
        local isToday, on = n == today, n == picked and not small
        local color = isToday and K.on(K.accent) or inside and "on_surface" or "on_surface/0.3"
        table.insert(
            cells,
            ui.column(
                {
                    key = "d" .. i,
                    width = w,
                    height = h,
                    radius = small and h / 2 or K.r(10),
                    align = "center",
                    justify = "center",
                    gap = 0,
                    fill = isToday and K.accent or on and K.alpha(K.accent, 0.2) or "surface/0",
                    onClick = not small and function()
                        picked = picked ~= n and n or nil
                        render()
                    end or nil,
                },
                small
                        and {
                            K.text(
                                inside and d or "",
                                10,
                                color,
                                isToday and "bold" or "normal",
                                { baseline = "inkCentered" }
                            ),
                        }
                    or {
                        K.text(d, 13, color, isToday and "bold" or "normal"),
                        ui.box({
                            width = 4,
                            height = 4,
                            radius = 2,
                            fill = not events[n] and "surface/0" or isToday and color or "tertiary",
                        }),
                    }
            )
        )
    end
    return K.grid(cells, 7, small and 1 or 3)
end

local function dayName(n, today)
    if n == today then
        return "Today"
    elseif n == today + 1 then
        return "Tomorrow"
    end
    return noctalia.formatTime("{:%a %b %d}", n * 86400 + 43200, "UTC"):gsub(" 0", " ")
end
local function when(e)
    return e.allDay and "all day" or K.clock(e.startMs // 1000)
end
local function strip(e, h)
    return ui.box({ width = 4, height = h, radius = 2, fill = e.colorHex ~= "" and e.colorHex or K.accent })
end
local function event(e, w, key)
    return K.row(
        { strip(e, 18), K.line(e.title, w - 80, 12), K.space(), K.note(when(e)) },
        { key = key, width = w, height = 20 }
    )
end

-- Events from today on, as { day, event }. Each event is listed once.
local function upcoming(events, today, max)
    local out, seen = {}, {}
    for n = today, today + 60 do
        for _, e in ipairs(events[n] or {}) do
            if not seen[e] and (n > today or e.allDay or e.endMs > noctalia.nowMs()) and #out < max then
                table.insert(out, { n, e })
                seen[e] = true
            end
        end
        if #out >= max then
            break
        end
    end
    return out
end

function render()
    local t = os.date("*t")
    local today = K.dayNumber(t.year, t.month, t.day)
    local events = eventsByDay()
    if K.short then
        local nxt = upcoming(events, today, 1)[1]
        local left = K.col({
            K.text(os.date("%A"):upper(), 12, K.accent, "bold"),
            K.text(t.day, 40, "on_surface", "light"),
            K.space(),
            nxt
                    and K.row(
                        {
                            strip(nxt[2], 30),
                            K.col(
                                {
                                    K.line(nxt[2].title, 118, 12, "on_surface", "medium"),
                                    K.note(
                                        (
                                            nxt[1] == today and ""
                                            or dayName(nxt[1], today):gsub("Tomorrow", "Tmrw") .. " "
                                        ) .. when(nxt[2]),
                                        10
                                    ),
                                },
                                { gap = 0 }
                            ),
                        },
                        { gap = 6 }
                    )
                or K.note("No upcoming events", 11),
        }, { key = "left", gap = 0, width = K.size == "small" and K.iw or 134, height = K.ih })
        if K.size == "small" then
            return K.frame({ left })
        end
        return K.frame({
            ui.row(
                { key = "sides", gap = 14 },
                {
                    left,
                    ui.column(
                        { key = "right", width = 160, height = K.ih, justify = "center" },
                        { month(t.year, t.month, today, events, 22, 17, true) }
                    ),
                }
            ),
        })
    end

    local y, m = t.year, t.month + offset
    y += (m - 1) // 12
    m = (m - 1) % 12 + 1
    local title = os.date("%B %Y", os.time({ year = y, month = m, day = 1, hour = 12 }))
    local head = ui.row(
        { key = "head", gap = 6, align = "center", height = 24, width = 308 },
        K.solid({
            K.glyph("calendar-month", 15),
            K.text(title, 13, "on_surface", "bold"),
            K.space(),
            offset ~= 0 and K.btn("Today", function()
                go(0)
            end, { key = "today", variant = "ghost", height = 24 }) or nil,
            K.icon("chevron-left", function()
                go(-1)
            end, { key = "prev" }),
            K.icon("chevron-right", function()
                go(1)
            end, { key = "next" }),
        })
    )
    local wide = K.size == "xlarge"
    local grid = month(y, m, today, events, 41, wide and 36 or 31)
    if not wide then
        local out = { head, grid, K.space() }
        local show = events[picked or today] or {}
        local room = math.min(#show, 2)
        for i = 1, room do
            if i == 2 and #show > 2 then
                table.insert(out, K.note("+" .. (#show - 1) .. " more", 11, { key = "more" }))
            else
                table.insert(out, event(show[i], 308, "e" .. i))
            end
        end
        if room == 0 then
            local diff = (picked or today) - today
            table.insert(
                out,
                K.note(
                    diff == 0 and "Nothing planned today"
                        or diff > 0 and ("In " .. diff .. (diff == 1 and " day" or " days"))
                        or (-diff .. (diff == -1 and " day ago" or " days ago")),
                    11
                )
            )
        end
        return K.frame(out, { gap = 3 })
    end
    local list, rows, last = {}, {}, nil
    if picked then
        for _, e in ipairs(events[picked] or {}) do
            table.insert(list, { picked, e })
        end
    else
        list = upcoming(events, today, 12)
    end
    local used = 28
    for i, it in ipairs(list) do
        local need = it[1] ~= last and 46 or 24
        if used + need > K.ih - (i < #list and 20 or 0) then
            table.insert(rows, K.note("+" .. (#list - i + 1) .. " more", 11, { key = "more" }))
            break
        end
        if it[1] ~= last then
            last = it[1]
            table.insert(rows, K.text(dayName(last, today), 11, K.accent, "bold", { key = "h" .. i }))
        end
        table.insert(rows, event(it[2], 324, "e" .. i))
        used += need
    end
    if #list == 0 then
        rows = { K.empty("calendar-event", picked and "Nothing planned on this day." or "No upcoming events.") }
    end
    table.insert(
        rows,
        1,
        ui.row(
            { key = "side", height = 24, align = "center" },
            { K.text(picked and dayName(picked, today) or "Coming up", 13, "on_surface", "bold") }
        )
    )
    K.frame({
        ui.row(
            { key = "sides", gap = 28 },
            {
                ui.column({ key = "left", width = 308, gap = 4 }, { head, grid }),
                ui.column({ key = "right", width = 324, height = K.ih, gap = 4 }, rows),
            }
        ),
    })
end

K.every(30, render)
function update()
    K.tick()
end
