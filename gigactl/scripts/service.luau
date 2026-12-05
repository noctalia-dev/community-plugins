local DEFAULT_UPDATE_INTERVAL = 800
local DEFAULT_SATURATION_MULTIPLIER = 1.4

local ALLOW_LOW_SPEED = false

local SERVICE = "io.github.smairio.gigactl"
local PATH = "/io/github/smairio/gigactl"
local INTERFACE = "io.github.smairio.gigactl.Control"

local ignoreWatch = false

local validSystemColorKeys = {
    primary = true,
    secondary = true,
    tertiary = true,
    error = true,
}

-- Save and load state beetween sessions (syncKeyboardColor and systemColorKey)

local function saveState()
    local dir, dirErr = noctalia.pluginDataDir()
    if not dir then
        noctalia.log("Failed to get plugin data directory: " .. tostring(dirErr))
        return
    end

    local data = {
        syncKeyboardColor = noctalia.state.get("sync-keyboard-color"),
        systemColorKey = noctalia.state.get("system-color-key"),
    }

    local json, encodeErr = noctalia.json.encode(data)
    if not json then
        noctalia.log("Failed to encode state: " .. tostring(encodeErr))
        return
    end

    local ok, writeErr = noctalia.writeFile(dir .. "/state.json", json)
    if not ok then
        noctalia.log("Failed to save state: " .. tostring(writeErr))
    end
end

local function loadState()
    local dir, dirErr = noctalia.pluginDataDir()
    if not dir then
        noctalia.log("Failed to get plugin data directory: " .. tostring(dirErr))
        return
    end

    local path = dir .. "/state.json"
    if not noctalia.fileExists(path) then
        return
    end

    local raw, readErr = noctalia.readFile(path)
    if not raw then
        noctalia.log("Failed to read saved state: " .. tostring(readErr))
        return
    end

    local data, decodeErr = noctalia.json.decode(raw)
    if type(data) ~= "table" then
        noctalia.log("Failed to decode state: " .. tostring(decodeErr))
        return
    end

    ignoreWatch = true
    if type(data.syncKeyboardColor) == "boolean" then
        noctalia.state.set("sync-keyboard-color", data.syncKeyboardColor)
    end
    if type(data.systemColorKey) == "string" and validSystemColorKeys[data.systemColorKey] then
        noctalia.state.set("system-color-key", data.systemColorKey)
    end
    ignoreWatch = false
end

-- Gigactl API

local function dependenciesAvailable()
    -- "gigactl" binary is not exists, but there is "gfan" binary, which provided by gigactl
    local available = noctalia.commandExists("gfan") and noctalia.commandExists("busctl")

    -- TODO check if gigactl daemon is available

    noctalia.state.set("dependencies-available", available)

    return available
end

local function call(method, signature, arguments, callback)
    if not dependenciesAvailable() then
        return
    end

    local command = {
        "busctl",
        "--system",
        "call",
        SERVICE,
        PATH,
        INTERFACE,
        method,
        signature,
    }

    for _, argument in ipairs(arguments) do
        table.insert(command, argument)
    end

    noctalia.runAsync(command, callback)
end

local function readProperty(property, callback)
    if not dependenciesAvailable() then
        return
    end

    noctalia.runAsync({
        "busctl",
        "--system",
        "get-property",
        SERVICE,
        PATH,
        INTERFACE,
        property,
    }, callback)
end

-- Cooling

local function updateManualFanSpeed() 
    local speed = noctalia.state.get("manual-fan-speed") or 24

    if not speed or speed < 0 or speed > 100 then
        noctalia.notify(noctalia.tr("messages.invalid_speed"))
        return
    end

    -- prevent overheat
    if speed < 30 and not ALLOW_LOW_SPEED then
        noctalia.notify(noctalia.tr("messages.low_fan_speed"))
        return
    end

    call("SetFanDuty", "uu", {
        "0",
        tostring(math.floor(speed)),
    }, function(result)
        if result.exitCode == 0 then
            return
        end

        noctalia.state.set("manual-fan-speed", 30)
        noctalia.state.set("active-profile", "balanced")

        noctalia.notify(noctalia.tr("messages.fan_error"))
        noctalia.log("gigactl: failed to set fan speed to " .. tostring(speed) .. ": " .. tostring(result.stderr))
    end)
end

noctalia.state.watch("active-profile", function(profile)
    if ignoreWatch then
        return
    end

    local profiles = {
        quiet = true,
        balanced = true,
        performance = true,
        max = true,
        manual = true,
    }

    if not profiles[profile] then
        noctalia.notify(noctalia.tr("messages.unknown_profile") .. tostring(profile))
        return
    end

    if profile == "manual" then
        updateManualFanSpeed()
    else
        call("SetProfile", "s", {
            profile,
        }, function(result)
            if result.exitCode ~= 0 then
                noctalia.notify(noctalia.tr("messages.profile_error") .. tostring(result.stderr))
                -- actually it will become "auto" (firmware), not "balanced"
                ignoreWatch = true
                noctalia.state.set("active-profile", "balanced")
                ignoreWatch = false
                return
            end
        end)
    end
end)

noctalia.state.watch("manual-fan-speed", function(speed)
    if ignoreWatch then
        return
    end

    updateManualFanSpeed()
end)

-- Keyboard

noctalia.state.watch("keyboard-brightness", function(brightness)
    if ignoreWatch then
        return
    end
    
    brightness = tonumber(brightness)

    if not brightness or brightness < 0 or brightness > 100 then
        noctalia.notify(noctalia.tr("messages.invalid_brightness"))
        return
    end

    call("SetKeyboardBrightness", "u", {
        tostring(math.floor(brightness)),
    }, function(result)
        if result.exitCode ~= 0 then
            noctalia.notify(noctalia.tr("messages.brightness_error") .. tostring(result.stderr))
            noctalia.log("gigactl: failed to set keyboard brightness to " .. tostring(brightness) .. ": " .. tostring(result.stderr))
            return
        end
    end)
end)

