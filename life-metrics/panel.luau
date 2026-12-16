--!nonstrict
-- panel.luau — Life Metrics panel
-- Tabs: Stats | Year Matrix

local activeTab = "stats" -- "stats" | "year"

-- ── Helpers ───────────────────────────────────────────────────────────────────

local function parseBirthDate(str)
    if type(str) ~= "string" then return 2000, 1, 1 end
    local y, m, d = string.match(str, "^(%d%d%d%d)-(%d%d?)-(%d%d?)$")
    y, m, d = tonumber(y), tonumber(m), tonumber(d)
    if not y or not m or not d or m < 1 or m > 12 or d < 1 or d > 31 then
        return 2000, 1, 1
    end
    return y, m, d
end

local function isLeapYear(y)
    return (y % 4 == 0 and y % 100 ~= 0) or (y % 400 == 0)
end

local function observedBirthday(bm, bd, targetYear)
    if bm == 2 and bd == 29 and not isLeapYear(targetYear) then
        return 3, 1
    end
    return bm, bd
end

local function formatNumber(n)
    local s = tostring(math.floor(n))
    local pos = string.len(s) % 3
    if pos == 0 then pos = 3 end
    local res = string.sub(s, 1, pos)
    for i = pos + 1, string.len(s), 3 do
        res = res .. "," .. string.sub(s, i, i + 2)
    end
    return res
end

local function computeMetrics()
    local now = os.time()
    local t = os.date("*t", now)

    local by, bm, bd = parseBirthDate(noctalia.getConfig("birthDate"))
    local birthDate = os.time({ year = by, month = bm, day = bd, hour = 0, min = 0, sec = 0 })
    local todayStart = os.time({ year = t.year, month = t.month, day = t.day, hour = 0, min = 0, sec = 0 })

    -- Use local calendar dates for day counts; elapsed hours/minutes count from local midnight on birthDate.
    local daysLived = math.max(0, math.floor((todayStart - birthDate) / 86400))
    local secondsToday = t.hour * 3600 + t.min * 60 + t.sec
    local secondsLived = daysLived * 86400 + secondsToday
    local weeksLived = math.floor(daysLived / 7)
    local hoursLived = math.floor(secondsLived / 3600)
    local minutesLived = math.floor(secondsLived / 60)

    local obsM, obsD = observedBirthday(bm, bd, t.year)

    local monthsLived = (t.year - by) * 12 + (t.month - obsM)
    if t.day < obsD then
        monthsLived = monthsLived - 1
    end
    monthsLived = math.max(0, monthsLived)

    local ageYears = t.year - by
    local lastBdayYear = t.year
    if t.month < obsM or (t.month == obsM and t.day < obsD) then
        ageYears = ageYears - 1
        lastBdayYear = t.year - 1
    end
    ageYears = math.max(0, ageYears)

    local lastObsM, lastObsD = observedBirthday(bm, bd, lastBdayYear)
    local lastBdayTime = os.time({ year = lastBdayYear, month = lastObsM, day = lastObsD, hour = 0, min = 0, sec = 0 })
    local daysSinceBday = math.max(0, math.floor((todayStart - lastBdayTime) / 86400))
    local yearsDecimal = daysLived / 365.2425

    local totalYearDays = isLeapYear(t.year) and 366 or 365
    local yearDay = t.yday
    local yearPercent = math.floor((yearDay / totalYearDays) * 100 + 0.5)
    local daysLeftInYear = math.max(0, totalYearDays - yearDay)

    local nextBdayYear = t.year
    if t.month > obsM or (t.month == obsM and t.day > obsD) then
        nextBdayYear = t.year + 1
    end
    local nextObsM, nextObsD = observedBirthday(bm, bd, nextBdayYear)
    local nextBdayTime = os.time({ year = nextBdayYear, month = nextObsM, day = nextObsD, hour = 0, min = 0, sec = 0 })
    local daysToBirthday = math.max(0, math.floor((nextBdayTime - todayStart) / 86400))

    return {
        birthStr       = string.format("%04d-%02d-%02d", by, bm, bd),
        ageYears       = ageYears,
        daysSinceBday  = daysSinceBday,
        yearsDecimal   = yearsDecimal,
        daysLived      = daysLived,
        weeksLived     = weeksLived,
        monthsLived    = monthsLived,
        hoursLived     = hoursLived,
        minutesLived   = minutesLived,
        currentYear    = t.year,
        yearDay        = yearDay,
        totalYearDays  = totalYearDays,
        yearPercent    = yearPercent,
        daysLeftInYear = daysLeftInYear,
        daysToBirthday = daysToBirthday,
    }
end

-- ── UI Builders ───────────────────────────────────────────────────────────────

