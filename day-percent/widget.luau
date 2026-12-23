--!nonstrict
-- Bar widget: how much of the day has passed, from midnight to midnight or
-- between a custom start and end time.
-- style = "bar":  a track that fills left to right, or bottom to top on a vertical bar.
--         "ring": a ring that fills clockwise from the top.
--         "pie":  a disc that fills clockwise from the top.
--         "circle":    a circle that fills up from the bottom, like a glass.
--         "hourglass": a bar pinched in the middle; the top drains while the bottom fills
--                      (left to right on a horizontal bar).

local TRACK = "on_surface_variant/0.25"
local GLASS = "outline_variant" -- opaque, because the slices of the glass overlap
local TIMER_CORNER = 3 -- small, so the ends of the hourglass look nearly flat
local DAY = 86400
local SLICE = 0.5 -- height of the slices that make up the circle and hourglass

local rendered = nil

local function cfg(key, default)
    local v = noctalia.getConfig(key)
    if v == nil then return default end
    return v
end

-- Uses the wall clock, so 12:00 is 50% even on days when DST changes.
local function secondsToday()
    local t = os.date("*t")
    return t.hour * 3600 + t.min * 60 + t.sec
end

-- "9:30" or "09:30" to seconds since midnight. "24:00" is the end of the day.
-- Anything that is not a time gives the default.
local function parseTime(text, default)
    local h, m = tostring(text):match("^%s*(%d%d?):(%d%d)%s*$")
    if not h then return default end
    local secs = tonumber(h) * 3600 + tonumber(m) * 60
    if tonumber(m) > 59 or secs > DAY then return default end
    return secs
end

-- Where `now` is in the range from start to finish: seconds elapsed, length of the
-- range, and "during", "before" or "after". The range may cross midnight, and the
-- same start and finish means 24 hours. Outside it, the range counts as done until
-- midnight, then as not started. One that crosses midnight stays done until it restarts.
local function progress(now, start, finish)
    local length = (finish - start) % DAY
    if length == 0 then length = DAY end
    local elapsed = (now - start) % DAY
    if elapsed < length then return elapsed, length, "during" end
    if now < start and start + length <= DAY then return 0, length, "before" end
    return length, length, "after"
end

