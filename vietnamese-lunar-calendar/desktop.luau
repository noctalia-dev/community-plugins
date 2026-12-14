--!nonstrict
-- Desktop widget (clean style): minimal month grid, filled "pill" for today,
-- dimmed neighbouring-month days, lunar date only on key days (1st, 15th,
-- festivals) so the grid stays calm. Events show as tiny dots.

local lunar = require("./lunar.luau")
local store = require("./store.luau")

local PANEL_ID = "notoxus/vietnamese-lunar-calendar:calendar"

local WEEKDAYS = {
    noctalia.tr("weekdays.t2"), noctalia.tr("weekdays.t3"), noctalia.tr("weekdays.t4"),
    noctalia.tr("weekdays.t5"), noctalia.tr("weekdays.t6"), noctalia.tr("weekdays.t7"),
    noctalia.tr("weekdays.cn"),
}
local MONTH_NAMES = {}
for i = 1, 12 do
    MONTH_NAMES[i] = noctalia.tr("months.m" .. i)
end

local viewMonth = tonumber(noctalia.formatTime("%m"))
local viewYear = tonumber(noctalia.formatTime("%Y"))
local data = noctalia.state.get("calendar")

local function fs(size)
    local scale = tonumber(noctalia.getConfig("font_scale")) or 1.0
    return math.floor(size * scale + 0.5)
end

local function today()
    return tonumber(noctalia.formatTime("%d")),
        tonumber(noctalia.formatTime("%m")),
        tonumber(noctalia.formatTime("%Y"))
end

-- Lunar label for a cell: only on key days (1st, 15th, festivals).
local function lunarLabel(l, festival)
    if l.day == 1 then
        return string.format("%d/%d%s", l.day, l.month, l.leap and "N" or ""), true
    end
    if festival or l.day == 15 then
        return tostring(l.day), true
    end
    return " ", false
end

local function dots(list)
    if store.openCount(list) > 0 then
        return { ui.box({ key = "dot", width = 4, height = 4, radius = 2, fill = "primary" }) }
    end
    return {}
end

local function header()
    return ui.row({ align = "center", justify = "space_between", gap = 8, paddingH = 6 }, {
        ui.label({
            text = MONTH_NAMES[viewMonth] .. ", " .. tostring(viewYear),
            fontSize = fs(16), fontWeight = "bold",
        }),
        ui.row({ gap = 2, align = "center" }, {
            ui.button({ glyph = "chevron-left", variant = "ghost", controlSize = "sm", onClick = "prevMonth" }),
            ui.button({ glyph = "calendar-event", variant = "ghost", controlSize = "sm", onClick = "goToday" }),
            ui.button({ glyph = "chevron-right", variant = "ghost", controlSize = "sm", onClick = "nextMonth" }),
        }),
    })
end

