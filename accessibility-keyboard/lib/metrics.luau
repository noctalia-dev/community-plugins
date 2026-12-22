--!nonstrict
-- Sizes the keyboard draws with. The service uses them too, to place the
-- speech controller next to the keyboard.
--
-- Everything follows the key unit (the width of a letter key and its gap), so
-- the keyboard keeps its proportions at every size.

local Layout = require("./layout.luau")

local M = {}

M.EDGE = 12 -- between the keyboard and the screen's edges
M.BORDER = 1 -- drawn inside the panel, so it takes no space

local SUGGESTION_UNITS = 0.85 -- height of the suggestion row, in key units
local MIN_UNIT = 22

-- The key unit, in pixels, for each keyboard_size setting.
local KEY_UNITS = {
    small = 36,
    medium = 46,
    large = 56,
    extra_large = 66,
}

local function round(value)
    return math.floor(value + 0.5)
end

-- Between keys and rows.
function M.gap(unit)
    return round(unit * 0.125)
end

-- Left and right of the keys.
function M.paddingH(unit)
    return round(unit * 0.22)
end

-- Above the title bar and below the keys.
function M.paddingV(unit)
    return round(unit * 0.15)
end

function M.titleHeight(unit)
    return math.max(24, round(unit * 0.57))
end

function M.suggestionHeight(unit)
    return round(SUGGESTION_UNITS * unit) - M.gap(unit)
end

-- Height of a key row of `units` key units, in pixels.
function M.rowHeight(units, unit)
    return round(units * unit) - M.gap(unit)
end

function M.width(unit)
    return round(Layout.ROW_UNITS * unit) - M.gap(unit) + 2 * M.paddingH(unit)
end

-- The keyboard's height in pixels, with or without the suggestion row.
function M.height(unit, withSuggestions)
    local gap = M.gap(unit)
    local height = 2 * M.paddingV(unit) + M.titleHeight(unit)
    if withSuggestions then
        height += gap + M.suggestionHeight(unit)
    end
    for _, row in ipairs(Layout.rows) do
        height += gap + M.rowHeight(row.height, unit)
    end
    return height
end

-- The screen called `name`, or the first one.
function M.screen(name)
    local outputs = noctalia.outputs()
    for _, output in ipairs(outputs) do
        if output.name == name then
            return output
        end
    end
    return outputs[1]
end

-- The key unit from the keyboard_size setting, reduced until the keyboard fits
-- on the screen called `outputName`.
function M.unit(outputName)
    local unit = KEY_UNITS[noctalia.getConfig("keyboard_size")] or KEY_UNITS.medium
    local screen = M.screen(outputName)
    if screen then
        local width, height = screen.width - 2 * M.EDGE, screen.height - 2 * M.EDGE
        while unit > MIN_UNIT and (M.width(unit) > width or M.height(unit, true) > height) do
            unit -= 1
        end
    end
    return unit
end

return M
