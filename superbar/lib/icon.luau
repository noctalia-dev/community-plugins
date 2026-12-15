--!nocheck
-- SVG builder for the SuperBar icon. Geometry follows KirinAu/LuckyBar's
-- StatusIcon.swift and ActivityMeter.swift (20x20 grid): battery ring open at the
-- bottom with volume dots, power glyph or percentage at the top, Wi-Fi in the
-- centre, GPU/disk bars on the left and CPU/memory bars on the right.

local M = {}

local SIDE = 20
local CENTER = 10
local RADIUS = 8.7
local RING_WIDTH = 1.9
local DIM = 0.28
local SWEEP = 244
local START = 212

local PT = 20 / 24
local BAR_LEADING = 4 * PT
local BAR_WIDTH = 4 * PT
local BAR_GAP = 2.5 * PT
local BAR_HEIGHT = 17 * PT
local BAR_RADIUS = 2 * PT
local BAR_TOP = (SIDE - BAR_HEIGHT) / 2
local BAR_BOTTOM = BAR_TOP + BAR_HEIGHT

local function f(v)
    return string.format("%.3f", v)
end

local function p(x, y)
    return f(x), f(SIDE - y)
end

local function ringPoint(r, t)
    local deg = START - SWEEP * t
    local rad = math.rad(deg)
    return CENTER + r * math.cos(rad), CENTER - r * math.sin(rad)
end