local function grid(byDate)
    local td, tm, ty = today()
    local showFestivals = noctalia.getConfig("show_festivals") ~= false
    local accentWeekends = noctalia.getConfig("accent_weekends") ~= false
    local rows = {}

    local names = {}
    for i, name in ipairs(WEEKDAYS) do
        table.insert(names, ui.label({
            key = "wd-" .. i, text = name, fontSize = fs(11), fontWeight = "medium",
            textAlign = "center", flexGrow = 1,
            color = accentWeekends and i >= 6 and "primary/0.9" or "on_surface/0.6",
        }))
    end
    table.insert(rows, ui.row({ gap = 2 }, names))

    local first = lunar.weekdayMondayFirst(1, viewMonth, viewYear)
    local days = lunar.daysInSolarMonth(viewMonth, viewYear)
    local prevMonthNum = viewMonth == 1 and 12 or viewMonth - 1
    local prevYearNum = viewMonth == 1 and viewYear - 1 or viewYear
    local prevDays = lunar.daysInSolarMonth(prevMonthNum, prevYearNum)

    -- Always 6 rows so the widget keeps a stable height between months.
    for week = 1, 6 do
        local row = {}
        for weekday = 1, 7 do
            local offset = (week - 1) * 7 + weekday - first + 1
            local inMonth = offset >= 1 and offset <= days
            local day = offset
            if offset < 1 then day = prevDays + offset
            elseif offset > days then day = offset - days end

            if not inMonth then
                table.insert(row, ui.column({
                    key = "o-" .. week .. "-" .. weekday, flexGrow = 1, minHeight = fs(44),
                    align = "center", justify = "center",
                }, {
                    ui.label({ text = tostring(day), fontSize = fs(14), textAlign = "center", color = "on_surface/0.28" }),
                }))
            else
                local l = lunar.solarToLunar(day, viewMonth, viewYear, 7)
                local festival = showFestivals and lunar.festival(l) or nil
                local isToday = day == td and viewMonth == tm and viewYear == ty
                local text, emphasised = lunarLabel(l, festival)
                local dayColor = "on_surface"
                if isToday then dayColor = "on_primary"
                elseif accentWeekends and weekday >= 6 then dayColor = "primary/0.9" end

                table.insert(row, ui.column({
                    key = "d-" .. day, flexGrow = 1, minHeight = fs(44), gap = 0,
                    align = "center", justify = "center",
                    onClick = function() noctalia.togglePanel(PANEL_ID) end,
                }, {
                    ui.column({
                        width = fs(30), height = fs(30), radius = fs(15),
                        fill = isToday and "primary" or "surface/0",
                        align = "center", justify = "center",
                    }, {
                        ui.label({
                            text = tostring(day), fontSize = fs(14), textAlign = "center",
                            fontWeight = isToday and "bold" or "medium", color = dayColor,
                        }),
                    }),
                    ui.label({
                        text = text, fontSize = fs(9), textAlign = "center",
                        color = emphasised and "primary" or "on_surface/0.45",
                    }),
                    ui.row({ gap = 2, align = "center", justify = "center", minHeight = 4 },
                        dots(byDate[store.dateKey(viewYear, viewMonth, day)])),
                }))
            end
        end
        table.insert(rows, ui.row({ gap = 2 }, row))
    end
    return ui.column({ gap = 2 }, rows)
end

local function todayInfo()
    local td, tm, ty = today()
    local l = lunar.solarToLunar(td, tm, ty, 7)
    local text = string.format("%02d/%02d%s", l.day, l.month,
        l.leap and " " .. noctalia.tr("ui.leap") or "")
    if noctalia.getConfig("show_can_chi") ~= false then
        text = text .. " · " .. lunar.yearCanChi(l.year)
    end
    local festival = noctalia.getConfig("show_festivals") ~= false and lunar.festival(l) or nil
    if festival then text = text .. " · " .. festival end
    return ui.label({ text = text, fontSize = fs(12), color = "on_surface/0.65", paddingH = 6 })
end

local function upcomingList()
    local maxItems = math.max(0, math.floor(tonumber(noctalia.getConfig("max_events")) or 3))
    if maxItems == 0 then return nil end
    local list = store.upcoming(data, maxItems, noctalia.formatTime("%Y-%m-%d"))
    if #list == 0 then return nil end -- clean: no empty-state text
    local nodes = {}
    for i, ev in ipairs(list) do
        table.insert(nodes, ui.row({ key = "ev-" .. i, gap = 8, align = "center", paddingH = 6 }, {
            ui.box({ width = 6, height = 6, radius = 3, fill = ev.color }),
            ui.label({
                text = string.sub(ev.date, 9, 10) .. "/" .. string.sub(ev.date, 6, 7),
                fontSize = fs(11), color = "on_surface/0.65",
            }),
            ui.label({ text = ev.title, fontSize = fs(12), maxLines = 1, flexGrow = 1 }),
        }))
    end
    return ui.column({ gap = 4 }, nodes)
end

local function render()
    local byDate = store.itemsByDate(data)
    local children = { header(), grid(byDate), todayInfo() }
    local upcoming = upcomingList()
    if upcoming then table.insert(children, upcoming) end

    desktopWidget.render(ui.column({
        gap = 8, padding = 14, radius = 20,
        fill = "surface/0.35", border = "outline_variant/0.3", borderWidth = 1,
    }, children))
end

function prevMonth()
    viewMonth = viewMonth - 1
    if viewMonth < 1 then viewMonth = 12; viewYear = viewYear - 1 end
    render()
end

function nextMonth()
    viewMonth = viewMonth + 1
    if viewMonth > 12 then viewMonth = 1; viewYear = viewYear + 1 end
    render()
end

function goToday()
    local _, m, y = today()
    viewMonth, viewYear = m, y
    render()
end

noctalia.state.watch("calendar", function(value)
    data = value
    render()
end)

function update()
    noctalia.setUpdateInterval(60000) -- also rolls the highlight over at midnight
    render()
end
