-- Bounds for observable decoded data, not for the original IPC line. The host
-- collapses null slots and empty containers; schema validators check known lists.
local Guard = {}
local MAX_DEPTH, MAX_STRING_BYTES, MAX_ARRAY_ENTRIES = 64, 4096, 4096

local function bounded(value, depth)
    if depth > MAX_DEPTH then return false end
    local kind = type(value)
    if kind == "string" then return #value <= MAX_STRING_BYTES end
    if kind ~= "table" then return kind == "number" or kind == "boolean" or kind == "nil" end

    local keyKind
    for key, child in pairs(value) do
        local current = type(key)
        if keyKind ~= nil and keyKind ~= current then return false end
        keyKind = current
        if current == "string" then
            if #key > MAX_STRING_BYTES then return false end
        elseif current == "number" then
            if key < 1 or key > MAX_ARRAY_ENTRIES or key ~= math.floor(key) then return false end
        else
            return false
        end
        if not bounded(child, depth + 1) then return false end
    end
    return true
end

function Guard.check(payload)
    return bounded(payload, 0)
end

return Guard
