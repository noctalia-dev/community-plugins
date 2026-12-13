--!nonstrict
-- Sizes the keyboard draws with. The service uses them too, to place the
-- speech controller next to the keyboard.

local Layout = require("./layout.luau")

local M = {}

M.GAP = 6 -- between keys and rows
M.PADDING_H = 10 -- left and right of the keys
M.PADDING_V = 6 -- above the title bar and below the keys
M.BORDER = 1
M.TITLE_HEIGHT = 26
M.SUGGESTION_UNITS = 0.85 -- height of the suggestion row, in key units

-- The width of a letter key, in pixels, for each keyboard_size setting. The
-- whole keyboard scales with it.
local KEY_UNITS = {
    small = 36,
    medium = 46,
    large = 56,
    extra_large = 66,
}

-- The key unit (the width of a letter key) from the keyboard_size setting.
function M.unit()
    return KEY_UNITS[noctalia.getConfig("keyboard_size")] or KEY_UNITS.medium
end

-- Height of the suggestion row in pixels.
function M.suggestionHeight(unit)
    return math.floor(M.SUGGESTION_UNITS * unit + 0.5) - M.GAP
end

-- Height of a key row of `units` key units, in pixels.
function M.rowHeight(units, unit)
    return math.floor(units * unit + 0.5) - M.GAP
end

-- The keyboard's height in pixels, with or without the suggestion row.
function M.height(unit, withSuggestions)
    local height = 2 * (M.PADDING_V + M.BORDER) + M.TITLE_HEIGHT
    if withSuggestions then
        height += M.GAP + M.suggestionHeight(unit)
    end
    for _, row in ipairs(Layout.rows) do
        height += M.GAP + M.rowHeight(row.height, unit)
    end
    return height
end

return M
