--!nonstrict
-- device table shared by upower.luau and hid.luau. key is the serial, or
-- model@sysfs-path. displayName is the user's name, baseName the original.
-- stale means the device slept, outdated means the helper is failing; both
-- keep the last value. state is charging, pending-charge, discharging,
-- fully-charged, empty or unknown.

local M = {}

M.GLYPH_BY_KIND = {
    mouse = "mouse",
    keyboard = "keyboard",
    gaming = "device-gamepad-2",
    touchpad = "hand-finger",
    tablet = "tablet",
    pen = "pencil",
    phone = "device-mobile",
    headset = "headphones",
    headphones = "headphones",
    speakers = "device-speaker",
    device = "battery",
}

function M.glyphFor(kind)
    return M.GLYPH_BY_KIND[kind] or M.GLYPH_BY_KIND.device
end

-- no serial: the sysfs path tells identical devices apart
function M.deviceKey(serial, model, vendor, nativePath)
    if serial ~= nil and serial ~= "" then
        return serial
    end
    local base = model
    if base == nil or base == "" then
        base = vendor
    end
    if base == nil or base == "" then
        base = "device"
    end
    if nativePath ~= nil and nativePath ~= "" then
        return base .. "@" .. nativePath
    end
    return base
end

function M.deviceName(vendor, model)
    vendor = vendor or ""
    model = model or ""
    if model ~= "" and vendor ~= "" and not model:lower():find(vendor:lower(), 1, true) then
        return vendor .. " " .. model
    end
    if model ~= "" then
        return model
    end
    if vendor ~= "" then
        return vendor
    end
    return "Unknown device"
end

local STATE_BY_TEXT = {
    ["charging"] = "charging",
    ["pending-charge"] = "pending-charge",
    ["discharging"] = "discharging",
    ["pending-discharge"] = "discharging",
    ["fully-charged"] = "fully-charged",
    ["fully charged"] = "fully-charged",
    ["empty"] = "empty",
}

function M.stateFromText(text)
    return STATE_BY_TEXT[(text or ""):lower()] or "unknown"
end

local STATE_BY_NUMBER = {
    [1] = "charging",
    [2] = "discharging",
    [3] = "empty",
    [4] = "fully-charged",
    [5] = "pending-charge",
    [6] = "discharging",  -- pending-discharge
}

function M.stateFromNumber(number)
    return STATE_BY_NUMBER[number] or "unknown"
end

function M.isCharging(state)
    return state == "charging" or state == "pending-charge" or state == "fully-charged"
end

-- cfg = { colored, thresholdLow, thresholdMedium, colorLow, colorMedium,
--         colorHigh, colorCharging }
-- returns nil when not colored, so ui.* inherits the bar foreground
function M.levelColor(percent, state, cfg)
    if cfg.colored == false then
        return nil
    end
    if state == "charging" then
        return cfg.colorCharging
    end
    local medium = math.max(cfg.thresholdMedium, cfg.thresholdLow)
    if percent <= cfg.thresholdLow then
        return cfg.colorLow
    end
    if percent <= medium then
        return cfg.colorMedium
    end
    return cfg.colorHigh
end

return M
