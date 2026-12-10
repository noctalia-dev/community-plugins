--!nonstrict
-- Sizes the keyboard draws with.

local M = {}

M.GAP = 6 -- between keys and rows
M.PADDING_H = 10 -- left and right of the keys
M.PADDING_V = 6 -- above the title bar and below the keys
M.BORDER = 1
M.TITLE_HEIGHT = 26
M.SUGGESTION_UNITS = 0.85 -- height of the suggestion row, in key units

-- The key unit (the width of a letter key) from the key_size setting.
function M.unit()
    return math.clamp(tonumber(noctalia.getConfig("key_size")) or 46, 32, 80)
end

-- Height of the suggestion row in pixels.
function M.suggestionHeight(unit)
    return math.floor(M.SUGGESTION_UNITS * unit + 0.5) - M.GAP
end

-- Height of a key row of `units` key units, in pixels.
function M.rowHeight(units, unit)
    return math.floor(units * unit + 0.5) - M.GAP
end

return M