local function clock(secs)
    return string.format("%02d:%02d", secs // 3600, secs % 3600 // 60)
end

local function drawBar(frac, vertical, length, thickness, color)
    local filled = math.floor(length * frac + 0.5)
    local fill = ui.box({
        key = "fill", radius = thickness / 2, fill = color,
        width = vertical and thickness or filled,
        height = vertical and filled or thickness,
    })
    local rest = ui.box({
        key = "rest", fill = "primary/0",
        width = vertical and thickness or length - filled,
        height = vertical and length - filled or thickness,
    })
    local track = vertical and ui.column or ui.row
    return track({ key = "track", gap = 0, radius = thickness / 2, fill = TRACK },
        vertical and { rest, fill } or { fill, rest })
end

local function drawRing(frac, size, color)
    return ui.ring({
        key = "ring", progress = frac, thickness = math.max(3, math.floor(size / 6)),
        track = TRACK, fill = color, width = size, height = size,
    })
end

-- Stacks nodes on top of each other. Each one is centered in its own width x height
-- cell and moved with translateX/Y; the negative gap overlays the cells.
local function overlay(key, width, height, layers)
    local cells = {}
    for i, node in ipairs(layers) do
        cells[i] = ui.column({ key = "layer-" .. i, width = width, height = height,
            align = "center", justify = "center" }, { node })
    end
    return ui.column({ key = key, width = width, height = height, gap = -height,
        align = "center", justify = "center" }, cells)
end

-- A box spanning from..to along the main axis (offsets from the center), `across` wide.
local function segment(key, from, to, across, color, vertical)
    local mid = (from + to) / 2
    return ui.box({
        key = key, fill = color,
        width = vertical and across or to - from,
        height = vertical and to - from or across,
        translateX = vertical and 0 or mid,
        translateY = vertical and mid or 0,
    })
end

-- Fills a shape from `bottom` up to `top` (offsets from the center along the main
-- axis) until `frac` of its area is covered. widthAt(y) is the shape's width there.
-- Returns the position of the surface.
local function fillShape(layers, key, top, bottom, widthAt, frac, color, vertical)
    local count = math.max(1, math.floor((bottom - top) / SLICE + 0.5))
    local h = (bottom - top) / count
    local widths, total = {}, 0
    for i = 1, count do
        widths[i] = widthAt(bottom - (i - 0.5) * h)
        total += widths[i]
    end
    local left = total * frac
    local surface = bottom
    local i = 1
    while i <= count and left > 0 do
        -- Slices of equal width are drawn as one box.
        local w, first = widths[i], i
        while i < count and math.abs(widths[i + 1] - w) < 0.01 do i += 1 end
        local slices = math.min(i - first + 1, left / w)
        left -= w * slices
        local start = bottom - (first - 1) * h
        surface = start - slices * h
        -- Reach a pixel into wider neighbors so no seams show at fractional scales.
        local from, to = surface, start
        if first > 1 and widths[first - 1] > w then to = math.min(bottom, to + 1) end
        if i < count and left > 0 and widths[i + 1] > w then from = math.max(top, from - 1) end
        table.insert(layers, segment(key .. "-" .. first, from, to, w, color, vertical))
        i += 1
    end
    return surface
end

local function drawCircle(frac, size, color)
    local radius = size / 2
    local layers = { ui.box({ key = "disc", width = size, height = size, radius = radius, fill = TRACK }) }
    fillShape(layers, "fill", -radius, radius, function(y)
        return 2 * math.sqrt(math.max(0.01, radius * radius - y * y))
    end, frac, color, true)
    return overlay("circle", size, size, layers)
end

local function drawHourglass(frac, vertical, length, thickness, color)
    local half, radius = length / 2, TIMER_CORNER
    local neck, pinch = 3, math.min(thickness * 0.8, half - radius)
    local function widthAt(y)
        local d = math.abs(y)
        if d < pinch then -- smooth curve from the neck out to the full width
            local t = d / pinch
            return neck + (thickness - neck) * t * t * (3 - 2 * t)
        elseif d > half - radius then -- rounded end
            local e = d - (half - radius)
            return thickness - 2 * radius + 2 * math.sqrt(math.max(0, radius * radius - e * e))
        end
        return thickness
    end
    local layers = {}
    fillShape(layers, "glass", -half, half, widthAt, 1, GLASS, vertical)
    fillShape(layers, "top", -half, 0, widthAt, 1 - frac, color, vertical)
    local surface = fillShape(layers, "bottom", 0, half, widthAt, frac, color, vertical)
    if surface > 0 then -- the falling stream
        table.insert(layers, segment("stream", 0, surface, 1, color, vertical))
    end
    return overlay("hourglass", vertical and thickness or length,
        vertical and length or thickness, layers)
end

-- ui.ring has rounded ends, which would hide the gap in a solid pie, so the
-- slice is a fan of thin overlapping spokes on top of a disc.
local function drawPie(frac, size, color)
    local radius = size / 2
    local width = 2
    local step = 360 / math.max(60, math.ceil(math.pi * size))
    local layers = { ui.box({ key = "disc", width = size, height = size, radius = radius, fill = TRACK }) }
    local function spoke(i, degrees)
        local a = math.rad(degrees)
        table.insert(layers, ui.box({
            key = "spoke-" .. i, width = width, height = radius, fill = color, rotation = degrees,
            translateX = math.sin(a) * radius / 2, translateY = -math.cos(a) * radius / 2,
        }))
    end
    local sweep = 360 * frac
    local count = math.floor(sweep / step)
    for i = 0, count do spoke(i, i * step) end
    spoke("end", sweep)
    return overlay("pie", size, size, layers)
end

-- The text next to the shape. A vertical bar is narrow, so there it is stacked:
-- "2h 51m" becomes "2h" over "51m", and "13% left" becomes "13%" over "left".
local function textParts(mode, percent, hoursLeft, minutesLeft)
    if mode == "percent" then
        return { percent .. "%" }
    elseif mode == "percent_left" then
        return { (100 - percent) .. "%", "left" }
    elseif mode == "time_left" then
        if hoursLeft == 0 then return { minutesLeft .. "m" } end
        return { hoursLeft .. "h", string.format("%02dm", minutesLeft) }
    end
    return {}
end

local function drawText(parts, vertical)
    local lines = vertical and parts or { table.concat(parts, " ") }
    local labels = {}
    for i, line in ipairs(lines) do
        labels[i] = ui.label({ key = "text-" .. i, text = line, fontSize = 11, color = "on_surface" })
    end
    return ui.column({ key = "text", gap = 0, align = "center" }, labels)
end

local function render()
    local start, finish = parseTime(cfg("start_time", "00:00"), 0), parseTime(cfg("end_time", "24:00"), DAY)
    local elapsed, total, state = progress(secondsToday(), start, finish)
    local frac = elapsed / total
    local percent = math.floor(frac * 100)
    local left = math.ceil((total - elapsed) / 60)
    local hoursLeft, minutesLeft = left // 60, left % 60
    local visible = state == "during" or cfg("outside_hours", "show") ~= "hide"
    local vertical = barWidget.isVertical()

    local style, text = cfg("style", "bar"), cfg("text", "percent")
    local length, thickness = cfg("length", 80), cfg("thickness", 8)
    local size = cfg("size", 22)
    local timerLength, timerWidth = cfg("timer_length", 48), cfg("timer_width", 20)
    local color = cfg("fill_color", "primary")
    if cfg("end_color_enabled", false) and frac * 100 >= 100 - cfg("end_color_percent", 10) then
        color = cfg("end_color", "error")
    end

    -- Redraw only when the minute or a setting changes.
    local sig = table.concat({ left, state, start, finish, tostring(visible), style, text, length, thickness, size,
        timerLength, timerWidth, color, tostring(vertical) }, "/")
    if sig == rendered then return end
    rendered = sig

    barWidget.setVisible(visible)
    if not visible then return end

    local children = {}
    if style == "ring" then
        table.insert(children, drawRing(frac, size, color))
    elseif style == "pie" then
        table.insert(children, drawPie(frac, size, color))
    elseif style == "circle" then
        table.insert(children, drawCircle(frac, size, color))
    elseif style == "hourglass" then
        table.insert(children, drawHourglass(frac, vertical, timerLength, timerWidth, color))
    else
        table.insert(children, drawBar(frac, vertical, length, thickness, color))
    end
    local parts = textParts(text, percent, hoursLeft, minutesLeft)
    if #parts > 0 then table.insert(children, drawText(parts, vertical)) end

    local range = total == DAY and "the day" or clock(start) .. " to " .. clock(finish)
    local second = string.format("%dh %02dm left", hoursLeft, minutesLeft)
    if state == "before" then second = "Starts at " .. clock(start) end
    if state == "after" then second = "Ended at " .. clock(finish) end
    barWidget.setTooltip(string.format("%d%% of %s has passed\n%s", percent, range, second))
    barWidget.render((vertical and ui.column or ui.row)({ gap = 5, align = "center" }, children))
end

noctalia.setUpdateInterval(3000)
function update() render() end

render()
