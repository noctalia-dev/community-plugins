--!nonstrict

local lunar = require("./lunar.luau")
local store = require("./store.luau")

local WEEKDAYS = {
    noctalia.tr("weekdays.t2"), noctalia.tr("weekdays.t3"), noctalia.tr("weekdays.t4"),
    noctalia.tr("weekdays.t5"), noctalia.tr("weekdays.t6"), noctalia.tr("weekdays.t7"),
    noctalia.tr("weekdays.cn"),
}
local MONTH_NAMES = {}
for i = 1, 12 do
    MONTH_NAMES[i] = noctalia.tr("months.m" .. i)
end

local data = noctalia.state.get("calendar")
local panelIsOpen = false

local viewMonth = tonumber(noctalia.formatTime("%m"))
local viewYear = tonumber(noctalia.formatTime("%Y"))
local selectedDay, selectedMonth, selectedYear = nil, nil, nil

local page = "calendar"
local formTitle = ""
local formSerial = 0
local commandSerial = 0
local render

local function fs(size)
    local scale = tonumber(noctalia.getConfig("font_scale")) or 1.0
    return math.floor(size * scale + 0.5)
end

local function today()
    return tonumber(noctalia.formatTime("%d")),
        tonumber(noctalia.formatTime("%m")),
        tonumber(noctalia.formatTime("%Y"))
end

local function send(action)
    commandSerial += 1
    action.nonce = tostring(noctalia.nowMs()) .. ":" .. tostring(commandSerial)
    noctalia.state.set("command", action)
end

local function selectedKey()
    return store.dateKey(selectedYear, selectedMonth, selectedDay)
end

local function goMonth(delta)
    viewMonth = viewMonth + delta
    if viewMonth < 1 then
        viewMonth = 12
        viewYear = viewYear - 1
    elseif viewMonth > 12 then
        viewMonth = 1
        viewYear = viewYear + 1
    end
    if selectedDay ~= nil then
        selectedDay = math.min(selectedDay, lunar.daysInSolarMonth(viewMonth, viewYear))
        selectedMonth = viewMonth
        selectedYear = viewYear
    end
end

local function lunarText(l)
    if l.day == 1 then
        return string.format("%d/%d%s", l.day, l.month, l.leap and "N" or "")
    end
    return tostring(l.day)
end

local function lunarDetails(day, month, year)
    local showFestivals = noctalia.getConfig("show_festivals") ~= false
    local showCanChi = noctalia.getConfig("show_can_chi") ~= false
    local l = lunar.solarToLunar(day, month, year, 7)
    local festival = showFestivals and lunar.festival(l) or nil
    local text = string.format("%02d/%02d%s", l.day, l.month,
        l.leap and " " .. noctalia.tr("ui.leap") or "")
    if showCanChi then text = text .. " - " .. lunar.yearCanChi(l.year) end
    if festival then text = text .. " - " .. festival end
    return text
end

local function addTodo()
    local title = store.trim(formTitle)
    if title == "" then
        return
    end
    send({ action = "add_todo", title = title, date = selectedKey() })
    formTitle = ""
    formSerial += 1
    render()
end

---------------------------------------------------------------- calendar page

local function monthHeader(children)
    table.insert(children, ui.row({ align = "center", justify = "space_between" }, {
        ui.button({
            glyph = "chevron-left", variant = "ghost", controlSize = "sm", tooltip = noctalia.tr("ui.prev_month"),
            onClick = function() goMonth(-1); render() end,
        }),
        ui.label({
            text = MONTH_NAMES[viewMonth] .. "  " .. tostring(viewYear),
            fontSize = fs(15), fontWeight = "bold",
        }),
        ui.button({
            glyph = "chevron-right", variant = "ghost", controlSize = "sm", tooltip = noctalia.tr("ui.next_month"),
            onClick = function() goMonth(1); render() end,
        }),
    }))
end

