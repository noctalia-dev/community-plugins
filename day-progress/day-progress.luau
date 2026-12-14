local DAY = 86400

local startStr = noctalia.getConfig("start_time")
local endStr   = noctalia.getConfig("end_time")

local function parseTime(s, fallback)
    local h, m = tostring(s or ""):match("^%s*(%d+):(%d+)%s*$")
    h, m = tonumber(h), tonumber(m)
    if not h or not m or h > 23 or m > 59 then
        return fallback
    end
    return h * 3600 + m * 60
end

local startT = parseTime(startStr, 0)
local endT   = parseTime(endStr, DAY - 60)

local function progress(startT, endT)
    local T = os.date("*t")
    local now = T.hour * 3600 + T.min * 60 + T.sec
    local delta = endT - startT

    if delta <= 0 then
        delta = delta + DAY
    end

    local elapsed = (now - startT) % DAY
    if elapsed <= delta then
        return elapsed / delta
    end

    local sinceEnd, untilStart = elapsed - delta, DAY - elapsed
    return (untilStart < sinceEnd) and 0 or 1
end

local function render()
    local p = progress(startT, endT)
    local percentage = math.floor(p * 100 + 0.5)
    local tip = string.format("%s → %s · %d%%", startStr, endStr, percentage)

    if barWidget.isVertical() then
        barWidget.render(ui.column({ align = "center", tooltip = tip },
         {ui.label({ text = percentage .. "%"}),
        }))
        return
    end

    local elements = {
        ui.progress({
            progress = p,
            width    = noctalia.getConfig("bar_width"),
            height   = noctalia.getConfig("bar_height"),
            radius   = noctalia.getConfig("bar_radius"),
            fill     = "primary",
            track    = "on_surface/0.2",
        }),
    }
    if noctalia.getConfig("show_percent") then
        table.insert(elements, ui.label({ text = percentage .. "%" }))
    end

    barWidget.render(ui.row({ gap = 8, align = "center", tooltip = tip }, elements))
end

function update()
    noctalia.setUpdateInterval(30000)
    render()
end