--!nocheck
-- SuperBar background service: samples CPU/RAM/network (noctalia.systemStats with
-- /proc fallback), battery and AC state (sysfs), screen brightness (backlight
-- sysfs), memory pressure (PSI), GPU usage, volume (wpctl), Wi-Fi (nmcli) and the
-- power profile, then publishes one snapshot through noctalia.state.

local lb = require("./lib/superbar.luau")

local SNAP = lb.SNAP_KEY
local POKE = lb.POKE_KEY

local snap = {}
local batteryDir = nil
local externalDirs = {}
local ticks = 0
local lastCpu = nil
local lastNet = nil
local lowPower = false
local gpuFreqPath = nil
local backlightDir = nil

local function readText(path)
    local ok, text = pcall(noctalia.readFile, path)
    if ok and type(text) == "string" then
        return lb.trim(text)
    end
    return ""
end

local function detectDevices()
    batteryDir = nil
    externalDirs = {}
    local ok, names = pcall(noctalia.listDir, "/sys/class/power_supply")
    if not ok or type(names) ~= "table" then
        return
    end
    for _, name in ipairs(names) do
        local base = "/sys/class/power_supply/" .. name
        local typ = readText(base .. "/type")
        if typ == "Battery" and batteryDir == nil then
            batteryDir = base
        elseif typ == "Mains" or typ == "USB" or typ == "USB_C" or typ == "Wireless" then
            externalDirs[#externalDirs + 1] = base
        end
    end
end

local function detectGpu()
    gpuFreqPath = nil
    local ok, names = pcall(noctalia.listDir, "/sys/class/drm")
    if not ok or type(names) ~= "table" then
        return
    end
    for _, name in ipairs(names) do
        if name:sub(1, 4) == "card" and name:find("-", 1, true) == nil then
            local base = "/sys/class/drm/" .. name
            local maxPath = base .. "/gt_max_freq_mhz"
            if readText(maxPath) ~= "" then
                gpuFreqPath = { act = base .. "/gt_act_freq_mhz", max = maxPath }
                return
            end
        end
    end
end

local function detectBacklight()
    backlightDir = nil
    local ok, names = pcall(noctalia.listDir, "/sys/class/backlight")
    if not ok or type(names) ~= "table" then
        return
    end
    for _, name in ipairs(names) do
        local base = "/sys/class/backlight/" .. name
        if readText(base .. "/max_brightness") ~= "" then
            backlightDir = base
            return
        end
    end
end

local function readBrightness()
    if backlightDir == nil then
        return nil
    end
    local cur = tonumber(readText(backlightDir .. "/brightness"))
    local max = tonumber(readText(backlightDir .. "/max_brightness"))
    if cur == nil or max == nil or max <= 0 then
        return nil
    end
    return lb.clamp(cur / max, 0, 1)
end

local function readBattery()
    if batteryDir == nil then
        return nil
    end
    local capacity = tonumber(readText(batteryDir .. "/capacity"))
    local status = readText(batteryDir .. "/status")
    local energyNow = tonumber(readText(batteryDir .. "/energy_now"))
    local energyFull = tonumber(readText(batteryDir .. "/energy_full"))
    local powerNow = tonumber(readText(batteryDir .. "/power_now"))

    if capacity == nil and energyNow ~= nil and energyFull ~= nil and energyFull > 0 then
        capacity = energyNow / energyFull * 100
    end
    if capacity == nil then
        return nil
    end

    local ac = false
    for _, base in ipairs(externalDirs) do
        if readText(base .. "/online") == "1" then
            ac = true
            break
        end
    end

    local charging = status == "Charging"
    local full = status == "Full"
    local minutes = nil
    if status == "Discharging" and not ac and powerNow ~= nil and powerNow > 0 and energyNow ~= nil then
        minutes = lb.round(energyNow / powerNow * 60)
    elseif charging and powerNow ~= nil and powerNow > 0 and energyNow ~= nil and energyFull ~= nil then
        minutes = lb.round((energyFull - energyNow) / powerNow * 60)
    end

    return {
        percent = lb.clamp(lb.round(capacity), 0, 100),
        status = status,
        charging = charging,
        full = full,
        plug = ac or charging or full,
        ac = ac,
        lowPower = lowPower,
        minutes = minutes,
    }
end

local function procSample()
    local cpu = nil
    local okStat, stat = pcall(noctalia.readFile, "/proc/stat")
    if okStat and type(stat) == "string" then
        local cur = lb.parseProcCpu(stat)
        if cur ~= nil then
            if lastCpu ~= nil then
                local dt = cur.total - lastCpu.total
                local di = cur.idle - lastCpu.idle
                if dt > 0 then
                    cpu = lb.clamp((dt - di) / dt * 100, 0, 100)
                end
            end
            lastCpu = cur
        end
    end

    local ram = nil
    local okMem, meminfo = pcall(noctalia.readFile, "/proc/meminfo")
    if okMem and type(meminfo) == "string" then
        ram = lb.parseMeminfo(meminfo)
    end

    local net = nil
    local okNet, netdev = pcall(noctalia.readFile, "/proc/net/dev")
    if okNet and type(netdev) == "string" then
        local cur = lb.parseNetDev(netdev)
        local now = os.clock()
        if cur ~= nil and lastNet ~= nil then
            local dt = now - lastNet.at
            if dt > 0.2 then
                net = {
                    rxBytesPerSec = math.max(0, (cur.rx - lastNet.rx) / dt),
                    txBytesPerSec = math.max(0, (cur.tx - lastNet.tx) / dt),
                }
            end
        end
        lastNet = { rx = cur and cur.rx or 0, tx = cur and cur.tx or 0, at = now }
    end

    return cpu, ram, net
end

local function sampleSystem()
    local ok, stats = pcall(noctalia.systemStats)
    local have = ok and type(stats) == "table"

    local pressure = lb.parseMemPressure(readText("/proc/pressure/memory"))
    if pressure ~= nil then
        snap.memPressure = pressure
    end
    if have then
        if type(stats.cpu) == "table" then
            snap.cpu = tonumber(stats.cpu.usagePercent)
            snap.cpuTemp = tonumber(stats.cpu.tempC)
        end
        if type(stats.ram) == "table" then
            snap.ram = stats.ram
        end
        if type(stats.swap) == "table" then
            snap.swap = stats.swap
        end
        if type(stats.net) == "table" then
            snap.net = {
                rxBytesPerSec = tonumber(stats.net.rxBytesPerSec) or 0,
                txBytesPerSec = tonumber(stats.net.txBytesPerSec) or 0,
                interfaces = stats.net.interfaces,
            }
        end
        if type(stats.loadAvg) == "table" then
            snap.loadAvg = stats.loadAvg
        end
        if type(stats.gpu) == "table" then
            snap.gpu = {
                usagePercent = tonumber(stats.gpu.usagePercent),
                tempC = tonumber(stats.gpu.tempC),
                vramUsedBytes = tonumber(stats.gpu.vramUsedBytes),
                vramTotalBytes = tonumber(stats.gpu.vramTotalBytes),
            }
        end
    end

    if gpuFreqPath ~= nil and (snap.gpu == nil or snap.gpu.usagePercent == nil) then
        local act = tonumber(readText(gpuFreqPath.act))
        local max = tonumber(readText(gpuFreqPath.max))
        if act ~= nil and max ~= nil and max > 0 then
            snap.gpu = snap.gpu or {}
            snap.gpu.usagePercent = lb.clamp(act / max * 100, 0, 100)
            snap.gpu.approx = true
        end
    end

    if have then
        if snap.cpu == nil or snap.ram == nil or snap.net == nil then
            local cpu, ram, net = procSample()
            if snap.cpu == nil then
                snap.cpu = cpu or 0
            end
            if snap.ram == nil then
                snap.ram = ram
            end
            if snap.net == nil then
                snap.net = net or { rxBytesPerSec = 0, txBytesPerSec = 0 }
            end
        end
    else
        local cpu, ram, net = procSample()
        if cpu ~= nil then
            snap.cpu = cpu
        elseif snap.cpu == nil then
            snap.cpu = 0
        end
        if ram ~= nil then
            snap.ram = ram
        end
        if net ~= nil then
            snap.net = net
        elseif snap.net == nil then
            snap.net = { rxBytesPerSec = 0, txBytesPerSec = 0 }
        end
    end
end

local function commandExists(name)
    local ok, exists = pcall(noctalia.commandExists, name)
    return ok and exists == true
end

local function samplePowerProfile()
    local profile = readText("/sys/firmware/acpi/platform_profile")
    if profile ~= "" then
        lowPower = profile == "low-power" or profile == "quiet"
        return
    end
    if not commandExists("powerprofilesctl") then
        lowPower = false
        return
    end
    noctalia.runAsync({ "powerprofilesctl", "get" }, function(res)
        if type(res) == "table" and res.exitCode == 0 then
            local name = lb.trim(res.stdout)
            lowPower = name == "power-saver" or name == "low-power"
        end
    end, 1500)
end

local function publish()
    snap.t = os.time()
    local ok, err = pcall(noctalia.state.set, SNAP, snap)
    if not ok then
        noctalia.log("[superbar] state.set failed: " .. tostring(err))
    end
end

local function sampleVolume()
    if not commandExists("wpctl") then
        return
    end
    noctalia.runAsync("wpctl get-volume @DEFAULT_AUDIO_SINK@", function(res)
        if type(res) ~= "table" or res.exitCode ~= 0 then
            return
        end
        local volume = lb.parseVolume(res.stdout)
        if volume ~= nil then
            snap.volume = volume
            publish()
        end
    end, 1500)
end

local function sampleWifi()
    if not commandExists("nmcli") then
        return
    end
    noctalia.runAsync("LC_ALL=C nmcli -t -f IN-USE,SSID,SIGNAL,SECURITY dev wifi list", function(res)
        if type(res) ~= "table" or res.exitCode ~= 0 then
            return
        end
        local list = lb.parseWifiList(res.stdout)
        local active = nil
        for _, network in ipairs(list) do
            if network.active then
                active = network
                break
            end
        end
        if active ~= nil then
            snap.wifi = {
                ssid = active.ssid,
                signal = active.signal,
                security = active.security,
            }
        else
            snap.wifi = nil
        end
        publish()
    end, 4000)
end

local initialized = false

local function init()
    if initialized then
        return
    end
    initialized = true
    detectDevices()
    detectGpu()
    detectBacklight()
    samplePowerProfile()

    noctalia.state.watch(POKE, function()
        sampleSystem()
        snap.battery = readBattery()
        snap.brightness = readBrightness()
        publish()
        sampleVolume()
        sampleWifi()
    end)

    sampleSystem()
    snap.battery = readBattery()
    snap.brightness = readBrightness()
    publish()
    sampleVolume()
    sampleWifi()
end

function onEnable()
    init()
end

function onConfigChanged()
    detectDevices()
    detectGpu()
    detectBacklight()
end

function update()
    noctalia.setUpdateInterval(1000)
    ticks += 1
    sampleSystem()
    snap.battery = readBattery()
    snap.brightness = readBrightness()
    publish()
    if ticks == 1 or ticks % 2 == 0 then
        sampleVolume()
    end
    if ticks == 1 or ticks % 5 == 0 then
        sampleWifi()
    end
    if ticks % 10 == 0 then
        samplePowerProfile()
    end
end

init()
