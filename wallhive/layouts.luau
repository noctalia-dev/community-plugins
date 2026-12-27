--!strict
-- Pure layout maths. Every view answers one question: where is item i right now?
-- Positions are centres relative to the middle of the stage; h is the painted height.

local layouts = {}

export type Geometry = {
    view: string, n: number, flat: boolean, hive: boolean, W: number, H: number,
    cols: number, rows: number, cw: number, ch: number, rowStep: number, swell: number,
    contentW: number, contentH: number,
}
export type Place = { x: number, y: number, h: number, r: number, o: number, e: number }

-- Shape of the baked thumbnails (see service.luau).
layouts.HEX_RATIO = 520 / 600
layouts.SLICE = { h = 800, narrow = 170, wide = 1050, slant = 150 }
layouts.CARD_RATIO = 1.6
layouts.FAN_RATIO = 0.75

local GAP = 9

-- Biggest cells that show everything at once, or the smallest allowed ones, which then pan.
local function fit(g: Geometry, maxCell: number, minCell: number, shape: (cw: number) -> (number, number))
    local cw = maxCell
    while true do
        local ch, step = shape(cw)
        local offset = g.hive and 0.5 or 0
        local cols = math.max(1, math.floor(g.W * 0.95 / cw - offset))
        -- Few items: use a block about as wide as the screen instead of one long row.
        cols = math.min(cols, math.max(1, math.ceil(math.sqrt(g.n * g.W / g.H * step / cw))))
        local rows = math.max(1, math.ceil(g.n / cols))
        local height = (rows - 1) * step + ch
        if height <= g.H * 0.87 or cw <= minCell then
            if height > g.H * 0.87 then
                cols = math.max(1, math.floor(g.W * 0.95 / cw - offset))
                rows = math.max(1, math.ceil(g.n / cols))
                height = (rows - 1) * step + ch
            end
            g.cw, g.ch, g.rowStep, g.cols, g.rows = cw, ch, step, cols, rows
            g.contentW = (cols + (rows > 1 and offset or 0)) * cw
            g.contentH = height
            -- Grow the selected cell only as far as keeps it on screen in a corner.
            local marginX = math.max(g.W * 0.025, (g.W - g.contentW) / 2)
            local marginY = math.max(g.H * 0.065, (g.H - g.contentH) / 2)
            g.swell = math.clamp(0.1 + 2 * math.min(marginX / cw, marginY / ch), 0.3, g.hive and 0.94 or 0.42)
            return
        end
        cw = math.max(minCell, cw - 5)
    end
end

function layouts.new(view: string, n: number, W: number, H: number): Geometry
    local g: Geometry = {
        view = view, n = n, flat = view == "slices" or view == "fan",
        hive = view == "honeycomb" or view == "bubbles", -- staggered rows and a strong magnifier
        W = W, H = H,
        cols = math.max(1, n), rows = 1, cw = 1, ch = 1, rowStep = 0, swell = 0, contentW = 0, contentH = 0,
    }
    local unit = H / 1000
    if view == "honeycomb" then
        fit(g, 330 * unit, 112 * unit, function(cw)
            local ch = cw / layouts.HEX_RATIO
            return ch, ch * 0.75
        end)
    elseif view == "bubbles" then
        fit(g, 330 * unit, 112 * unit, function(cw)
            return cw, cw * math.sqrt(3) / 2 -- circles packed as tightly as they go
        end)
    elseif view == "grid" then
        fit(g, 460 * unit, 215 * unit, function(cw)
            return cw / layouts.CARD_RATIO, cw / layouts.CARD_RATIO
        end)
    elseif view == "slices" then
        g.ch = H * 0.74
        g.cw = g.ch * layouts.SLICE.narrow / layouts.SLICE.h + GAP
    else
        g.ch = H * 0.50
        g.cw = g.ch * layouts.FAN_RATIO
    end
    return g
end

-- Resting centre of item i (1-based) in the honeycomb, the bubbles and the grid, before camera and lens.
function layouts.home(g: Geometry, i: number): (number, number)
    local row = (i - 1) // g.cols
    local col = (i - 1) % g.cols
    local x = -g.contentW / 2 + (col + 0.5) * g.cw
    if g.hive and row % 2 == 1 then
        x += g.cw / 2
    end
    return x, -g.contentH / 2 + g.ch / 2 + row * g.rowStep
end

-- Where the camera should rest so that a point is comfortably in view.
function layouts.camera(g: Geometry, x: number, y: number): (number, number)
    local overX = math.max(0, (g.contentW - g.W * 0.95) / 2)
    local overY = math.max(0, (g.contentH - g.H * 0.87) / 2)
    return math.clamp(x, -overX, overX), math.clamp(y, -overY, overY)
end