local function monthGrid(children, byDate)
    local todayDay, todayMonth, todayYear = today()
    local showFestivals = noctalia.getConfig("show_festivals") ~= false
    local accentWeekends = noctalia.getConfig("accent_weekends") ~= false

    local weekdayNodes = {}
    for i, name in ipairs(WEEKDAYS) do
        table.insert(weekdayNodes, ui.label({
            key = "weekday-" .. tostring(i), text = name, fontSize = fs(11), fontWeight = "bold",
            textAlign = "center", flexGrow = 1,
            color = accentWeekends and i >= 6 and "primary" or "on_surface/0.7",
        }))
    end
    table.insert(children, ui.row({ gap = 2 }, weekdayNodes))

    local firstWeekday = lunar.weekdayMondayFirst(1, viewMonth, viewYear)
    local days = lunar.daysInSolarMonth(viewMonth, viewYear)
    local cell = 1

    for week = 1, 6 do
        local row = {}
        for weekday = 1, 7 do
            local day = cell - firstWeekday + 1
            if day < 1 or day > days then
                table.insert(row, ui.column({ key = "blank-" .. week .. "-" .. weekday, minHeight = fs(36), flexGrow = 1 }, {}))
            else
                local l = lunar.solarToLunar(day, viewMonth, viewYear, 7)
                local festival = showFestivals and lunar.festival(l) or nil
                local isToday = day == todayDay and viewMonth == todayMonth and viewYear == todayYear
                local isSelected = day == selectedDay and viewMonth == selectedMonth and viewYear == selectedYear
                local hasOpen = store.openCount(byDate[store.dateKey(viewYear, viewMonth, day)]) > 0

                local dayColor = "on_surface"
                if isToday then
                    dayColor = "on_primary"
                elseif isSelected then
                    dayColor = "primary"
                elseif accentWeekends and weekday >= 6 then
                    dayColor = "primary/0.85"
                end

                local lunarColor = "on_surface/0.55"
                if isToday then
                    lunarColor = "on_primary/0.8"
                elseif festival then
                    lunarColor = "primary"
                end

                table.insert(row, ui.column({
                    key = "d-" .. day,
                    gap = 1, padding = 2, minHeight = fs(36), flexGrow = 1, radius = 8,
                    fill = isToday and "primary" or isSelected and "primary/0.18" or festival and "surface_container/0.40" or "surface/0",
                    border = (isToday or isSelected) and "primary" or "outline_variant/0",
                    borderWidth = (isToday or isSelected) and 1 or 0,
                    align = "center", justify = "center",
                    onClick = function()
                        selectedDay = day; selectedMonth = viewMonth; selectedYear = viewYear; render()
                    end,
                }, {
                    ui.label({
                        text = tostring(day), fontSize = fs(13),
                        fontWeight = (isToday or isSelected) and "bold" or "medium",
                        textAlign = "center",
                        color = dayColor,
                    }),
                    ui.label({
                        text = lunarText(l), fontSize = fs(9), textAlign = "center",
                        color = lunarColor,
                    }),
                    ui.row({ gap = 2, align = "center", justify = "center", minHeight = 4 }, hasOpen and {
                        ui.box({
                            key = "dot", width = 4, height = 4, radius = 2,
                            fill = isToday and "on_primary" or "primary",
                        }),
                    } or {}),
                }))
            end
            cell = cell + 1
        end
        table.insert(children, ui.row({ gap = 2 }, row))
        if cell - firstWeekday > days then break end
    end
end

local function calendarFooter(children, byDate)
    local todayDay, todayMonth, todayYear = today()
    local count = store.openCount(byDate[selectedKey()])

    table.insert(children, ui.separator({ spacing = 1 }))
    table.insert(children, ui.row({ align = "center", justify = "space_between", gap = 6 }, {
        ui.column({ gap = 1, flexGrow = 1 }, {
            ui.label({ text = string.format("%02d/%02d/%d", selectedDay, selectedMonth, selectedYear), fontSize = fs(12), fontWeight = "medium" }),
            ui.label({ text = lunarDetails(selectedDay, selectedMonth, selectedYear), fontSize = fs(11), color = "on_surface/0.65", maxLines = 1 }),
        }),
        ui.button({
            text = count > 0 and tostring(count) or nil,
            glyph = "checklist",
            controlSize = "sm",
            variant = count > 0 and "primary" or "outline",
            tooltip = noctalia.tr("todo.open"),
            onClick = function() page = "checklist"; render() end,
        }),
        ui.button({
            text = noctalia.tr("ui.today"), glyph = "calendar-event", variant = "secondary", controlSize = "sm",
            onClick = function()
                viewMonth, viewYear = todayMonth, todayYear
                selectedDay, selectedMonth, selectedYear = todayDay, todayMonth, todayYear
                render()
            end,
        }),
    }))
