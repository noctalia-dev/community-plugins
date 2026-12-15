--!nocheck
-- SuperBar bar widget: draws one combined icon (GPU/disk bars, battery ring with
-- Wi-Fi inside, brightness-tinted volume dots, CPU/memory bars) as an SVG that is
-- written to the plugin data dir and rendered with ui.image.
-- Left click opens the details panel; right click asks the service to resample.

local lb = require("./lib/superbar.luau")
local icon = require("./lib/icon.luau")

local MAX_FILES = 48

local snap = noctalia.state.get(lb.SNAP_KEY) or {}
local iconDir = nil
local files = {}

local function instanceDir()
    if iconDir ~= nil then
        return iconDir
    end
    local ok, dir = pcall(noctalia.pluginDataDir)
    if not ok or type(dir) ~= "string" or dir == "" then
        return nil
    end
    local id = tostring({}):gsub("[^%w]", "")
    iconDir = dir .. "/icons/" .. id
    local okMkdir = pcall(noctalia.mkdirAll, iconDir)
    if not okMkdir then
        iconDir = nil
        return nil
    end
    local okList, existing = pcall(noctalia.listDir, iconDir)
    if okList and type(existing) == "table" then
        for _, name in ipairs(existing) do
            pcall(noctalia.removeFile, iconDir .. "/" .. name)
        end
    end
    return iconDir
end

