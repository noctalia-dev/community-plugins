--!nonstrict
-- [[desktop_widget]] desktop - the calendar as a tile on the wallpaper.
--
-- The host owns position, size and rotation: the user places the tile in the
-- desktop-widgets editor (`noctalia msg desktop-widgets-edit`) and this script
-- only renders content and reads its settings. Desktop widgets speak the same
-- declarative ui.* vocabulary as panels, but they show no tooltips and take no
-- interactive controls, so everything here is display only.
--
-- Three layouts, chosen with the `desktop_layout` plugin setting:
--   compact - today at a glance, small enough for a corner of the screen
--   grid    - the whole month, for a tall tile
--   wide    - the month on the left and today on the right, for a landscape tile

local lunar = require("./lib/lunar.luau")
local fmt = require("./lib/format.luau")
local holiday = require("./lib/holiday.luau")

-- Weekday names, date titles and countdowns follow the shell language; the
-- calendar's own vocabulary stays Chinese whatever the locale is.
local locale = require("./lib/locale.luau")
fmt.set_locale(locale.chinese() and "zh" or "en")

local function config(key, fallback)
    local value = noctalia.getConfig(key)
    if value == nil then
        return fallback
    end
    return value
end

local WEEK_STARTS = { monday = 1, sunday = 7, saturday = 6 }
local weekStart = WEEK_STARTS[config("week_start", "monday")] or 1

