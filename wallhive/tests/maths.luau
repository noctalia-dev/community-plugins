-- Tests for the pure modules. Run with any Luau CLI that resolves require("motion.luau")
-- from the plugin folder.
local motion = require("motion.luau")
local layouts = require("layouts.luau")
local checks = 0
local function ok(cond, message)
    checks += 1
    if not cond then error(message, 2) end
end
local function finite(x) return x == x and math.abs(x) < 1e7 end

-- Springs settle on the target, at any frame rate, without blowing up.
for _, dt in { 1 / 240, 1 / 144, 1 / 60, 0.05 } do
    for _, zeta in { 0.76, 0.8, 1 } do
        local x, v, peak = 0, 0, 0
        for _ = 1, math.ceil(1.2 / dt) do
            x, v = motion.spring(x, v, 100, 19, zeta, dt)
            peak = math.max(peak, x)
        end
        ok(math.abs(x - 100) < 0.05, `spring rests: {x} dt {dt} zeta {zeta}`)
        ok(peak < 112, `spring overshoot {peak}`)
    end
end
-- Same answer whether one big step or many small ones.
local a, av = motion.spring(0, 5, 10, 19, 0.8, 0.05)
local b, bv = 0, 5
for _ = 1, 50 do b, bv = motion.spring(b, bv, 10, 19, 0.8, 0.001) end
ok(math.abs(a - b) < 1e-6 and math.abs(av - bv) < 1e-4, "spring is frame-rate independent")
ok(motion.outBack(0) == 0 and math.abs(motion.outBack(1) - 1) < 1e-9, "outBack ends")
ok(motion.stagger(1, 1) == 1 and motion.stagger(0, 0) == 0, "stagger ends")
ok(motion.ripple(motion.RIPPLE_TIME, 3) == 0, "ripple ends")

local out = { x = 0, y = 0, h = 0, r = 0, o = 0, e = 0 }
for _, view in { "honeycomb", "slices", "fan", "grid", "bubbles" } do
    for _, n in { 0, 1, 2, 3, 17, 128, 5000 } do
        for _, size in { { 2900, 1560 }, { 1200, 600 }, { 800, 1500 } } do
            local g = layouts.new(view, n, size[1], size[2])
            local first, last = layouts.visible(g, 1, 0)
            ok(n > 0 or last < first, "nothing visible when empty")
            for i = 1, math.min(n, 300) do
                local fx, fy = 0, 0
                if not g.flat then fx, fy = layouts.home(g, i) end
                layouts.place(g, i, i, fx, fy, 0, 0, out)
                ok(finite(out.x) and finite(out.y) and out.h > 0 and out.o > 0.3, `{view} {n} item {i}`)
                if g.flat then ok(math.abs(out.x) < 0.01, "focused card is centred") end
                for _, m in { { 1, 0 }, { -1, 0 }, { 0, 1 }, { 0, -1 } } do
                    local to = layouts.step(g, i, m[1], m[2])
                    ok(to >= 1 and to <= n, `{view} step stays inside`)
                end
            end
            if not g.flat and n > 0 then
                ok(g.cols * g.rows >= n and g.cols * (g.rows - 1) < n, "rows hold every item")
                ok(g.contentW <= size[1] + 1, `{view} {n} fits the width`)
            end
        end
    end
end

-- Neighbours keep clear of the magnified cell and of each other.
for _, view in { "honeycomb", "grid", "bubbles" } do
    local g = layouts.new(view, 128, 2900, 1560)
    local i = g.cols * 2 + 3
    local fx, fy = layouts.home(g, i)
    local function half(k)
        layouts.place(g, k, 0, fx, fy, 0, 0, out)
        return out.x, out.h / g.ch * g.cw / 2
    end
    local x0, h0 = half(i)
    local x1, h1 = half(i + 1)
    local x2, h2 = half(i + 2)
    ok(x1 - x0 >= h0 + h1 - 1, `{view}: focus overlaps its neighbour by {h0 + h1 - (x1 - x0)}`)
    ok(x2 - x1 >= (h1 + h2) * 0.94, `{view}: neighbours overlap by {h1 + h2 - (x2 - x1)}`)
end

-- Slices move continuously and never overlap.
local g = layouts.new("slices", 40, 2900, 1560)
local prev
for step = 0, 400 do
    local pos = 10 + step / 200
    layouts.place(g, 11, pos, 0, 0, 0, 0, out)
    if prev then ok(math.abs(out.x - prev) < 25, `slices jump at {pos}: {out.x - prev}`) end
    prev = out.x
    local lastX, lastW
    for i = 5, 16 do
        layouts.place(g, i, pos, 0, 0, 0, 0, out)
        local w = layouts.sliceWidth(g, i - pos)
        if lastX then ok(math.abs((out.x - lastX) - (w + lastW) / 2 - 9) < 0.01, `slice gap at {pos}, item {i}`) end
        lastX, lastW = out.x, w
    end
end
print(`{checks} checks passed`)