local function svgFile(svg)
    local dir = instanceDir()
    if dir == nil then
        return nil
    end
    local hash = 5381
    for i = 1, #svg do
        hash = (hash * 33 + string.byte(svg, i)) % 2147483647
    end
    local path = string.format("%s/%d.svg", dir, hash)
    local okExists, exists = pcall(noctalia.fileExists, path)
    if not (okExists and exists) then
        local okWrite, written = pcall(noctalia.writeFile, path, svg)
        if not (okWrite and written) then
            return nil
        end
        files[#files + 1] = path
        if #files > MAX_FILES then
            local old = table.remove(files, 1)
            pcall(noctalia.removeFile, old)
        end
    end
    return path
end

local function roleColor(role, fallback)
    local ok, value = pcall(noctalia.getColor, role)
    if ok and type(value) == "string" and #value >= 7 then
        return value:sub(1, 7)
    end
    return fallback
end

local function palette()
    return {
        on_surface = roleColor("on_surface", "#e6e6e6"),
        green = lb.GREEN,
        red = lb.RED,
        yellow = lb.YELLOW,
    }
end

local function batteryText(battery)
    local percent = lb.round(battery.percent or 0)
    local text = string.format("%d%% · %s", percent, lb.batteryStatusText(battery))
    if type(battery.minutes) == "number" and battery.minutes > 0 then
        local duration = lb.duration(battery.minutes)
        if duration ~= "" then
            if battery.charging then
                text = text .. " · " .. string.format(lb.tr("tt_until_full", "%s until full"), duration)
            else
                text = text .. " · " .. string.format(lb.tr("tt_time_left", "%s left"), duration)
            end
        end
    end
    return text
end

local function wifiText(wifi)
    if type(wifi) == "table" and type(wifi.ssid) == "string" and wifi.ssid ~= "" then
        return string.format("%s · %d%%", wifi.ssid, lb.round(wifi.signal or 0))
    end
    return lb.tr("wifi_not_connected", "Not connected")
end

local function volumeText(volume)
    if type(volume) ~= "table" then
        return "--"
    end
    if volume.muted then
        return lb.tr("volume_muted", "Muted")
    end
    return string.format("%d%%", lb.round((volume.level or 0) * 100))
end

local function buildTooltip(diskPct)
    local rows = {}
    local function push(key, value)
        if type(value) == "string" and value ~= "" then
            rows[#rows + 1] = { key = lb.tr(key, key), value = value }
        end
    end

    if type(snap.cpu) == "number" then
        local text = string.format("%d%%", lb.round(snap.cpu))
        if type(snap.cpuTemp) == "number" then
            text = text .. string.format(" · %d°C", lb.round(snap.cpuTemp))
        end
        push("tt_cpu", text)
    end
    if type(snap.ram) == "table" then
        local usedMb = tonumber(snap.ram.usedMb) or 0
        local totalMb = tonumber(snap.ram.totalMb) or 0
        local percent = tonumber(snap.ram.usagePercent) or 0
        push(
            "tt_mem",
            string.format(
                lb.tr("tt_mem_value", "%s / %s (%d%%)"),
                lb.bytes(usedMb * 1048576),
                lb.bytes(totalMb * 1048576),
                lb.round(percent)
            )
        )
    end
    if type(snap.gpu) == "table" then
        local gpuPct = tonumber(snap.gpu.usagePercent)
        if gpuPct ~= nil then
            local text = string.format("%d%%", lb.round(gpuPct))
            if type(snap.gpu.tempC) == "number" then
                text = text .. string.format(" · %d°C", lb.round(snap.gpu.tempC))
            end
            push("tt_gpu", text)
        end
    end
    if type(diskPct) == "number" then
        push("tt_disk", string.format("%d%%", lb.round(diskPct)))
    end
    if type(snap.net) == "table" then
        push(
            "tt_net",
            string.format(
                lb.tr("tt_net_value", "↓ %s/s ↑ %s/s"),
                lb.rate(tonumber(snap.net.rxBytesPerSec) or 0),
                lb.rate(tonumber(snap.net.txBytesPerSec) or 0)
            )
        )
    end
    if type(snap.battery) == "table" then
        push("tt_battery", batteryText(snap.battery))
    end
    push("tt_wifi", wifiText(snap.wifi))
    push("tt_volume", volumeText(snap.volume))
    push("tt_hint", lb.tr("tt_hint", "Left click: details · right click: refresh"))
    return rows
end

local function render()
    local pal = palette()
    local cpu = tonumber(snap.cpu) or 0
    local ramPct = type(snap.ram) == "table" and (tonumber(snap.ram.usagePercent) or 0) or 0
    local battery = type(snap.battery) == "table" and snap.battery or nil
    local volume = type(snap.volume) == "table" and snap.volume or nil
    local wifi = type(snap.wifi) == "table" and snap.wifi or nil
    local gpuPct = type(snap.gpu) == "table" and (tonumber(snap.gpu.usagePercent) or 0) or 0

    local diskPct = nil
    local okDisk, diskStats = pcall(noctalia.diskStats, "/")
    if okDisk and type(diskStats) == "table" then
        diskPct = tonumber(diskStats.usagePercent)
    end
    local brightness = tonumber(snap.brightness)
    if brightness == nil then
        brightness = 1
    end
    local dotColor = ink
    if lb.flag("show_brightness", true) then
        dotColor = lb.brightnessColor(brightness)
    end

    local ink = pal.on_surface
    local cpuColor = ink
    if cpu >= 90 then
        cpuColor = pal.red
    elseif cpu >= 75 then
        cpuColor = lb.ORANGE
    end
    local memColor = ink
    local pressure = tonumber(snap.memPressure)
    if pressure ~= nil then
        if pressure >= 4 then
            memColor = pal.red
        elseif pressure >= 2 then
            memColor = lb.ORANGE
        end
    elseif ramPct >= 90 then
        memColor = pal.red
    elseif ramPct >= 80 then
        memColor = lb.ORANGE
    end
    local gpuColor = ink
    if gpuPct >= 90 then
        gpuColor = pal.red
    elseif gpuPct >= 75 then
        gpuColor = lb.ORANGE
    end
    local diskColor = ink
    if diskPct ~= nil then
        if diskPct >= 90 then
            diskColor = pal.red
        elseif diskPct >= 80 then
            diskColor = lb.ORANGE
        end
    end

    local svg, widthUnits, heightUnits = icon.build({
        showGpu = lb.flag("show_gpu_bars", true),
        showDisk = lb.flag("show_disk_bars", true),
        showCpu = lb.flag("show_cpu_bars", true),
        showMem = lb.flag("show_mem_bars", true),
        showWifi = lb.flag("show_wifi", true),
        showVolume = lb.flag("show_volume_dots", true),
        gpu = lb.clamp(gpuPct / 100, 0, 1),
        disk = lb.clamp((diskPct or 0) / 100, 0, 1),
        cpu = lb.clamp(cpu / 100, 0, 1),
        mem = lb.clamp(ramPct / 100, 0, 1),
        gpuColor = gpuColor,
        diskColor = diskColor,
        cpuColor = cpuColor,
        memColor = memColor,
        volume = volume and volume.level or 0,
        muted = volume and volume.muted == true or false,
        dotColor = dotColor,
        wifi = { connected = wifi ~= nil, bars = lb.signalBars(wifi and wifi.signal or 0) },
        battery = battery,
        palette = pal,
    })

    local path = svgFile(svg)
    local height = lb.clamp(lb.round(lb.number("icon_height", 20)), 10, 32)
    local width = math.max(1, lb.round(height * widthUnits / heightUnits))

    local children = {}
    if path ~= nil then
        children[#children + 1] = ui.image({
            key = "icon:" .. path,
            path = path,
            width = width,
            height = height,
            fit = "contain",
        })
    else
        children[#children + 1] = ui.glyph({ name = "battery", size = 14 })
    end

    local container = barWidget.isVertical() and ui.column or ui.row
    barWidget.render(container({ gap = 4, align = "center" }, children))
    barWidget.setTooltip(buildTooltip(diskPct))
end

noctalia.state.watch(lb.SNAP_KEY, function(value)
    if type(value) == "table" then
        snap = value
        render()
    end
end)

function update()
    noctalia.setUpdateInterval(1000)
    render()
end

function onClick()
    noctalia.togglePanel("ylxc/superbar:panel")
end

function onRightClick()
    pcall(noctalia.state.set, lb.POKE_KEY, os.time())
end

function onIpc(event, _payload)
    if event == "refresh" or event == "poke" then
        pcall(noctalia.state.set, lb.POKE_KEY, os.time())
    elseif event == "panel" then
        noctalia.togglePanel("ylxc/superbar:panel")
    end
end