local function increaseColorSaturation(r, g, b)
    r, g, b = r / 255, g / 255, b / 255

    local max = math.max(r, g, b)
    local min = math.min(r, g, b)
    local delta = max - min

    local h, s, v = 0, 0, max

    if max ~= 0 then
        s = delta / max
    end

    if delta ~= 0 then
        if max == r then
            h = ((g - b) / delta) % 6
        elseif max == g then
            h = (b - r) / delta + 2
        else
            h = (r - g) / delta + 4
        end

        h = h * 60
    end

    local saturationMultiplier = tonumber(noctalia.getConfig("saturation_multiplier"))
        or DEFAULT_SATURATION_MULTIPLIER
    s = math.min(1, s * saturationMultiplier)

    local c = v * s
    local x = c * (1 - math.abs((h / 60) % 2 - 1))
    local m = v - c

    local rp, gp, bp

    if h < 60 then
        rp, gp, bp = c, x, 0
    elseif h < 120 then
        rp, gp, bp = x, c, 0
    elseif h < 180 then
        rp, gp, bp = 0, c, x
    elseif h < 240 then
        rp, gp, bp = 0, x, c
    elseif h < 300 then
        rp, gp, bp = x, 0, c
    else
        rp, gp, bp = c, 0, x
    end

    return
        math.floor((rp + m) * 255 + 0.5),
        math.floor((gp + m) * 255 + 0.5),
        math.floor((bp + m) * 255 + 0.5)
end

local function getSystemColor()
    local key = noctalia.state.get("system-color-key") or "primary"
    local color = noctalia.getColor(key) or "#FFFFFF"
    local hex = color:match("^#(%x%x%x%x%x%x)$")

    if not hex then
        return nil
    end

    local r = tonumber(hex:sub(1, 2), 16)
    local g = tonumber(hex:sub(3, 4), 16)
    local b = tonumber(hex:sub(5, 6), 16)
    r, g, b = increaseColorSaturation(r, g, b)

    return string.format("#%02X%02X%02X", r, g, b)
end

local function updateKeyboardColor()
    local color

    if noctalia.state.get("sync-keyboard-color") then
        color = getSystemColor()
        if not color then
            noctalia.notify(noctalia.tr("messages.invalid_color"))
            return
        end

        if noctalia.state.get("keyboard-color") ~= color then
            ignoreWatch = true
            noctalia.state.set("keyboard-color", color)
            ignoreWatch = false
        end
    else
        color = noctalia.state.get("keyboard-color") or "#FFFFFF"
    end

    local hex = color:match("^#(%x%x%x%x%x%x)$")
    if not hex then
        noctalia.notify(noctalia.tr("messages.invalid_color"))
        return
    end

    local r = tonumber(hex:sub(1, 2), 16)
    local g = tonumber(hex:sub(3, 4), 16)
    local b = tonumber(hex:sub(5, 6), 16)

    call("SetKeyboardColor", "uuu", {
        tostring(r),
        tostring(g),
        tostring(b),
    }, function(result)
        if result.exitCode ~= 0 then
            noctalia.notify(noctalia.tr("messages.color_error") .. tostring(result.stderr))
            return
        end
    end)
end

noctalia.state.watch("keyboard-color", function(color)
    if ignoreWatch then
        return
    end

    updateKeyboardColor()
end)

noctalia.state.watch("sync-keyboard-color", function(color)
    if ignoreWatch then
        return
    end

    saveState()
    updateKeyboardColor()
end)

noctalia.state.watch("system-color-key", function(color)
    if ignoreWatch then
        return
    end

    saveState()
    updateKeyboardColor()
end)

loadState()

-- Get current data

function update()
    local updateInterval = tonumber(noctalia.getConfig("update_interval"))
        or DEFAULT_UPDATE_INTERVAL
    noctalia.setUpdateInterval(updateInterval)

    readProperty("ActiveProfile", function(result)
        if result.exitCode ~= 0 then
            noctalia.notify(noctalia.tr("messages.read_profile_error"))
            return
        end

        local profile = result.stdout:match('"([^"]+)"')

        ignoreWatch = true
        noctalia.state.set("active-profile", profile)
        ignoreWatch = false
    end)

    readProperty("KeyboardState", function(result)
        if result.exitCode ~= 0 then
            noctalia.notify(noctalia.tr("messages.read_keyboard_state_error"))
            return
        end

        local enabled, r, g, b, brightness =
            result.stdout:match("(%w+)%s+(%d+)%s+(%d+)%s+(%d+)%s+(%d+)")

        if not brightness then
            noctalia.log("gigactl: failed to parse KeyboardState: " .. tostring(result.stdout))
            return
        end

        brightness = tonumber(brightness)
        r = tonumber(r)
        g = tonumber(g)
        b = tonumber(b)
        local currentColor = string.format("#%02X%02X%02X", r, g, b)

        noctalia.state.set("keyboard-brightness", brightness)

        if noctalia.state.get("sync-keyboard-color") then
            local systemColor = getSystemColor()
            if systemColor and currentColor ~= systemColor then
                updateKeyboardColor()
            end
        elseif currentColor ~= noctalia.state.get("keyboard-color") then
            ignoreWatch = true
            noctalia.state.set("keyboard-color", currentColor)
            ignoreWatch = false
        end
    end)
end