-- First and last item that can be on screen. pos is the focused index for the flat views.
function layouts.visible(g: Geometry, pos: number, camY: number): (number, number)
    if g.n == 0 then
        return 1, 0
    end
    if g.view == "slices" then
        local reach = math.ceil((g.W / 2) / g.cw) + 1
        return math.max(1, math.floor(pos) - reach), math.min(g.n, math.ceil(pos) + reach)
    elseif g.view == "fan" then
        return math.max(1, math.floor(pos) - 9), math.min(g.n, math.ceil(pos) + 9)
    end
    local top = -g.contentH / 2
    local first = math.floor((camY - g.H / 2 - top) / g.rowStep) - 2
    local last = math.ceil((camY + g.H / 2 - top) / g.rowStep) + 2
    return math.clamp(first * g.cols + 1, 1, g.n), math.clamp((last + 1) * g.cols, 1, g.n)
end

-- Magnifier around (fx, fy): the focused cell grows and the ones around it make room.
local function lens(g: Geometry, i: number, fx: number, fy: number, camX: number, camY: number, out: Place)
    local x, y = layouts.home(g, i)
    local dx, dy = (x - fx) / g.cw, (y - fy) / g.cw
    local hive = g.hive
    if not hive then
        dy *= layouts.CARD_RATIO
    end
    local v2 = dx * dx + dy * dy
    local v = math.sqrt(v2)
    local grow, push
    if hive then
        grow = 0.89 + g.swell * math.exp(-v2 / 0.36)
        push = 0.6 * g.swell * (1 - math.exp(-v2 / 0.2)) * math.exp(-v2 / 16)
    else
        grow = 0.91 + g.swell * math.exp(-v2 / 0.36)
        push = 0.4 * g.swell * (1 - math.exp(-v2 / 0.2)) * math.exp(-v2 / 7)
    end
    if v > 0.0001 then
        x += dx / v * push * g.cw
        y += dy / v * push * (hive and g.cw or g.ch)
    end
    out.x, out.y, out.h, out.r, out.o, out.e = x - camX, y - camY, g.ch * grow, 0, 1, math.exp(-v2 / 0.36)
end

local function ease(t: number): number
    t = math.clamp(t, 0, 1)
    return t * t * (3 - 2 * t)
end

-- Painted body width of a slice whose distance from the focus is d.
function layouts.sliceWidth(g: Geometry, d: number): number
    local s = layouts.SLICE
    local open = ease(1 - math.abs(d))
    return g.ch * (s.narrow + (s.wide - s.narrow) * open) / s.h
end

local function slices(g: Geometry, i: number, pos: number, out: Place)
    local base = math.floor(pos)
    local f = pos - base
    local w0, w1 = layouts.sliceWidth(g, -f), layouts.sliceWidth(g, 1 - f)
    local narrow = layouts.sliceWidth(g, 2)
    local span = (w0 + w1) / 2 + GAP
    local left = -f * span
    local right = left + span
    local x
    if i <= base then
        x = left
        if i < base then
            x -= (w0 + narrow) / 2 + GAP + (base - 1 - i) * (narrow + GAP)
        end
    else
        x = right
        if i > base + 1 then
            x += (w1 + narrow) / 2 + GAP + (i - base - 2) * (narrow + GAP)
        end
    end
    local d = math.abs(i - pos)
    out.x, out.y, out.h, out.r, out.o = x, 0, g.ch, 0, math.clamp(1.12 - d * 0.045, 0.35, 1)
    out.e = ease(1 - d)
end

local function fan(g: Geometry, i: number, pos: number, out: Place)
    local d = i - pos
    local near = math.min(1, math.abs(d))
    local a = math.rad((d + (d < 0 and -1 or 1) * near * 0.75) * 6.6)
    local radius = g.H * 1.45
    local lift = ease(1 - math.abs(d))
    out.x = math.sin(a) * radius
    out.y = (1 - math.cos(a)) * radius + g.H * 0.06 - lift * g.H * 0.08
    out.h = g.ch * (1 + 0.30 * lift)
    out.r = math.deg(a)
    out.o = math.clamp(9.5 - math.abs(d), 0, 1)
    out.e = lift
end

-- Writes the place of item i into `out`, so a frame allocates nothing here.
function layouts.place(g: Geometry, i: number, pos: number, fx: number, fy: number, camX: number, camY: number, out: Place)
    if g.view == "slices" then
        slices(g, i, pos, out)
    elseif g.view == "fan" then
        fan(g, i, pos, out)
    else
        lens(g, i, fx, fy, camX, camY, out)
    end
end

-- The item reached from i by an arrow key.
function layouts.step(g: Geometry, i: number, dx: number, dy: number): number
    if g.n == 0 then
        return 0
    end
    if g.flat then
        return math.clamp(i + dx + dy * 5, 1, g.n)
    end
    if dy == 0 then
        return math.clamp(i + dx, 1, g.n)
    end
    local target = i + dy * g.cols
    if target < 1 then
        return i
    elseif target > g.n then
        -- Below the last full row: drop to the end if there is a shorter row underneath.
        return (i - 1) // g.cols < g.rows - 1 and g.n or i
    end
    return target
end

return layouts
