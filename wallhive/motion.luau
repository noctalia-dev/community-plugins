--!strict
-- Pure motion maths. Nothing in here touches the shell, so tests can run it directly.

local motion = {}

-- Exact solution of a damped spring over dt seconds, so it is stable at any frame rate.
-- zeta = 1 glides in without overshoot, below 1 it bounces.
function motion.spring(x: number, v: number, target: number, omega: number, zeta: number, dt: number): (number, number)
    local d = x - target
    local e = math.exp(-zeta * omega * dt)
    if zeta >= 0.999 then
        local c = v + omega * d
        return target + (d + c * dt) * e, (v - omega * c * dt) * e
    end
    local w = omega * math.sqrt(1 - zeta * zeta)
    local cos, sin = math.cos(w * dt), math.sin(w * dt)
    local b = (v + zeta * omega * d) / w
    local nd = e * (d * cos + b * sin)
    return target + nd, e * ((b * w) * cos - (d * w) * sin) - zeta * omega * nd
end

function motion.smooth(t: number): number
    t = math.clamp(t, 0, 1)
    return t * t * (3 - 2 * t)
end

function motion.outQuint(t: number): number
    return 1 - (1 - math.clamp(t, 0, 1)) ^ 5
end

-- Overshoots a little past 1, then lands on it.
function motion.outBack(t: number): number
    t = math.clamp(t, 0, 1) - 1
    return 1 + 2.4 * t * t * t + 1.4 * t * t
end

motion.RIPPLE_TIME = 0.75

-- Extra scale for something `dist` cells away, `t` seconds after a ripple started.
function motion.ripple(t: number, dist: number): number
    if t < 0 or t >= motion.RIPPLE_TIME then
        return 0
    end
    local ring = (dist - t * 15) / 1.1
    return 0.13 * math.exp(-ring * ring) * (1 - t / motion.RIPPLE_TIME)
end

-- Staggered progress: things near the focus (near = 0) start first, far ones (near = 1) last.
function motion.stagger(t: number, near: number): number
    return math.clamp(t * 1.45 - 0.45 * math.clamp(near, 0, 1), 0, 1)
end

return motion
