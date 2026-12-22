--!nonstrict
-- Small eased animations, driven by the clock rather than by frame count, so
-- they take the same time at any refresh rate.
--
-- Each named value runs from 0 to 1 and chases its target. With animations
-- turned off in Noctalia, values jump straight to their targets.

local M = {}

local values = {} -- name -> { value, target, ms }

local speed = 1 -- 0 when animations are off

-- Reads Noctalia's own animation settings.
function M.configure()
    speed = 0
    if noctalia.getSetting("shell.animation.enabled") ~= false then
        speed = math.max(0, tonumber(noctalia.getSetting("shell.animation.speed")) or 1)
    end
end

-- Moves `name` towards `target`, covering most of the way in `ms`.
function M.to(name, target, ms)
    local entry = values[name]
    if not entry then
        if target == 0 then
            return
        end
        entry = { value = 0, target = 0, ms = ms }
        values[name] = entry
    end
    entry.target, entry.hold = target, nil
    if speed == 0 then
        entry.value = target
    else
        entry.ms = ms / speed
    end
end

-- Puts `name` back at 0 at once.
function M.clear(name)
    values[name] = nil
end

-- Jumps `name` to 1, then lets it ease back to 0 in `ms`. With animations off it
-- holds for part of that time instead, so a key press still shows.
function M.flash(name, ms)
    values[name] = { value = 1, target = 0, ms = speed > 0 and ms / speed or ms, hold = speed == 0 and ms * 0.4 or nil }
end

function M.get(name)
    local entry = values[name]
    return entry and entry.value or 0
end

-- Whether anything is still moving.
function M.moving()
    for _, entry in pairs(values) do
        if entry.value ~= entry.target then
            return true
        end
    end
    return false
end

-- Moves every value on by `delta` milliseconds. Returns whether any changed.
function M.step(delta)
    local changed = false
    for name, entry in pairs(values) do
        if entry.hold then
            entry.hold -= delta
            if entry.hold <= 0 then
                entry.hold = nil
                entry.value = entry.target
                changed = true
            end
        elseif entry.value ~= entry.target then
            changed = true
            -- An exponential ease-out: 95% of the way after `ms`.
            entry.value += (entry.target - entry.value) * (1 - math.exp(-3 * delta / entry.ms))
            if math.abs(entry.target - entry.value) < 0.01 then
                entry.value = entry.target
            end
        end
        if entry.value == 0 and entry.target == 0 then
            values[name] = nil
        end
    end
    return changed
end

local function channel(hex, index)
    return tonumber(string.sub(hex, 2 * index, 2 * index + 1), 16) or 0
end

-- Mixes two "#rrggbb" colours.
function M.mix(from, to, amount)
    if amount <= 0 then
        return from
    end
    local parts = {}
    for index = 1, 3 do
        local a, b = channel(from, index), channel(to, index)
        table.insert(parts, string.format("%02x", math.floor(a + (b - a) * amount + 0.5)))
    end
    return "#" .. table.concat(parts)
end

return M