-- Fully transparent, for props that must be present in every render but should
-- draw nothing (the host keeps a dropped prop's previous value).
local NONE = "#00000000"
local CELL_MIN_W = 52
local CELL_MIN_H = 32
-- The tile's own width. The host sizes a desktop widget to its content unless the
-- user set a box size, so a constant width keeps that size stable across renders.
local COMPACT_W = 300
local GRID_W = 406
local WIDE_W = 632
-- Width of the right-hand column in the wide layout, enough for the widest
-- detail row ("中秋 9月25日 · 9天后") without wrapping.
local DETAIL_W = 208

local holidayDays = {}
local holidayStatus = "loading"
local today
local render

-- ---------------------------------------------------------------------------
-- Helpers
-- ---------------------------------------------------------------------------

local function today_parts()
    local t = os.date("*t")
    return {
        y = t.year,
        m = t.month,
        d = t.day,
        number = lunar.days_from_civil(t.year, t.month, t.day),
    }
end

-- Literal translation keys, so every one of them is greppable against
-- translations/ (a key built by concatenation would hide from that check).
local STATUS_KEYS = {
    ok = "status.ok",
    cached = "status.cached",
    offline = "status.offline",
    disabled = "status.disabled",
    loading = "status.loading",
    nodata = "status.nodata",
}

local function status_text()
    return noctalia.tr(STATUS_KEYS[holidayStatus] or "status.loading")
end

local function holiday_for(year, month, day)
    return holidayDays[fmt.date_key(year, month, day)]
end

--- A label/value row with a fixed label column, so values line up.
local function field(label, value, color)
    return ui.row({ gap = 6, align = "start" }, {
        ui.column({ width = 52 }, {
            ui.label({ text = label, fontSize = 11, color = "on_surface_variant" }),
        }),
        ui.label({
            text = value,
            fontSize = 12,
            color = color or "on_surface",
            flexGrow = 1,
            maxLines = 1,
        }),
    })
end

--- "中秋节 9月25日 · 9天后" for a day-off entry.
local function holiday_text(entry)
    local year, month, day = lunar.civil_from_days(entry.day_number)
    return string.format("%s %d月%d日 · %s", entry.name, month, day, fmt.days_phrase(entry.in_days))
end

-- ---------------------------------------------------------------------------
-- Today's details, shared by the compact card and the wide layout
-- ---------------------------------------------------------------------------

local function today_rows(t, with_status)
    local lunarDate = lunar.solar_to_lunar(t.y, t.m, t.d)
    local weekday = lunar.weekday_from_days(t.number)
    local term = lunar.solar_term(t.y, t.m, t.d)
    local festivals = lunar.festival_list(t.y, t.m, t.d)
    local entry = holiday_for(t.y, t.m, t.d)
    local none = noctalia.tr("panel.none")

    local rows = {
        -- The lunar date is the point of the tile, so it gets the big type.
        ui.row({ align = "center", gap = 6 }, {
            ui.label({
                text = lunarDate and fmt.lunar_month_day(lunarDate.month, lunarDate.day, lunarDate.is_leap) or "",
                fontSize = 22,
                fontWeight = "bold",
                color = "primary",
                flexGrow = 1,
            }),
            ui.label({ text = fmt.weekday(weekday), fontSize = 12, color = "on_surface_variant" }),
        }),
    }

    if with_status then
        rows[#rows + 1] = ui.row({ align = "center", gap = 6 }, {
            ui.label({
                text = fmt.solar_ymd(t.y, t.m, t.d),
                fontSize = 11,
                color = "on_surface_variant",
                flexGrow = 1,
                maxLines = 1,
            }),
            ui.label({ text = status_text(), fontSize = 10, color = "on_surface_variant" }),
        })
    else
        rows[#rows + 1] = ui.label({
            text = fmt.solar_ymd(t.y, t.m, t.d),
            fontSize = 11,
            color = "on_surface_variant",
            maxLines = 1,
        })
    end

    -- Every row below is always rendered, with a placeholder when there is
    -- nothing to show: the holiday service flips between "loading", "offline" and
    -- "ok" on a flaky network, and a row appearing or disappearing changes the
    -- content height, which resizes a desktop widget that the host sizes to its
    -- content.
    local festival_names = {}
    for _, festival in ipairs(festivals) do
        festival_names[#festival_names + 1] = festival.name
    end
    local has_festivals = #festival_names > 0

    rows[#rows + 1] = field(
        noctalia.tr("widget.term"),
        term or none,
        term and "primary" or "on_surface_variant"
    )
    rows[#rows + 1] = field(
        noctalia.tr("widget.festival"),
        has_festivals and table.concat(festival_names, " · ") or none,
        has_festivals and "tertiary" or "on_surface_variant"
    )
    if entry then
        rows[#rows + 1] = field(
            noctalia.tr("widget.holiday"),
            entry.name .. " · " .. (entry.off and noctalia.tr("panel.off") or noctalia.tr("panel.work")),
            entry.off and "error" or "on_surface_variant"
        )
    else
        rows[#rows + 1] = field(
            noctalia.tr("widget.holiday"),
            none,
            "on_surface_variant"
        )
    end

    rows[#rows + 1] = ui.separator({ spacing = 2 })

    -- "none" when the data is loaded and there is nothing, "unknown" when the
    -- holiday data has not arrived yet - either way the row is present.
    local has_holiday_data = next(holidayDays) ~= nil
    local upcoming = lunar.next_solar_term(t.y, t.m, t.d)
    if upcoming then
        rows[#rows + 1] = field(
            noctalia.tr("widget.next_term"),
            string.format(
                "%s %d月%d日 · %s",
                upcoming.name,
                upcoming.month,
                upcoming.day,
                fmt.days_phrase(upcoming.in_days)
            ),
            "on_surface"
        )
    else
        rows[#rows + 1] = field(noctalia.tr("widget.next_term"), noctalia.tr("panel.unknown"), "on_surface_variant")
    end
    local nextOff = holiday.next_off(holidayDays, t.number)
    if nextOff then
        rows[#rows + 1] = field(noctalia.tr("widget.next_holiday"), holiday_text(nextOff), "primary")
    else
        rows[#rows + 1] = field(
            noctalia.tr("widget.next_holiday"),
            has_holiday_data and none or noctalia.tr("panel.unknown"),
            "on_surface_variant"
        )
    end

    return rows
end

-- ---------------------------------------------------------------------------
-- Compact layout
-- ---------------------------------------------------------------------------

local function compact()
    local t = today
    local lunarDate = lunar.solar_to_lunar(t.y, t.m, t.d)
    local rows = {
        -- Where the tile is: the month, and the sexagenary year.
        ui.row({ align = "center", gap = 6 }, {
            ui.label({
                text = fmt.month_title(t.y, t.m),
                fontSize = 12,
                color = "on_surface_variant",
                flexGrow = 1,
                maxLines = 1,
            }),
            ui.label({
                text = lunarDate and (lunarDate.ganzhi_year .. lunarDate.zodiac .. "年") or "",
                fontSize = 11,
                color = "on_surface_variant",
            }),
        }),
    }
    for _, row in ipairs(today_rows(t, true)) do
        rows[#rows + 1] = row
    end
    return ui.column({ gap = 4, padding = 14, width = COMPACT_W }, rows)
end

-- ---------------------------------------------------------------------------
-- Month grid (the whole grid layout, and the left half of the wide one)
-- ---------------------------------------------------------------------------

--- Small label under the day number, plus its colour (same precedence as the
--- panel: a holiday outranks a term, a term outranks a festival).
local function cell_sub(cell, monthHolidays)
    if not cell.in_month then
        return cell.lunar and fmt.lunar_day(cell.lunar.day) or "", "on_surface_variant"
    end
    local entry = monthHolidays[cell.d]
    if entry then
        if entry.off then
            return entry.name, "error"
        end
        return noctalia.tr("panel.work"), "on_surface_variant"
    end
    if cell.term then
        return cell.term, "primary"
    end
    for _, festival in ipairs(cell.festivals) do
        if festival.kind == "lunar" then
            return festival.name, "tertiary"
        end
    end
    for _, festival in ipairs(cell.festivals) do
        if festival.kind == "solar" then
            return festival.name, "secondary"
        end
    end
    if cell.lunar then
        if cell.lunar.day == 1 then
            return fmt.lunar_month(cell.lunar.month), "on_surface_variant"
        end
        return fmt.lunar_day(cell.lunar.day), "on_surface_variant"
    end
    return "", "on_surface_variant"
end

local function cell_node(cell, monthHolidays)
    local sub, subColor = cell_sub(cell, monthHolidays)
    local isToday = today and cell.day_number == today.number

    local children = {
        ui.label({
            text = tostring(cell.d),
            fontSize = 13,
            fontWeight = isToday and "bold" or "medium",
            color = isToday and "primary" or "on_surface",
            textAlign = "center",
        }),
    }
    if sub ~= "" then
        children[#children + 1] = ui.label({
            text = sub,
            fontSize = 9,
            color = subColor,
            maxLines = 1,
            textAlign = "center",
        })
    end

    return ui.column({
        key = fmt.date_key(cell.y, cell.m, cell.d),
        minWidth = CELL_MIN_W,
        flexGrow = 1,
        minHeight = CELL_MIN_H,
        gap = 0,
        radius = 6,
        align = "center",
        justify = "center",
        fill = isToday and "primary/0.18" or NONE,
        opacity = cell.in_month and 1 or 0.4,
    }, children)
end

--- Header row, weekday header and six week rows.
local function month_block(t, with_title)
    local cells = lunar.month_grid(t.y, t.m, weekStart)
    local monthHolidays = holiday.for_month(holidayDays, t.y, t.m)
    local rows = {}

    if with_title then
        rows[#rows + 1] = ui.row({ align = "center", gap = 6 }, {
            ui.label({
                text = fmt.month_title(t.y, t.m),
                fontSize = 13,
                fontWeight = "bold",
                flexGrow = 1,
            }),
            ui.label({ text = status_text(), fontSize = 10, color = "on_surface_variant" }),
        })
    end

    local names = {}
    for i = 0, 6 do
        local iso = ((weekStart - 1 + i) % 7) + 1
        names[#names + 1] = ui.column({ key = "weekday-" .. iso, minWidth = CELL_MIN_W, flexGrow = 1, align = "center" }, {
            ui.label({
                text = fmt.weekday_initial(iso),
                fontSize = 10,
                textAlign = "center",
                color = iso >= 6 and "error" or "on_surface_variant",
            }),
        })
    end
    rows[#rows + 1] = ui.row({ gap = 3 }, names)

    for i = 1, #cells, 7 do
        local nodes = {}
        for j = i, math.min(i + 6, #cells) do
            nodes[#nodes + 1] = cell_node(cells[j], monthHolidays)
        end
        rows[#rows + 1] = ui.row({ gap = 3 }, nodes)
    end

    return rows
end

-- ---------------------------------------------------------------------------
-- Grid layout
-- ---------------------------------------------------------------------------

local function grid()
    local t = today
    local rows = month_block(t, true)

    rows[#rows + 1] = ui.separator({ spacing = 2 })

    local lunarDate = lunar.solar_to_lunar(t.y, t.m, t.d)
    local term = lunar.solar_term(t.y, t.m, t.d)
    local festivals = lunar.festival_list(t.y, t.m, t.d)
    local parts = {}
    if lunarDate then
        parts[#parts + 1] = noctalia.tr("panel.lunar") .. " " .. fmt.lunar_month_day(
            lunarDate.month,
            lunarDate.day,
            lunarDate.is_leap
        )
    end
    parts[#parts + 1] = noctalia.tr("panel.term") .. " " .. (term or noctalia.tr("panel.none"))
    local names = {}
    for _, festival in ipairs(festivals) do
        names[#names + 1] = festival.name
    end
    if #names > 0 then
        parts[#parts + 1] = noctalia.tr("panel.festival") .. " " .. table.concat(names, " · ")
    end
    rows[#rows + 1] = ui.label({ text = table.concat(parts, "  ·  "), fontSize = 11, maxLines = 1 })

    return ui.column({ gap = 4, padding = 12, width = GRID_W }, rows)
end

-- ---------------------------------------------------------------------------
-- Wide layout: month on the left, today on the right
-- ---------------------------------------------------------------------------

local function wide()
    local t = today
    return ui.column({ gap = 8, padding = 14, width = WIDE_W }, {
        ui.row({ align = "start", gap = 14 }, {
            ui.column({ gap = 4, flexGrow = 1 }, month_block(t, true)),
            ui.column({ gap = 4, width = DETAIL_W }, today_rows(t, false)),
        }),
    })
end

-- ---------------------------------------------------------------------------
-- Render and lifecycle
-- ---------------------------------------------------------------------------

function render()
    local layout = config("desktop_layout", "compact")
    if layout == "grid" then
        desktopWidget.render(grid())
    elseif layout == "wide" then
        desktopWidget.render(wide())
    else
        desktopWidget.render(compact())
    end
end

function update()
    -- A minute is enough: the tile only changes when the day does.
    noctalia.setUpdateInterval(60000)
    local now = today_parts()
    if not today or now.number ~= today.number then
        today = now
    end
    render()
end

noctalia.state.watch("holidays", function(value)
    if type(value) == "table" then
        holidayDays = type(value.days) == "table" and value.days or {}
        holidayStatus = value.status or "ok"
    end
    render()
end)

local initial = noctalia.state.get("holidays")
if type(initial) == "table" then
    holidayDays = type(initial.days) == "table" and initial.days or {}
    holidayStatus = initial.status or "ok"
end

today = today_parts()
render()
