--!nonstrict
-- merges UPower and vendor HID and publishes the result for widget and panel
--
-- state keys: ampere.devices (visible), ampere.all (with hidden),
-- ampere.status, ampere.command (panel -> service)

local model = require("./lib/model.luau")
local upower = require("./lib/upower.luau")
local hid = require("./lib/hid.luau")

local KEY_DEVICES = "ampere.devices"
local KEY_ALL = "ampere.all"
local KEY_STATUS = "ampere.status"
local KEY_COMMAND = "ampere.command"

-- how far above threshold_low before it may notify again
local HYSTERESIS = 5
-- fallback cadence; UPower and the vendor helper normally arrive as events
local POLL_SECONDS = 60
local RETRY_SECONDS = 30

local PREFS_FILE = "devices.json"

local function prefsPath()
    local dir = noctalia.pluginDataDir()
    if dir == nil then
        return nil
    end
    return dir .. "/" .. PREFS_FILE
end

local function emptyPrefs()
    return { names = {}, hidden = {} }
end

local function loadPrefs()
    local path = prefsPath()
    if path == nil then
        return emptyPrefs()
    end
    local raw = noctalia.readFile(path)
    if raw == nil then
        return emptyPrefs()
    end
    local data = noctalia.json.decode(raw)
    if type(data) ~= "table" then
        return emptyPrefs()
    end
    return { names = data.names or {}, hidden = data.hidden or {} }
end

local function savePrefs(prefs)
    local path = prefsPath()
    if path == nil then
        return
    end
    local encoded, err = noctalia.json.encode(prefs)
    if encoded == nil then
        noctalia.log("ampere: could not encode device preferences: " .. tostring(err))
        return
    end
    local ok, writeErr = noctalia.writeFile(path, encoded)
    if not ok then
        noctalia.log("ampere: could not save device preferences: " .. tostring(writeErr))
    end
end

local upowerDevices = nil
local vendorResult = nil
-- last good reading per vendor device, so a sleeping mouse keeps its level
local vendorCache = {}
local prefs = loadPrefs()
local notified = {}
local running = false
local again = false
local lastPoll = 0

local status = {
    upowerError = "",
    hidError = "",
    hidHint = "",
    vendorEnabled = false,
    updatedAt = nil,
}

local function configBool(key, fallback)
    local value = noctalia.getConfig(key)
    if type(value) == "boolean" then
        return value
    end
    return fallback
end

local function configInt(key, fallback)
    local value = tonumber(noctalia.getConfig(key))
    if value == nil then
        return fallback
    end
    return math.floor(value)
end

local function vendorDevices()
    if vendorResult == nil then
        return {}
    end
    -- last known values while the helper is failing
    local outdated = status.hidError ~= nil and status.hidError ~= ""
    local list = {}
    for _, device in ipairs(vendorResult.devices) do
        list[#list + 1] = {
            key = device.key,
            name = device.name,
            kind = device.kind,
            glyph = device.glyph,
            pct = device.pct,
            state = device.state,
            outdated = outdated or nil,
        }
    end
    -- no answer means asleep, keep the last level so the row stays in the bar
    for _, key in ipairs(vendorResult.silent) do
        local cached = vendorCache[key]
        if cached ~= nil then
            list[#list + 1] = {
                key = key,
                name = cached.name,
                kind = cached.kind,
                glyph = cached.glyph,
                pct = cached.pct,
                state = cached.state,
                stale = true,
                outdated = outdated or nil,
            }
        end
    end
    return list
end

-- remember fresh readings and silent ones, drop the rest
local function rememberVendor(result)
    local keep = {}
    for _, device in ipairs(result.devices) do
        keep[device.key] = {
            name = device.name,
            kind = device.kind,
            glyph = device.glyph,
            pct = device.pct,
            state = device.state,
        }
    end
    for _, key in ipairs(result.silent) do
        if keep[key] == nil and vendorCache[key] ~= nil then
            keep[key] = vendorCache[key]
        end
    end
    vendorCache = keep
end

