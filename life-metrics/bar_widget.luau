--!nonstrict
-- bar_widget.luau — Life Metrics bar widget
-- Left click  → toggle panel
-- Right click → cycle display mode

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

local MODES = { "year_percent", "days_lived", "years_days", "year_days_left" }
local modeIndex = 1
local lastConfigMode = nil

local function syncModeFromConfig()
    local cfgMode = noctalia.getConfig("barDisplayMode") or "year_percent"
    if cfgMode ~= lastConfigMode then
        lastConfigMode = cfgMode
        for i, m in ipairs(MODES) do
            if m == cfgMode then
                modeIndex = i
                return
            end
        end
    end
end

local function computeBarText()
    syncModeFromConfig()
    local now = os.time()
    local t = os.date("*t", now)

    local by, bm, bd = parseBirthDate(noctalia.getConfig("birthDate"))
    local birthDate = os.time({ year = by, month = bm, day = bd, hour = 0, min = 0, sec = 0 })
    local todayStart = os.time({ year = t.year, month = t.month, day = t.day, hour = 0, min = 0, sec = 0 })
    local daysLived = math.max(0, math.floor((todayStart - birthDate) / 86400))

    local obsM, obsD = observedBirthday(bm, bd, t.year)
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

    local totalYearDays = isLeapYear(t.year) and 366 or 365
    local yearPercent = math.floor((t.yday / totalYearDays) * 100 + 0.5)
    local daysLeftInYear = math.max(0, totalYearDays - t.yday)

    local mode = MODES[modeIndex]
    if mode == "days_lived" then
        return formatNumber(daysLived) .. "d"
    elseif mode == "years_days" then
        return string.format("%dy %dd", ageYears, daysSinceBday)
    elseif mode == "year_days_left" then
        return noctalia.tr("bar.days_left", { days = daysLeftInYear })
    else
        return string.format("%d • %d%%", t.year, yearPercent)
    end
end

local function render()
    local showIcon = noctalia.getConfig("showBarIcon")
    showIcon = (showIcon ~= false and showIcon ~= "false")

    local children = {}
    if showIcon then
        children[#children + 1] = ui.glyph({
            name = "hourglass",
            size = 14,
            color = "primary",
        })
    end

    children[#children + 1] = ui.label({
        text = computeBarText(),
        fontSize = 13,
        fontWeight = "medium",
        color = "on_surface",
    })

    local container = barWidget.isVertical() and ui.column or ui.row
    barWidget.render(container({
        align = "center",
        gap = 6,
    }, children))
end

function onClick()
    noctalia.togglePanel("zexorion/life-metrics:panel")
end

function onRightClick()
    modeIndex = (modeIndex % #MODES) + 1
    render()
end

function onConfigChanged()
    lastConfigMode = nil
    render()
end

function update()
    noctalia.setUpdateInterval(60000)
    render()
end
