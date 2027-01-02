--!nonstrict
-- Session controls must not execute just because the user opened a menu.
local M = {}
local powerKeys = {
    ["Session  »  Suspend"] = true,
    ["Session  »  Restart"] = true,
    ["Session  »  Shut Down"] = true,
}
function M.isFallbackPower(key, source)
    return source == "fallback" and powerKeys[key] == true
end
function M.confirm(item)
    local action = {
        label = "Confirm " .. (item.label or "action"):gsub("%.%.%.$", ""),
        glyph = item.glyph, run = item.run, action = item.action, key = item.key,
        enabled = item.enabled ~= false,
    }
    return {
        label = item.label, glyph = item.glyph, enabled = item.enabled ~= false,
        children = {
            { label = "Cancel", glyph = "x", back = true },
            { label = "Save your work first", enabled = false },
            action,
        },
    }
end
function M.protectFallback(tree, source)
    if source ~= "fallback" or tree == nil then return tree end
    local out = {}
    for _, item in ipairs(tree) do
        if M.isFallbackPower(item.key, source) then
            local copy = {}
            for k, v in pairs(item) do copy[k] = v end
            copy.action = { cmd = "activate", key = item.key, confirmed = true }
            out[#out + 1] = M.confirm(copy)
        elseif type(item.children) == "table" and #item.children > 0 then
            local copy = {}
            for k, v in pairs(item) do copy[k] = v end
            copy.children = M.protectFallback(item.children, source)
            out[#out + 1] = copy
        else
            out[#out + 1] = item
        end
    end
    return out
end
return M