local function sectionHeader(title)
    return ui.label({
        text = title,
        fontSize = 10,
        fontWeight = "bold",
        color = "on_surface_variant",
        opacity = 0.75,
        paddingH = 2,
    })
end

local function statCard(label, value, sub, iconName)
    return ui.column({
        flexGrow = 1,
        minWidth = 162,
        padding = 12,
        gap = 3,
        fill = "surface_container",
        radius = 12,
    }, {
        ui.row({ align = "center", gap = 6 }, {
            ui.glyph({ name = iconName, size = 13, color = "primary" }),
            ui.label({ text = label, fontSize = 11, color = "on_surface_variant" }),
        }),
        ui.label({ text = value, fontSize = 17, fontWeight = "bold", color = "on_surface" }),
        ui.label({ text = sub, fontSize = 10, color = "on_surface_variant" }),
    })
end

local function renderStatsTab(m)
    local bdayText = m.daysToBirthday == 0
        and noctalia.tr("panel.age.birthday_today")
        or noctalia.tr("panel.age.next_birthday", { days = m.daysToBirthday })
    local turningText = noctalia.tr("panel.age.turning", { age = m.ageYears + 1 })
    local yearRatio = math.min(1, math.max(0, m.yearDay / m.totalYearDays))

    return ui.column({ gap = 12 }, {
        -- Group 1: Age & Birthday Hero Card
        ui.column({
            padding = 14,
            gap = 8,
            fill = "surface_container_high",
            radius = 14,
        }, {
            ui.row({ align = "center" }, {
                ui.label({ text = noctalia.tr("panel.age.label"), fontSize = 11, fontWeight = "medium", color = "on_surface_variant", flexGrow = 1 }),
                ui.row({ fill = "primary/0.15", radius = 8, paddingH = 8, paddingV = 2 }, {
                    ui.label({ text = noctalia.tr("panel.age.born", { date = m.birthStr }), fontSize = 10, fontWeight = "medium", color = "primary" }),
                }),
            }),
            ui.row({ align = "center" }, {
                ui.label({
                    text = string.format("%dy %dd", m.ageYears, m.daysSinceBday),
                    fontSize = 24,
                    fontWeight = "bold",
                    color = "on_surface",
                    flexGrow = 1,
                }),
                ui.label({
                    text = noctalia.tr("panel.age.years_decimal", { years = string.format("%.2f", m.yearsDecimal) }),
                    fontSize = 13,
                    fontWeight = "medium",
                    color = "primary",
                }),
            }),
            ui.row({ height = 1, fill = "outline_variant/0.25" }, {}),
            ui.row({ align = "center" }, {
                ui.row({ align = "center", gap = 6, flexGrow = 1 }, {
                    ui.glyph({ name = "cake", size = 13, color = "primary" }),
                    ui.label({ text = bdayText, fontSize = 11, color = "on_surface_variant" }),
                }),
                ui.label({ text = turningText, fontSize = 11, fontWeight = "medium", color = "on_surface" }),
            }),
        }),

        -- Group 2: Time Lived (2x2 symmetrical grid)
        ui.column({ gap = 8 }, {
            sectionHeader(noctalia.tr("panel.time_lived.section")),
            ui.row({ gap = 8 }, {
                statCard(noctalia.tr("panel.time_lived.days"), formatNumber(m.daysLived), noctalia.tr("panel.time_lived.total_days"), "sun"),
                statCard(noctalia.tr("panel.time_lived.weeks"), formatNumber(m.weeksLived), noctalia.tr("panel.time_lived.total_weeks"), "calendar-week"),
            }),
            ui.row({ gap = 8 }, {
                statCard(noctalia.tr("panel.time_lived.months"), formatNumber(m.monthsLived), noctalia.tr("panel.time_lived.total_months"), "calendar"),
                statCard(noctalia.tr("panel.time_lived.hours"), formatNumber(m.hoursLived), noctalia.tr("panel.time_lived.mins_sub", { mins = formatNumber(m.minutesLived) }), "clock"),
            }),
        }),

        -- Group 3: Current Year Progress
        ui.column({ gap = 8 }, {
            sectionHeader(noctalia.tr("panel.year.section", { year = m.currentYear })),
            ui.column({
                padding = 12,
                gap = 8,
                fill = "surface_container",
                radius = 12,
            }, {
                ui.row({ align = "center" }, {
                    ui.row({ align = "center", gap = 6, flexGrow = 1 }, {
                        ui.glyph({ name = "chart-pie", size = 14, color = "primary" }),
                        ui.label({ text = noctalia.tr("panel.year.title", { year = m.currentYear }), fontSize = 12, fontWeight = "medium", color = "on_surface" }),
                    }),
                    ui.label({ text = tostring(m.yearPercent) .. "%", fontSize = 14, fontWeight = "bold", color = "primary" }),
                }),
                ui.progress({
                    progress = yearRatio,
                    height = 7,
                    radius = 4,
                    fill = "primary",
                    track = "surface_container_high",
                }),
                ui.row({ align = "center" }, {
                    ui.label({ text = noctalia.tr("panel.year.passed_of_total", { passed = m.yearDay, total = m.totalYearDays }), fontSize = 10, color = "on_surface_variant", flexGrow = 1 }),
                    ui.label({ text = noctalia.tr("panel.year.days_left", { days = m.daysLeftInYear }), fontSize = 10, fontWeight = "medium", color = "on_surface" }),
                }),
            }),
        }),
    })