local function subtractGap(a, b, g0, g1, hasGap)
    local out = {}
    if b <= a then
        return out
    end
    if not hasGap then
        out[#out + 1] = { a, b }
        return out
    end
    if b <= g0 or a >= g1 then
        out[#out + 1] = { a, b }
        return out
    end
    if a < g0 then
        out[#out + 1] = { a, math.min(b, g0) }
    end
    if b > g1 then
        out[#out + 1] = { math.max(a, g1), b }
    end
    return out
end

local function arcSegments(r, color, opacity, width, t0, t1, g0, g1, hasGap)
    local out = {}
    for _, seg in ipairs(subtractGap(t0, t1, g0, g1, hasGap)) do
        local a, b = seg[1], seg[2]
        local x0, y0 = ringPoint(r, a)
        local x1, y1 = ringPoint(r, b)
        local delta = SWEEP * (b - a)
        local large = delta > 180 and 1 or 0
        out[#out + 1] = string.format(
            '<path d="M %s %s A %s %s 0 %d 1 %s %s" fill="none" stroke="%s" stroke-opacity="%s" stroke-width="%s" stroke-linecap="butt"/>',
            f(x0),
            f(y0),
            f(r),
            f(r),
            large,
            f(x1),
            f(y1),
            color,
            f(opacity),
            f(width)
        )
    end
    return table.concat(out)
end

local function capDot(r, t, color, opacity, width)
    local x, y = ringPoint(r, t)
    local radius = width / 2
    return string.format(
        '<circle cx="%s" cy="%s" r="%s" fill="%s" fill-opacity="%s"/>',
        f(x),
        f(y),
        f(radius),
        color,
        f(opacity)
    )
end

local function inGap(t, g0, g1, hasGap)
    return hasGap and t > g0 and t < g1
end

local function ringStroke(fraction, color, opacity, gap, hasGap)
    if fraction <= 0 then
        return ""
    end
    local out = {}
    out[#out + 1] = arcSegments(RADIUS, color, opacity, RING_WIDTH, 0, fraction, gap[1], gap[2], hasGap)

    out[#out + 1] = capDot(RADIUS, 0, color, opacity, RING_WIDTH)

    -- Round cap at the end of the arc (track end at t=1 or the progress tip),
    -- unless the top gap erased it. This applies even when a gap exists, so both
    -- bottom ends of the open ring stay round.
    local endT = math.min(fraction, 1)
    if endT > 0.0005 and not inGap(endT, gap[1], gap[2], hasGap) then
        out[#out + 1] = capDot(RADIUS, endT, color, opacity, RING_WIDTH)
    end
    return table.concat(out)
end

local BOLT = {
    { 10.9, 20 },
    { 7.6, 16.3 },
    { 9.6, 16.3 },
    { 9.1, 13.6 },
    { 12.4, 17.3 },
    { 10.4, 17.3 },
}

local function boltSvg(color)
    local parts = {}
    for _, pt in ipairs(BOLT) do
        local x, y = p(pt[1], pt[2])
        parts[#parts + 1] = string.format("%s %s", x, y)
    end
    return string.format('<path d="M %s Z" fill="%s"/>', table.concat(parts, " L "), color)
end

local function plugSvg(color)
    local prongY = SIDE - 18 - 2 -- = 0
    local bodyY = SIDE - 15.4 - 2.9
    local cordY = SIDE - 14.2 - 1.5
    return string.format(
        '<rect x="8.5" y="%s" width="0.9" height="2" fill="%s"/>'
            .. '<rect x="10.6" y="%s" width="0.9" height="2" fill="%s"/>'
            .. '<rect x="7.7" y="%s" width="4.6" height="2.9" rx="1.1" fill="%s"/>'
            .. '<rect x="9.5" y="%s" width="1" height="1.5" fill="%s"/>',
        f(prongY),
        color,
        f(prongY),
        color,
        f(bodyY),
        color,
        f(cordY),
        color
    )
end

local DIGIT_ADVANCE = 3.7
local DIGIT_TOP = 0.8

local DIGIT_PATHS = {
    ["0"] = "M 1.0 0 H 2.3 Q 3.3 0 3.3 1 V 4 Q 3.3 5 2.3 5 H 1.0 Q 0 5 0 4 V 1 Q 0 0 1.0 0 Z",
    ["1"] = "M 0.8 1.2 L 1.8 0.2 V 5",
    ["2"] = "M 0.2 1.1 Q 0.4 0 1.7 0 Q 3.2 0 3.2 1.3 Q 3.2 2.3 1.5 3.3 L 0.1 5 H 3.4",
    ["3"] = "M 0.3 0.9 Q 0.6 0 1.7 0 Q 3.2 0 3.2 1.2 Q 3.2 2.3 1.5 2.4 Q 3.4 2.5 3.4 3.7 Q 3.4 5 1.7 5 Q 0.5 5 0.0 4.1",
    ["4"] = "M 2.5 5 V 0 L 0.1 3.4 H 3.4",
    ["5"] = "M 3.2 0 H 0.5 L 0.3 2.3 Q 1.0 1.9 1.8 1.9 Q 3.3 1.9 3.3 3.45 Q 3.3 5 1.7 5 Q 0.6 5 0.0 4.2",
    ["6"] = "M 3.0 0.6 Q 2.4 0 1.6 0 Q 0.1 0 0.1 2.6 V 3.6 Q 0.1 5 1.7 5 Q 3.3 5 3.3 3.5 Q 3.3 2.1 1.8 2.1 Q 0.6 2.1 0.1 2.9",
    ["7"] = "M 0.1 0 H 3.3 L 1.4 5",
    ["8"] = "M 1.7 2.35 Q 0.25 2.3 0.25 1.15 Q 0.25 0 1.7 0 Q 3.15 0 3.15 1.15 Q 3.15 2.3 1.7 2.35 Q 0.05 2.4 0.05 3.7 Q 0.05 5 1.7 5 Q 3.35 5 3.35 3.7 Q 3.35 2.4 1.7 2.35 Z",
    ["9"] = "M 0.4 4.4 Q 1.0 5 1.8 5 Q 3.3 5 3.3 2.4 V 1.4 Q 3.3 0 1.7 0 Q 0.1 0 0.1 1.5 Q 0.1 2.9 1.6 2.9 Q 2.8 2.9 3.3 2.1",
}

local function percentSvg(percent, color)
    local text = tostring(percent)
    local scale = percent >= 100 and (6.2 / 7.2) or 1
    local totalW = (#text * DIGIT_ADVANCE - 0.4) * scale
    local startX = CENTER - totalW / 2
    local out = {}
    for i = 1, #text do
        local ch = text:sub(i, i)
        local path = DIGIT_PATHS[ch]
        if path ~= nil then
            local tx = startX + (i - 1) * DIGIT_ADVANCE * scale
            out[#out + 1] = string.format(
                '<path transform="translate(%s %s) scale(%s)" d="%s" fill="none" stroke="%s" stroke-width="1.05" stroke-linecap="round" stroke-linejoin="round"/>',
                f(tx),
                f(DIGIT_TOP),
                f(scale),
                path,
                color
            )
        end
    end
    return table.concat(out), totalW
end

local function gapHalfAngle(contentWidth)
    local ratio = math.min((contentWidth / 2 + 1) / RADIUS, 1)
    return math.deg(math.asin(ratio))
end

-- ── Wi-Fi ────────────────────────────────────────────────────────────────

local function wifiSvg(wifi, ink, showWifi)
    if not showWifi then
        return ""
    end
    local connected = wifi ~= nil and wifi.connected == true
    local bars = connected and (wifi.bars or 0) or 0

    local function colorOpacity(bar)
        if bars >= bar then
            return f(1)
        end
        return f(DIM)
    end

    local out = {}
    local ax, ay = 10, 13.3
    out[#out + 1] = string.format(
        '<circle cx="%s" cy="%s" r="1.15" fill="%s" fill-opacity="%s"/>',
        f(ax),
        f(ay),
        ink,
        colorOpacity(1)
    )

    for _, spec in ipairs({ { 2, 3.3 }, { 3, 6.0 } }) do
        local bar, r = spec[1], spec[2]
        local dx = r * math.sin(math.rad(45))
        local dy = r * math.cos(math.rad(45))
        local x1, y1 = ax - dx, ay - dy
        local x2, y2 = ax + dx, ay - dy
        out[#out + 1] = string.format(
            '<path d="M %s %s A %s %s 0 0 1 %s %s" fill="none" stroke="%s" stroke-opacity="%s" stroke-width="1.6" stroke-linecap="round"/>',
            f(x1),
            f(y1),
            f(r),
            f(r),
            f(x2),
            f(y2),
            ink,
            colorOpacity(bar)
        )
    end

    if not connected then
        local sx, sy = p(6.6, 12.6)
        local ex, ey = p(13.8, 5.8)
        out[#out + 1] = string.format(
            '<path d="M %s %s L %s %s" fill="none" stroke="%s" stroke-width="1.5" stroke-linecap="round"/>',
            sx,
            sy,
            ex,
            ey,
            ink
        )
    end
    return table.concat(out)
end

local function volumeSvg(volume, muted, color, showDots)
    if not showDots then
        return ""
    end
    local level = muted and 0 or (tonumber(volume) or 0)
    level = math.max(0, math.min(1, level))
    local out = {}
    for i = 0, 3 do
        local angle = math.rad(237 + i * 22)
        local x = CENTER + RADIUS * math.cos(angle)
        local y = CENTER - RADIUS * math.sin(angle)
        local fill = math.max(0, math.min(1, level * 4 - i))
        local alpha = DIM + (1 - DIM) * fill
        out[#out + 1] = string.format(
            '<circle cx="%s" cy="%s" r="1.1" fill="%s" fill-opacity="%s"/>',
            f(x),
            f(y),
            color,
            f(alpha)
        )
    end
    return table.concat(out)
end

local function roundedBarTrack(x, color)
    return string.format(
        '<rect x="%s" y="%s" width="%s" height="%s" rx="%s" fill="%s" fill-opacity="%s"/>',
        f(x),
        f(BAR_TOP),
        f(BAR_WIDTH),
        f(BAR_HEIGHT),
        f(BAR_RADIUS),
        color,
        f(DIM)
    )
end

local function roundedBarFill(x, level, color)
    level = math.max(0, math.min(1, tonumber(level) or 0))
    local h = math.max(2 * PT, BAR_HEIGHT * level)
    local yTop = BAR_BOTTOM - h
    local w = BAR_WIDTH
    local r = BAR_RADIUS
    local xl, xr = x, x + w
    local bottom = BAR_BOTTOM

    -- Fill starts at the bottom and is clipped by the rounded track. Once it
    -- reaches the track's top corner radius its top corners follow those arcs.
    if yTop < BAR_TOP + r then
        local dy = BAR_TOP + r - yTop
        local half = math.sqrt(math.max(0, r * r - dy * dy))
        local inset = r - half
        local d = string.format(
            "M %s %s L %s %s A %s %s 0 0 1 %s %s L %s %s Q %s %s %s %s L %s %s Q %s %s %s %s L %s %s A %s %s 0 0 1 %s %s Z",
            f(xl + inset),
            f(yTop),
            f(xr - inset),
            f(yTop),
            f(r),
            f(r),
            f(xr),
            f(BAR_TOP + r),
            f(xr),
            f(bottom - r),
            f(xr),
            f(bottom),
            f(xr - r),
            f(bottom),
            f(xl + r),
            f(bottom),
            f(xl),
            f(bottom),
            f(xl),
            f(bottom - r),
            f(xl),
            f(BAR_TOP + r),
            f(r),
            f(r),
            f(xl + inset),
            f(yTop)
        )
        return string.format('<path d="%s" fill="%s"/>', d, color)
    end

    local d = string.format(
        "M %s %s L %s %s L %s %s Q %s %s %s %s L %s %s Q %s %s %s %s Z",
        f(xl),
        f(yTop),
        f(xr),
        f(yTop),
        f(xr),
        f(bottom - r),
        f(xr),
        f(bottom),
        f(xr - r),
        f(bottom),
        f(xl + r),
        f(bottom),
        f(xl),
        f(bottom),
        f(xl),
        f(bottom - r)
    )
    return string.format('<path d="%s" fill="%s"/>', d, color)
end

--- opts:
---   showGpu, showDisk, showCpu, showMem, showWifi, showVolume  bool
function M.build(opts)
    opts = opts or {}
    local pal = opts.palette or {}
    local ink = pal.on_surface or "#e6e6e6"
    local green = pal.green or "#34c759"
    local red = pal.red or "#ff3b30"
    local yellow = pal.yellow or "#ffcc00"

    local battery = type(opts.battery) == "table" and opts.battery or nil
    local percent = battery and math.max(0, math.min(100, math.floor((tonumber(battery.percent) or 0) + 0.5))) or nil

    local ringColor = ink
    local ringFraction = 1
    if battery ~= nil then
        ringFraction = math.max(0, math.min(1, (tonumber(battery.percent) or 0) / 100))
        if battery.charging or battery.plug then
            ringColor = green
        elseif battery.lowPower then
            ringColor = yellow
        elseif (tonumber(battery.percent) or 0) <= 20 then
            ringColor = red
        end
    end

    local hasGap = false
    local gap = { 0.5, 0.5 }
    local topContent = ""
    if battery ~= nil and percent ~= nil then
        local onPower = battery.charging or battery.plug
        local contentWidth
        if onPower then
            contentWidth = 5.3
        else
            local _, w = percentSvg(percent, ink)
            contentWidth = w
        end
        local half = gapHalfAngle(contentWidth)
        local d = half / SWEEP
        gap = { 0.5 - d, 0.5 + d }
        hasGap = true

        if onPower then
            if battery.charging then
                topContent = boltSvg(ink)
            else
                topContent = plugSvg(ink)
            end
        else
            topContent = percentSvg(percent, ink)
        end
    end

    local leftBars = {}
    if opts.showGpu ~= false then
        leftBars[#leftBars + 1] = { level = opts.gpu or 0, color = opts.gpuColor or ink }
    end
    if opts.showDisk ~= false then
        leftBars[#leftBars + 1] = { level = opts.disk or 0, color = opts.diskColor or ink }
    end
    local rightBars = {}
    if opts.showCpu ~= false then
        rightBars[#rightBars + 1] = { level = opts.cpu or 0, color = opts.cpuColor or ink }
    end
    if opts.showMem ~= false then
        rightBars[#rightBars + 1] = { level = opts.mem or 0, color = opts.memColor or ink }
    end

    local out = {}

    for i, bar in ipairs(leftBars) do
        local x = (i - 1) * (BAR_WIDTH + BAR_GAP)
        out[#out + 1] = roundedBarTrack(x, ink)
        out[#out + 1] = roundedBarFill(x, bar.level, bar.color)
    end
    local leftWidth = 0
    if #leftBars > 0 then
        leftWidth = #leftBars * BAR_WIDTH + (#leftBars - 1) * BAR_GAP + BAR_LEADING
    end

    local iconParts = {}
    -- Track: draw arcs and round caps opaque inside one opacity group, so the
    -- translucent track never doubles up where a cap overlaps the arc.
    iconParts[#iconParts + 1] = string.format(
        '<g opacity="%s">%s</g>',
        f(DIM),
        ringStroke(1, ink, 1, gap, hasGap)
    )
    iconParts[#iconParts + 1] = ringStroke(ringFraction, ringColor, 1, gap, hasGap)
    iconParts[#iconParts + 1] = topContent
    iconParts[#iconParts + 1] = wifiSvg(opts.wifi, ink, opts.showWifi ~= false)
    iconParts[#iconParts + 1] = volumeSvg(opts.volume or 0, opts.muted == true, opts.dotColor or ink, opts.showVolume ~= false)
    if leftWidth > 0 then
        out[#out + 1] = string.format('<g transform="translate(%s 0)">%s</g>', f(leftWidth), table.concat(iconParts))
    else
        out[#out + 1] = table.concat(iconParts)
    end

    local width = leftWidth + SIDE
    if #rightBars > 0 then
        local x = leftWidth + SIDE + BAR_LEADING
        for _, bar in ipairs(rightBars) do
            out[#out + 1] = roundedBarTrack(x, ink)
            out[#out + 1] = roundedBarFill(x, bar.level, bar.color)
            x += BAR_WIDTH + BAR_GAP
        end
        width = x - BAR_GAP
    end

    local svg = string.format(
        '<svg xmlns="http://www.w3.org/2000/svg" width="%s" height="%s" viewBox="0 0 %s %s">%s</svg>',
        f(width),
        f(SIDE),
        f(width),
        f(SIDE),
        table.concat(out)
    )
    return svg, width, SIDE
end

return M