end

---------------------------------------------------------------- todo page

local function checklistPage(byDate)
    local list = byDate[selectedKey()] or {}
    local hasDone = false
    local rows = {}

    for _, ev in ipairs(list) do
        local done = ev.done == true
        if done then hasDone = true end
        table.insert(rows, ui.row({ key = "todo-" .. ev.id, gap = 6, align = "center" }, {
            ui.button({
                glyph = done and "square-check" or "square", variant = "ghost", controlSize = "sm",
                onClick = function() send({ action = "toggle_done", id = ev.id }) end,
            }),
            ui.label({
                text = ev.title, fontSize = fs(13), flexGrow = 1, maxLines = 2,
                color = done and "on_surface/0.4" or "on_surface",
            }),
            ui.button({
                glyph = "trash", variant = "ghost", controlSize = "sm", tooltip = noctalia.tr("todo.delete"),
                onClick = function() send({ action = "delete_todo", id = ev.id }) end,
            }),
        }))
    end
    if #rows == 0 then
        table.insert(rows, ui.label({
            text = noctalia.tr("todo.empty"), fontSize = fs(12),
            color = "on_surface/0.5", textAlign = "center",
        }))
    end

    local headerRight = hasDone and ui.button({
        text = noctalia.tr("todo.clear_done"), glyph = "checks", variant = "ghost", controlSize = "sm",
        onClick = function() send({ action = "clear_done", date = selectedKey() }) end,
    }) or ui.box({ width = 1, height = 1 })

    return ui.column({ gap = 8, flexGrow = 1 }, {
        ui.row({ align = "center", gap = 6 }, {
            ui.button({
                glyph = "chevron-left", variant = "ghost", controlSize = "sm", tooltip = noctalia.tr("todo.back"),
                onClick = function()
                    formTitle = ""
                    formSerial += 1
                    page = "calendar"
                    render()
                end,
            }),
            ui.label({ text = noctalia.tr("todo.title"), fontSize = fs(15), fontWeight = "bold", flexGrow = 1 }),
            headerRight,
        }),
        ui.separator({ spacing = 1 }),
        ui.scroll({ flexGrow = 1, minHeight = 180, gap = 4 }, rows),
        ui.row({ gap = 6, align = "center" }, {
            ui.input({
                key = "todo-title-" .. formSerial, placeholder = noctalia.tr("todo.placeholder"), flexGrow = 1,
                onChange = function(text) formTitle = tostring(text) end,
                onSubmit = function() addTodo() end,
            }),
            ui.button({ glyph = "plus", variant = "primary", controlSize = "sm", tooltip = noctalia.tr("todo.add"), onClick = function() addTodo() end }),
        }),
    })
end

---------------------------------------------------------------- render functions

render = function()
    if selectedDay == nil then selectedDay, selectedMonth, selectedYear = today() end
    local byDate = store.itemsByDate(data)
    local children = {}

    if page == "checklist" then
        table.insert(children, checklistPage(byDate))
    else
        monthHeader(children)
        monthGrid(children, byDate)
        calendarFooter(children, byDate)
    end

    panel.render(ui.column({ gap = 6, padding = 12 }, children))
end

noctalia.state.watch("calendar", function(value)
    data = value
    if panelIsOpen then render() end
end)

function onOpen(context)
    panelIsOpen = true
    data = noctalia.state.get("calendar")
    local d, m, y = today()
    viewMonth, viewYear = m, y
    selectedDay, selectedMonth, selectedYear = d, m, y
    page = "calendar"
    formTitle = ""
    render()
end

function onClose()
    panelIsOpen = false
end
