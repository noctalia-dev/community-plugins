--!nonstrict
-- vendor HID readings for devices UPower doesn't report. Luau can't open
-- hidraw, so helpers/read_batteries.py does it: startWatch keeps it running,
-- fetch runs it once as a fallback

local exec = require("./exec.luau")
local model = require("./model.luau")

local M = {}

local HELPER = "helpers/read_batteries.py"

local STATE_BY_PROTOCOL = {
    [0] = "discharging",
    [1] = "charging",
    [2] = "fully-charged",
}

local KIND_BY_NAME = {
    mouse = "mouse",
    keyboard = "keyboard",
    gaming = "gaming",
    touchpad = "touchpad",
    tablet = "tablet",
    headset = "headset",
    headphones = "headphones",
    speakers = "speakers",
    phone = "phone",
}

-- helper entry -> device table
function M.deviceFromEntry(entry)
    local pct = tonumber(entry.pct)
    if pct == nil or pct < 0 or pct > 100 then
        return nil
    end
    local kind = KIND_BY_NAME[entry.kind] or "device"
    return {
        key = "vendor:" .. tostring(entry.key or entry.name or "device"),
        name = entry.name or noctalia.tr("kind.device"),
        kind = kind,
        glyph = model.glyphFor(kind),
        pct = math.floor(pct + 0.5),
        state = STATE_BY_PROTOCOL[tonumber(entry.state) or -1] or "unknown",
    }
end

-- helper JSON -> devices, silent devices, problems
function M.parse(payload)
    local data, err = noctalia.json.decode(payload or "")
    if data == nil then
        noctalia.log("ampere: bad helper output: " .. tostring(err))
        return nil, noctalia.tr("errors.hid")
    end
    local devices = {}
    for _, entry in ipairs(data.devices or {}) do
        local device = M.deviceFromEntry(entry)
        if device ~= nil then
            devices[#devices + 1] = device
        end
    end
    local silent = {}
    for _, entry in ipairs(data.silent or {}) do
        if type(entry) == "table" and entry.key ~= nil then
            silent[#silent + 1] = "vendor:" .. tostring(entry.key)
        end
    end
    local problems = {}
    for _, entry in ipairs(data.problems or {}) do
        if type(entry) == "table" then
            problems[#problems + 1] = {
                name = tostring(entry.name or ""),
                vendorProduct = tostring(entry.vendor_product or ""),
                reason = tostring(entry.reason or ""),
            }
        end
    end
    return {
        devices = devices,
        silent = silent,
        problems = problems,
    }
end

local function pythonCommand()
    if noctalia.commandExists("python3") then
        return "python3"
    end
    if noctalia.commandExists("python") then
        return "python"
    end
    return nil
end

local function helperPath()
    local directory = noctalia.pluginDir()
    if directory == nil then
        return nil
    end
    return directory .. "/" .. HELPER
end

-- quote for /bin/sh
local function quote(text)
    return "'" .. tostring(text):gsub("'", [['\'']]) .. "'"
end

local WATCH_SUFFIX = " watch"
-- the wrapper prints this when the helper exits (runStream has no exit hook)
local WATCH_EXIT = "__ampere-watch-exit__"

local function watchCommand(python, path)
    return quote(python) .. " -B -I " .. quote(path) .. WATCH_SUFFIX
        .. "; printf '%s\\n' " .. quote(WATCH_EXIT)
end

-- streams can't be stopped, so stop and refresh go through signals
local function signalWatch(signal)
    local path = helperPath()
    if path == nil or not noctalia.commandExists("pkill") then
        return false
    end
    return noctalia.runAsync({ "pkill", "-" .. signal, "-f", path .. WATCH_SUFFIX })
end

-- python and helper path, or nil + error text
local function helperTarget()
    local python = pythonCommand()
    if python == nil then
        return nil, nil, noctalia.tr("errors.python")
    end
    local path = helperPath()
    if path == nil or not noctalia.fileExists(path) then
        noctalia.log("ampere: helper not found: " .. tostring(path))
        return nil, nil, noctalia.tr("errors.hid")
    end
    return python, path, nil
end

-- starts `read_batteries.py watch`; onExit lets the caller fall back to fetch()
function M.startWatch(cb, onExit)
    local python, path, err = helperTarget()
    if python == nil then
        cb(nil, err)
        return false
    end
    local accepted = noctalia.runStream(watchCommand(python, path), function(line)
        if line == WATCH_EXIT then
            if onExit ~= nil then
                onExit()
            end
            return
        end
        if type(line) ~= "string" or line == "" then
            return
        end
        local parsed, err = M.parse(line)
        if parsed == nil then
            cb(nil, err or noctalia.tr("errors.hid"))
            return
        end
        cb(parsed)
    end)
    if not accepted then
        cb(nil, noctalia.tr("errors.hid"))
    end
    return accepted
end

-- immediate read for the panel refresh
function M.refreshWatch()
    signalWatch("USR1")
end

function M.stopWatch()
    return signalWatch("TERM")
end

local function viaHelper(cb)
    local python, path, err = helperTarget()
    if python == nil then
        cb(nil, err)
        return
    end
    -- -B: no .pyc in the plugin dir, -I: ignore PYTHONPATH and user site so
    -- nothing shadows the bundled package
    exec.run({ python, "-B", "-I", path, "once" }, 15000, function(result)
        if result == nil then
            noctalia.log("ampere: could not run " .. HELPER)
            cb(nil, noctalia.tr("errors.hid"))
            return
        end
        -- exit 1 is normal when a device sleeps, stdout still has the others
        local parsed, err = M.parse(result.stdout or "")
        if parsed == nil then
            cb(nil, err or noctalia.tr("errors.hid"))
            return
        end
        cb(parsed)
    end)
end

-- cb(result, err); result = { devices, silent, problems }
function M.fetch(cb)
    viaHelper(cb)
end

return M