local function merge()
    local byKey = {}
    local order = {}
    local function add(device)
        local previous = byKey[device.key]
        if previous == nil then
            byKey[device.key] = device
            order[#order + 1] = device.key
        elseif previous.state == "unknown" and device.state ~= "unknown" then
            byKey[device.key] = device
        end
    end
    for _, device in ipairs(upowerDevices or {}) do
        add(device)
    end
    for _, device in ipairs(vendorDevices()) do
        add(device)
    end

    local all = {}
    for _, key in ipairs(order) do
        local device = byKey[key]
        local custom = prefs.names[key]
        if type(custom) ~= "string" then
            custom = ""
        else
            custom = noctalia.string.trim(custom)
        end
        device.customName = custom
        device.baseName = device.name
        device.displayName = custom ~= "" and custom or device.name
        device.hidden = prefs.hidden[key] == true
        all[#all + 1] = device
    end
    return all
end

local function checkAlerts(devices)
    if not configBool("notify_low", true) then
        notified = {}
        return
    end
    local threshold = configInt("threshold_low", 15)
    for _, device in ipairs(devices) do
        -- old values must not notify
        if device.stale or device.outdated then
            notified[device.key] = nil
        elseif model.isCharging(device.state) or device.pct > threshold + HYSTERESIS then
            notified[device.key] = nil
        elseif device.pct <= threshold and not notified[device.key] then
            notified[device.key] = true
            noctalia.notify(noctalia.tr("notify.low_title"), noctalia.tr("notify.low_body", {
                name = device.displayName,
                level = tostring(device.pct),
            }))
        end
    end
end

local function publish()
    local all = merge()
    local visible = {}
    for _, device in ipairs(all) do
        if not device.hidden then
            visible[#visible + 1] = device
        end
    end
    noctalia.state.set(KEY_ALL, all)
    noctalia.state.set(KEY_DEVICES, visible)
    noctalia.state.set(KEY_STATUS, status)
    checkAlerts(visible)
end

-- vendor readings stream in while the watch helper runs; without it (no
-- python, no access) poll() reads once per interval
local vendorStream = false
local vendorGeneration = 0

local function handleVendor(result, err)
    -- late lines while the setting is being switched off
    if not configBool("vendor_hid_enabled", true) then
        return
    end
    if result ~= nil then
        vendorResult = result
        rememberVendor(result)
        status.hidError = ""
        status.hidHint = ""
        if result.problems ~= nil and result.problems[1] ~= nil then
            status.hidHint = result.problems[1].reason
        end
    else
        -- keep the last good list, one bad line shouldn't empty the bar
        status.hidError = err or noctalia.tr("errors.hid")
        status.hidHint = ""
    end
    status.updatedAt = noctalia.nowMs()
    publish()
end

local function startVendorStream()
    if vendorStream then
        return
    end
    vendorGeneration = vendorGeneration + 1
    local generation = vendorGeneration
    vendorStream = hid.startWatch(handleVendor, function()
        -- an already replaced stream can end late, ignore it
        if generation ~= vendorGeneration or not vendorStream then
            return
        end
        vendorStream = false
        noctalia.log("ampere: vendor HID stream ended, falling back to polling")
    end)
    if vendorStream then
        noctalia.log("ampere: following vendor HID devices")
    end
end

local function stopVendorStream()
    if not vendorStream then
        return
    end
    if hid.stopWatch() then
        vendorStream = false
    else
        noctalia.log("ampere: could not stop the vendor HID helper")
    end
end

local function poll()
    if running then
        again = true
        return
    end
    running = true
    lastPoll = noctalia.nowMs()

    local vendorEnabled = configBool("vendor_hid_enabled", true)
    status.vendorEnabled = vendorEnabled

    if vendorEnabled then
        startVendorStream()
        if not vendorStream then
            hid.fetch(handleVendor)
        end
    else
        stopVendorStream()
        vendorResult = nil
        vendorCache = {}
        status.hidError = ""
        status.hidHint = ""
    end

    upower.fetch(function(devices, err)
        upowerDevices = devices or {}
        status.upowerError = err or ""
        running = false
        status.updatedAt = noctalia.nowMs()
        publish()
        if again then
            again = false
            poll()
        end
    end)
end

-- `upower --monitor` prints a line per device event. Polling stays as the
-- fallback and as the only source when the client is missing.
local EVENT_MIN_GAP_MS = 1500
local lastEventAt = 0

local function onMonitorLine(line)
    if type(line) ~= "string" or not line:find("device ", 1, true) then
        return
    end
    local now = noctalia.nowMs()
    -- one change prints several lines, one poll covers them
    if now - lastEventAt < EVENT_MIN_GAP_MS then
        return
    end
    lastEventAt = now
    poll()
end

local function startMonitor()
    if not noctalia.commandExists("upower") then
        return
    end
    if noctalia.runStream("upower --monitor", onMonitorLine) then
        noctalia.log("ampere: following UPower device events")
    end
end

noctalia.state.watch(KEY_COMMAND, function(command)
    if type(command) ~= "table" then
        return
    end
    if command.action == "refresh" then
        if vendorStream then
            hid.refreshWatch()
        end
        poll()
    elseif command.action == "set_name" then
        local key = tostring(command.key or "")
        if key ~= "" then
            local name = noctalia.string.trim(tostring(command.name or ""))
            if name == "" then
                prefs.names[key] = nil
            else
                prefs.names[key] = name
            end
            savePrefs(prefs)
            publish()
        end
    elseif command.action == "set_hidden" then
        local key = tostring(command.key or "")
        if key ~= "" then
            prefs.hidden[key] = command.hidden and true or nil
            savePrefs(prefs)
            publish()
        end
    end
end)

function onIpc(event)
    if event == "refresh" then
        if vendorStream then
            hid.refreshWatch()
        end
        poll()
    end
end

function onConfigChanged()
    if not configBool("vendor_hid_enabled", true) then
        stopVendorStream()
    end
    poll()
end

function onResume()
    if vendorStream then
        hid.refreshWatch()
    end
    poll()
end

-- tick often; UPower is only read when the fallback interval is due
noctalia.setUpdateInterval(5000)

function update()
    local interval = POLL_SECONDS
    if status.upowerError ~= "" then
        interval = RETRY_SECONDS
    end
    if noctalia.nowMs() - lastPoll >= interval * 1000 then
        poll()
    end
end

startMonitor()
poll()