end

local function renderDotGrid(totalDots, filledDots, cols)
    local rows = {}
    local currentRow = {}

    for i = 1, totalDots do
        local isFilled = (i <= filledDots)
        local isCurrent = (i == filledDots)

        currentRow[#currentRow + 1] = ui.label({
            text = isFilled and "●" or "○",
            fontSize = 9,
            color = isCurrent and "primary" or (isFilled and "on_surface" or "outline_variant"),
            opacity = isFilled and 1.0 or 0.35,
            align = "center",
            flexGrow = 1,
        })

        if #currentRow == cols or i == totalDots then
            while #currentRow < cols do
                currentRow[#currentRow + 1] = ui.label({ text = " ", fontSize = 9, flexGrow = 1 })
            end
            rows[#rows + 1] = ui.row({ gap = 2, align = "center" }, currentRow)
            currentRow = {}
        end
    end

    return ui.column({ gap = 2 }, rows)
end

local function renderYearMatrixTab(m)
    return ui.column({
        padding = 14,
        gap = 10,
        fill = "surface_container",
        radius = 14,
    }, {
        ui.row({ align = "center" }, {
            ui.label({ text = tostring(m.currentYear), fontSize = 18, fontWeight = "bold", color = "on_surface", flexGrow = 1 }),
            ui.label({ text = tostring(m.yearPercent) .. "%", fontSize = 18, fontWeight = "bold", color = "primary" }),
        }),
        renderDotGrid(m.totalYearDays, m.yearDay, 25),
        ui.row({ align = "center" }, {
            ui.label({ text = noctalia.tr("panel.year.days_passed", { days = m.yearDay }), fontSize = 11, color = "on_surface_variant", flexGrow = 1 }),
            ui.label({ text = noctalia.tr("panel.year.days_left", { days = m.daysLeftInYear }), fontSize = 11, color = "on_surface_variant" }),
        }),
    })
end

local function tabButton(id, label)
    local active = (activeTab == id)
    return ui.button({
        text = label,
        flexGrow = 1,
        height = 30,
        fontSize = 12,
        variant = active and "primary" or "ghost",
        onClick = "onTab_" .. id,
    })
end

local function render()
    local m = computeMetrics()

    local body
    if activeTab == "year" then
        body = renderYearMatrixTab(m)
    else
        body = renderStatsTab(m)
    end

    panel.render(ui.column({
        flexGrow = 1,
        gap = 12,
    }, {
        ui.row({ align = "center", justify = "space_between" }, {
            ui.row({ align = "center", gap = 8 }, {
                ui.glyph({ name = "hourglass", size = 18, color = "primary" }),
                ui.label({ text = noctalia.tr("panel.title"), fontSize = 15, fontWeight = "bold", color = "on_surface" }),
            }),
            ui.row({ align = "center", gap = 4 }, {
                ui.button({
                    glyph = "settings",
                    variant = "ghost",
                    tooltip = noctalia.tr("panel.settings_tooltip"),
                    onClick = "onSettings",
                }),
                ui.button({
                    glyph = "close",
                    variant = "ghost",
                    tooltip = noctalia.tr("panel.close_tooltip"),
                    onClick = "onClose",
                }),
            }),
        }),

        ui.row({
            gap = 6,
            padding = 4,
            fill = "surface_container",
            radius = 10,
        }, {
            tabButton("stats", noctalia.tr("panel.tabs.stats")),
            tabButton("year", noctalia.tr("panel.tabs.year_matrix")),
        }),

        body,
    }))
end

function onOpen()
    render()
end

function onClose()
    panel.close()
end

function onSettings()
    panel.close()
    noctalia.openSettings()
end

function onTab_stats()
    activeTab = "stats"
    render()
end

function onTab_year()
    activeTab = "year"
    render()
end

function onConfigChanged()
    render()
end

function update()
    render()
end
