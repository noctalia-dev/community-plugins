--!nocheck
-- Fake host and assertion helpers for the offline test suite (no real processes,
-- files or shell are touched). tests/run.sh concatenates this file with the code
-- under test and the assertion files, then runs them with the luau CLI.

function eq(actual, expected, label)
    if actual ~= expected then
        error(string.format("FAIL %s: expected %s, got %s", label, tostring(expected), tostring(actual)), 2)
    end
end

function ok(value, label)
    if not value then
        error("FAIL " .. label, 2)
    end
end

function contains(text, needle, label)
    if type(text) ~= "string" or text:find(needle, 1, true) == nil then
        error(string.format("FAIL %s: missing %q", label or "text", needle), 2)
    end
end

function countOf(text, needle)
    local count, pos = 0, 1
    while true do
        local s, e = text:find(needle, pos, true)
        if s == nil then
            break
        end
        count += 1
        pos = e + 1
    end
    return count
end

function walk(tree, fn)
    if type(tree) ~= "table" then
        return
    end
    fn(tree)
    if type(tree.children) == "table" then
        for _, child in ipairs(tree.children) do
            walk(child, fn)
        end
    end
end

function collectText(tree)
    local out = {}
    walk(tree, function(n)
        if n.type == "label" and type(n.props) == "table" and type(n.props.text) == "string" then
            out[#out + 1] = n.props.text
        end
    end)
    return table.concat(out, "\n")
end

function findNode(tree, pred)
    local found = nil
    walk(tree, function(n)
        if found == nil and pred(n) then
            found = n
        end
    end)
    return found
end

function findAll(tree, pred)
    local out = {}
    walk(tree, function(n)
        if pred(n) then
            out[#out + 1] = n
        end
    end)
    return out
end

cfgTable = {
    show_cpu_bars = true,
    show_mem_bars = true,
    show_gpu_bars = true,
    show_disk_bars = true,
    show_wifi = true,
    show_volume_dots = true,
    icon_height = 20,
    show_brightness = true,
    show_speed_rx = true,
    show_speed_tx = true,
}

widgets = { tree = nil, tooltip = nil }
panels = { tree = nil, closed = false }
stateTable = {}
commandCalls = {}
fs = {}

procFiles = {
    ["/sys/class/power_supply/BAT0/type"] = "Battery\n",
    ["/sys/class/power_supply/BAT0/capacity"] = "67\n",
    ["/sys/class/power_supply/BAT0/status"] = "Discharging\n",
    ["/sys/class/power_supply/BAT0/energy_now"] = "29371000\n",
    ["/sys/class/power_supply/BAT0/energy_full"] = "44000000\n",
    ["/sys/class/power_supply/BAT0/power_now"] = "8339000\n",
    ["/sys/class/power_supply/AC0/type"] = "Mains\n",
    ["/sys/class/power_supply/AC0/online"] = "0\n",
    ["/sys/class/backlight/intel_backlight/brightness"] = "413\n",
    ["/sys/class/backlight/intel_backlight/max_brightness"] = "552\n",
}

fakeDiskUsage = 42

fakeStats = {
    cpu = { usagePercent = 12, tempC = 48 },
    ram = { usagePercent = 25, usedMb = 4096, totalMb = 16384 },
    swap = { usedMb = 128, totalMb = 2048 },
    net = {
        rxBytesPerSec = 1536,
        txBytesPerSec = 20480,
        interfaces = { wlan0 = { rxBytesPerSec = 1536, txBytesPerSec = 20480 } },
    },
    gpu = { usagePercent = 35, tempC = 45 },
    loadAvg = { 0.5 },
}

local watchers = {}

function setState(key, value)
    stateTable[key] = value
    for _, w in ipairs(watchers) do
        if w.key == key then
            w.cb(value)
        end
    end
end

local function canned(cmd)
    local text = type(cmd) == "table" and table.concat(cmd, " ") or tostring(cmd)
    if text:find("wpctl get-volume", 1, true) then
        return { exitCode = 0, stdout = "Volume: 0.42\n", stderr = "" }
    end
    if text:find("nmcli", 1, true) and text:find("dev wifi list", 1, true) then
        return {
            exitCode = 0,
            stdout = "*:YlxcRouter:74:WPA2\n :CMCC:100:WPA2\n :SecretNet:60:WPA2\n :OpenCafe:40:\n",
            stderr = "",
        }
    end
    if text:find("wifi connect", 1, true) then
        if text:find("SecretNet", 1, true) then
            return { exitCode = 1, stdout = "", stderr = "Error: Secrets were required, but not provided." }
        end
        return { exitCode = 0, stdout = "Device 'wlan0' successfully activated", stderr = "" }
    end
    if text:find("pactl -f json list sinks", 1, true) then
        return { exitCode = 0, stdout = "SINKS", stderr = "" }
    end
    if text:find("pactl get-default-sink", 1, true) then
        return { exitCode = 0, stdout = "sink-speaker\n", stderr = "" }
    end
    if text:find("set-volume", 1, true) or text:find("set-mute", 1, true) or text:find("set-default-sink", 1, true) then
        return { exitCode = 0, stdout = "", stderr = "" }
    end
    return { exitCode = 1, stdout = "", stderr = "unknown command" }
end

noctalia = {
    log = function() end,
    setUpdateInterval = function() end,
    getConfig = function(key)
        return cfgTable[key]
    end,
    tr = function(key)
        return key
    end,
    getColor = function(role)
        if role == "error" then
            return "#ff5555"
        end
        return "#123456"
    end,
    commandExists = function(name)
        return true
    end,
    runAsync = function(cmd, cb, timeoutMs)
        commandCalls[#commandCalls + 1] = type(cmd) == "table" and table.concat(cmd, " ") or tostring(cmd)
        if type(cb) == "function" then
            cb(canned(cmd))
        end
        return true
    end,
    systemStats = function()
        return fakeStats
    end,
    diskStats = function(path)
        return { usagePercent = fakeDiskUsage, totalBytes = 107374182400, freeBytes = 62277025792 }
    end,
    readFile = function(path)
        if fs[path] ~= nil then
            return fs[path]
        end
        if procFiles[path] ~= nil then
            return procFiles[path]
        end
        return nil, "no such file"
    end,
    listDir = function(path)
        if path == "/sys/class/power_supply" then
            return { "BAT0", "AC0" }
        end
        if path == "/sys/class/backlight" then
            return { "intel_backlight" }
        end
        local prefix = path:gsub("/+$", "") .. "/"
        local out = {}
        for key in pairs(fs) do
            if key:sub(1, #prefix) == prefix and not key:sub(#prefix + 1):find("/", 1, true) then
                out[#out + 1] = key:sub(#prefix + 1)
            end
        end
        table.sort(out)
        return out
    end,
    writeFile = function(path, content)
        fs[path] = content
        return true
    end,
    fileExists = function(path)
        return fs[path] ~= nil
    end,
    removeFile = function(path)
        fs[path] = nil
        return true
    end,
    mkdirAll = function(path)
        return true
    end,
    pluginDataDir = function()
        return "/data"
    end,
    json = {
        decode = function(text)
            return {
                { name = "sink-speaker", description = "Built-in Speaker" },
                { name = "sink-hdmi", description = "HDMI Output" },
            }
        end,
        encode = function()
            return "{}"
        end,
    },
    state = {
        get = function(key)
            return stateTable[key]
        end,
        set = function(key, value)
            setState(key, value)
        end,
        watch = function(key, cb)
            watchers[#watchers + 1] = { key = key, cb = cb }
        end,
    },
}

local function makeNode(kind)
    return function(props, children)
        return { type = kind, props = props or {}, children = children or {} }
    end
end

ui = {
    row = makeNode("row"),
    column = makeNode("column"),
    scroll = makeNode("scroll"),
    box = makeNode("box"),
    label = makeNode("label"),
    glyph = makeNode("glyph"),
    image = makeNode("image"),
    separator = makeNode("separator"),
    progress = makeNode("progress"),
    button = makeNode("button"),
    slider = makeNode("slider"),
    toggle = makeNode("toggle"),
    input = makeNode("input"),
    select = makeNode("select"),
    spacer = makeNode("spacer"),
    markdown = makeNode("markdown"),
    graph = makeNode("graph"),
}

barWidget = {
    render = function(tree)
        widgets.tree = tree
    end,
    setTooltip = function(rows)
        widgets.tooltip = rows
    end,
    isVertical = function()
        return false
    end,
}

panel = {
    render = function(tree)
        panels.tree = tree
    end,
    close = function()
        panels.closed = true
    end,
}
