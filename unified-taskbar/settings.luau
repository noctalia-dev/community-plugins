-- Pure, strict settings normalization for the Unified Taskbar v0.2 contract.
-- Values are intentionally not coerced: Noctalia's int settings must arrive as
-- finite integral Luau numbers. Invalid values use the documented default.

local Settings = {}

Settings.DEFAULTS = {
    max_width = 800,
    item_width = 160,
    item_gap = 4,
    workspace_gap = 6,
    min_title_width = 40,
    workspace_label_mode = "numerical",
}

Settings.RANGES = {
    max_width = { min = 160, max = 4096 },
    item_width = { min = 64, max = 400 },
    item_gap = { min = 0, max = 24 },
    workspace_gap = { min = 0, max = 24 },
    min_title_width = { min = 24, max = 100 },
}

Settings.LABEL_MODES = { "numerical", "initial", "fullname" }
local labelModeSet = {
    numerical = true,
    initial = true,
    fullname = true,
}

local function finite(value)
    return type(value) == "number" and value == value
        and value ~= math.huge and value ~= -math.huge
end

function Settings.isStrictInt(value, minimum, maximum)
    if not finite(value) or math.floor(value) ~= value then
        return false
    end
    if minimum ~= nil and value < minimum then return false end
    if maximum ~= nil and value > maximum then return false end
    return true
end

local function validIntegerSetting(key, value)
    local range = Settings.RANGES[key]
    return range ~= nil and Settings.isStrictInt(value, range.min, range.max)
end

function Settings.isValid(key, value)
    if key == "workspace_label_mode" then
        return type(value) == "string" and labelModeSet[value] == true
    end
    return validIntegerSetting(key, value)
end

-- Normalize one value. Unknown keys are rejected (nil), rather than copied into
-- the effective configuration used by geometry.
function Settings.normalizeValue(key, value)
    local range = Settings.RANGES[key]
    if range and Settings.isStrictInt(value) then
        return math.max(range.min, math.min(range.max, value))
    end
    if Settings.isValid(key, value) then return value end
    return Settings.DEFAULTS[key]
end

-- Normalize a possibly absent/malformed configuration table. The result is a
-- fresh plain table and contains exactly the six public settings.
function Settings.normalize(config)
    config = if type(config) == "table" then config else {}
    local result = {}
    for key, default in pairs(Settings.DEFAULTS) do
        local value = config[key]
        result[key] = Settings.normalizeValue(key, value)
        -- Keep this explicit check to make accidental nil defaults visible if a
        -- future setting is added without a matching validator.
        if result[key] == nil then result[key] = default end
    end
    return result
end

-- Friendly aliases for callers that use the terminology "resolve" or
-- "effective" for configuration normalization.
Settings.resolve = Settings.normalize
Settings.effective = Settings.normalize
Settings.defaults = function()
    return Settings.normalize(nil)
end
Settings.validate = Settings.isValid

return Settings
