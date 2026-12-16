--!nocheck
-- SuperBar details panel: compact overview rows (CPU, memory, storage, battery,
-- brightness, network), volume slider/mute/output list and a Wi-Fi network list
-- with password prompt. Both lists are collapsible.

local lb = require("./lib/superbar.luau")

local open = false
local outputsExpanded = true
local wifiExpanded = true
local snap = {}
local wifiList = {}
local wifiLoading = false
local wifiBusy = false
local wifiError = nil
local wifiTarget = nil
local wifiPassword = ""
local sinks = {}
local defaultSink = nil
local sinksLoading = false
local audioError = nil
local message = nil
local pendingVolume = nil -- { level, at }

local render

local function poke()
    pcall(noctalia.state.set, lb.POKE_KEY, os.time())
end

local function commandExists(name)
    local ok, exists = pcall(noctalia.commandExists, name)
    return ok and exists == true
end

local function maybeRender()
    if open then
        render()
    end
end

local function refreshWifi()
    if not commandExists("nmcli") then
        wifiList = {}
        wifiError = lb.tr("panel_wifi_no_nmcli", "NetworkManager (nmcli) is not available")
        maybeRender()
        return
    end
    wifiLoading = true
    wifiError = nil
    local started = noctalia.runAsync(
        "LC_ALL=C nmcli -t -f IN-USE,SSID,SIGNAL,SECURITY dev wifi list",
        function(res)
            wifiLoading = false
            if type(res) ~= "table" or res.exitCode ~= 0 then
                local err = type(res) == "table" and lb.trim(res.stderr or "") or ""
                wifiError = err ~= "" and err or lb.tr("panel_scan_failed", "Scan failed")
            else
                wifiList = lb.parseWifiList(res.stdout)
                wifiError = nil
            end
            maybeRender()
        end,
        8000
    )
    if not started then
        wifiLoading = false
        wifiError = lb.tr("panel_error_start", "Could not start the command")
    end
    maybeRender()
end

local function refreshSinks()
    if not commandExists("pactl") then
        sinks = {}
        audioError = lb.tr("panel_no_pactl", "pactl is not available")
        maybeRender()
        return
    end
    sinksLoading = true
    noctalia.runAsync({ "pactl", "-f", "json", "list", "sinks" }, function(res)
        sinksLoading = false
        if type(res) == "table" and res.exitCode == 0 then
            local okJson, decoded = pcall(noctalia.json.decode, res.stdout)
            if okJson and type(decoded) == "table" then
                local out = {}
                for _, sink in ipairs(decoded) do
                    if type(sink) == "table" and type(sink.name) == "string" then
                        out[#out + 1] = {
                            name = sink.name,
                            description = type(sink.description) == "string" and sink.description or sink.name,
                        }
                    end
                end
                sinks = out
                audioError = nil
            end
        end
        maybeRender()
    end, 5000)
    noctalia.runAsync({ "pactl", "get-default-sink" }, function(res)
        if type(res) == "table" and res.exitCode == 0 then
            defaultSink = lb.trim(res.stdout)
        end
        maybeRender()
    end, 3000)
    maybeRender()
end

local function refreshAll()
    refreshWifi()
    refreshSinks()
    poke()
end

local function currentVolume()
    if pendingVolume ~= nil then
        return pendingVolume.level
    end
    local volume = type(snap.volume) == "table" and snap.volume or {}
    return tonumber(volume.level) or 0
end

local function previewVolume(level)
    pendingVolume = { level = lb.clamp(level, 0, 1), at = os.clock() }
    maybeRender()
end

local function commitVolume()
    local level = currentVolume()
    local pct = lb.clamp(lb.round(level * 100), 0, 100)
    local volume = type(snap.volume) == "table" and snap.volume or { level = 0, muted = false }
    snap = snap or {}
    snap.volume = { level = pct / 100, muted = volume.muted == true }
    pendingVolume = { level = pct / 100, at = os.clock() }
    noctalia.runAsync(string.format("wpctl set-volume @DEFAULT_AUDIO_SINK@ %d%%", pct), function()
        poke()
        maybeRender()
    end, 2000)
    maybeRender()
end

local function toggleMute()
    local volume = type(snap.volume) == "table" and snap.volume or { level = 0, muted = false }
    snap = snap or {}
    snap.volume = { level = tonumber(volume.level) or 0, muted = not (volume.muted == true) }
    noctalia.runAsync("wpctl set-mute @DEFAULT_AUDIO_SINK@ toggle", function()
        poke()
        maybeRender()
    end, 2000)
    maybeRender()
end

local function setDefaultSink(name)
    if type(name) ~= "string" or name == "" then
        return
    end
    defaultSink = name
    noctalia.runAsync({ "pactl", "set-default-sink", name }, function(res)
        if type(res) == "table" and res.exitCode == 0 then
            audioError = nil
            poke()
            refreshSinks()
        else
            audioError = lb.tr("panel_error_switch", "Could not switch output")
        end
        maybeRender()
    end, 3000)
    maybeRender()
end

local function connectWifi(ssid, password)
    if wifiBusy then
        return
    end
    wifiBusy = true
    wifiError = nil
    message = nil
    local argv = { "env", "LC_ALL=C", "nmcli", "device", "wifi", "connect", ssid }
    if type(password) == "string" and password ~= "" then
        argv[#argv + 1] = "password"
        argv[#argv + 1] = password
    end
    local started = noctalia.runAsync(argv, function(res)
        wifiBusy = false
        if type(res) == "table" and res.exitCode == 0 then
            wifiTarget = nil
            wifiPassword = ""
            message = lb.tr("panel_connected", "Connected")
            poke()
            refreshWifi()
        else
            local err = type(res) == "table" and lb.trim(res.stderr or "") or ""
            local lower = err:lower()
            local needsSecret = password == nil
                and (lower:find("secret", 1, true) ~= nil or lower:find("password", 1, true) ~= nil)
            if needsSecret then
                wifiTarget = ssid
                wifiPassword = ""
                wifiError = nil
            else
                wifiError = err ~= "" and err or lb.tr("panel_connect_failed", "Connection failed")
            end
        end
        maybeRender()
    end, 25000)
    if not started then
        wifiBusy = false
        wifiError = lb.tr("panel_error_start", "Could not start the command")
    end
    maybeRender()
end

local function sectionTitle(text, glyphName)
    return ui.row({ gap = 8, align = "center" }, {
        ui.glyph({ name = glyphName, size = 14, color = "primary" }),
        ui.label({ text = text, fontWeight = "semibold" }),
    })
end

local function percentColor(percent, warn, crit)
    if percent >= crit then
        return "error"
    end
    if percent >= warn then
        return "tertiary"
    end
    return "primary"
end

local function metric(opts)
    local color = opts.color or "on_surface"
    local rowChildren = {}
    rowChildren[#rowChildren + 1] = ui.glyph({ name = opts.glyph, size = 14, color = color })
    rowChildren[#rowChildren + 1] = ui.row({ width = 70, align = "center" }, {
        ui.label({ text = opts.label, maxLines = 1 }),
    })
    if type(opts.progress) == "number" then
        rowChildren[#rowChildren + 1] = ui.progress({
            flexGrow = 1,
            progress = lb.clamp(opts.progress, 0, 1),
            height = 6,
            radius = 3,
            fill = color,
            track = "surface_container",
        })
        rowChildren[#rowChildren + 1] = ui.label({
            text = opts.value,
            width = 48,
            textAlign = "end",
            fontWeight = "semibold",
            color = color,
            maxLines = 1,
        })
    else
        rowChildren[#rowChildren + 1] = ui.label({
            text = opts.value,
            flexGrow = 1,
            textAlign = "end",
            color = color,
            maxLines = 1,
        })
    end
    return ui.row({ gap = 10, align = "center" }, rowChildren)
end

render = function()
    if not open then
        return
    end

    local s = type(snap) == "table" and snap or {}
    local cpu = tonumber(s.cpu) or 0
    local ram = type(s.ram) == "table" and s.ram or {}
    local net = type(s.net) == "table" and s.net or {}
    local battery = type(s.battery) == "table" and s.battery or nil
    local volume = type(s.volume) == "table" and s.volume or { level = 0, muted = false }
    local level = currentVolume()
    local muted = volume.muted == true
    local wifi = type(s.wifi) == "table" and s.wifi or nil

    local disk = nil
    local okDisk, diskStats = pcall(noctalia.diskStats, "/")
    if okDisk and type(diskStats) == "table" then
        disk = diskStats
    end

    local metrics = {}

    local cpuColor = percentColor(cpu, 50, 90)
    metrics[#metrics + 1] = metric({
        glyph = "cpu",
        label = lb.tr("panel_cpu", "CPU"),
        value = string.format("%d%%", lb.round(cpu)),
        color = cpuColor,
        progress = cpu / 100,
    })

    local ramPct = tonumber(ram.usagePercent) or 0
    metrics[#metrics + 1] = metric({
        glyph = "database",
        label = lb.tr("panel_mem", "Memory"),
        value = string.format("%d%%", lb.round(ramPct)),
        color = percentColor(ramPct, 80, 90),
        progress = ramPct / 100,
    })

    if disk ~= nil then
        local diskPct = tonumber(disk.usagePercent) or 0
        metrics[#metrics + 1] = metric({
            glyph = "server",
            label = lb.tr("panel_disk", "Storage"),
            value = string.format("%d%%", lb.round(diskPct)),
            color = percentColor(diskPct, 80, 90),
            progress = diskPct / 100,
        })
    end

    if battery ~= nil then
        local percent = lb.round(tonumber(battery.percent) or 0)
        local bColor = lb.batteryColor(battery, "on_surface", lb.GREEN, lb.RED)
        metrics[#metrics + 1] = metric({
            glyph = battery.charging and "battery-charging" or "battery",
            label = lb.tr("panel_battery", "Battery"),
            value = string.format("%d%%", percent),
            color = bColor,
            progress = percent / 100,
        })
    end

    local brightness = tonumber(s.brightness)
    if brightness ~= nil and lb.flag("show_brightness", true) then
        local pct = lb.round(lb.clamp(brightness, 0, 1) * 100)
        metrics[#metrics + 1] = metric({
            glyph = "sun",
            label = lb.tr("panel_brightness", "Brightness"),
            value = string.format("%d%%", pct),
            color = "primary",
            progress = lb.clamp(brightness, 0, 1),
        })
    end

    local rx = tonumber(net.rxBytesPerSec) or 0
    local tx = tonumber(net.txBytesPerSec) or 0
    metrics[#metrics + 1] = metric({
        glyph = "arrows-down-up",
        label = lb.tr("panel_network", "Network"),
        value = string.format("↓ %s/s  ↑ %s/s", lb.rate(rx), lb.rate(tx)),
        color = "on_surface",
    })

    local volumeChildren = {}
    local volumeRow = {}
    volumeRow[#volumeRow + 1] = ui.glyph({
        name = muted and "volume-off" or "volume",
        size = 14,
        color = "primary",
    })
    volumeRow[#volumeRow + 1] = ui.slider({
        min = 0,
        max = 100,
        step = 1,
        value = lb.round(level * 100),
        flexGrow = 1,
        onChange = function(value)
            previewVolume((tonumber(value) or 0) / 100)
        end,
        onDragEnd = function()
            commitVolume()
        end,
    })
    volumeRow[#volumeRow + 1] = ui.label({
        text = string.format("%d%%", lb.round(level * 100)),
        fontWeight = "semibold",
        width = 42,
        textAlign = "end",
    })
    volumeRow[#volumeRow + 1] = ui.button({
        glyph = muted and "volume-off" or "volume",
        variant = "ghost",
        tooltip = muted and lb.tr("panel_unmute", "Unmute") or lb.tr("panel_mute", "Mute"),
        onClick = function()
            toggleMute()
        end,
    })
    volumeChildren[#volumeChildren + 1] = ui.row({ gap = 8, align = "center" }, volumeRow)

    local outputsLabel = lb.tr("panel_outputs", "Output devices")
    if #sinks > 0 then
        outputsLabel = string.format("%s · %d", outputsLabel, #sinks)
    end
    volumeChildren[#volumeChildren + 1] = ui.row({
        key = "toggle-outputs",
        gap = 6,
        align = "center",
        paddingV = 2,
        onClick = function()
            outputsExpanded = not outputsExpanded
            maybeRender()
        end,
    }, {
        ui.glyph({
            name = outputsExpanded and "chevron-down" or "chevron-right",
            size = 14,
            color = "on_surface_variant",
        }),
        ui.label({ text = outputsLabel, color = "on_surface_variant", fontSize = 11 }),
    })
    if outputsExpanded and #sinks == 0 then
        local emptyText = sinksLoading and lb.tr("panel_loading", "Loading…") or lb.tr("panel_no_outputs", "No audio output found")
        volumeChildren[#volumeChildren + 1] = ui.label({ text = emptyText, color = "on_surface_variant" })
    elseif outputsExpanded then
        for _, sink in ipairs(sinks) do
            local active = sink.name == defaultSink
            local rowChildren = {}
            rowChildren[#rowChildren + 1] = ui.glyph({
                name = active and "volume" or "speaker",
                size = 14,
                color = active and "primary" or "on_surface_variant",
            })
            rowChildren[#rowChildren + 1] = ui.label({ text = sink.description, flexGrow = 1, maxLines = 1 })
            if active then
                rowChildren[#rowChildren + 1] = ui.label({
                    text = lb.tr("panel_active", "Active"),
                    color = "primary",
                    fontSize = 11,
                })
            end
            volumeChildren[#volumeChildren + 1] = ui.row({
                key = "sink-" .. sink.name,
                gap = 8,
                align = "center",
                paddingH = 8,
                paddingV = 6,
                radius = 8,
                fill = active and "secondary/0.18" or nil,
                onClick = (function()
                    if active then
                        return nil
                    end
                    return function()
                        setDefaultSink(sink.name)
                    end
                end)()
            }, rowChildren)
        end
    end
    if outputsExpanded and audioError ~= nil and audioError ~= "" then
        volumeChildren[#volumeChildren + 1] = ui.label({ text = audioError, color = "error", fontSize = 11 })
    end

    -- ── Wi-Fi ──
    local wifiChildren = {}
    local currentText = lb.tr("panel_wifi_not_connected", "Not connected")
    if wifi ~= nil and type(wifi.ssid) == "string" and wifi.ssid ~= "" then
        currentText = string.format("%s · %d%%", wifi.ssid, lb.round(tonumber(wifi.signal) or 0))
    end
    wifiChildren[#wifiChildren + 1] = ui.row({ gap = 8, align = "center" }, {
        ui.glyph({ name = "wifi", size = 14, color = wifi ~= nil and "primary" or "on_surface_variant" }),
        ui.label({ text = currentText, flexGrow = 1, maxLines = 1 }),
        ui.button({
            glyph = "refresh",
            variant = "ghost",
            tooltip = lb.tr("panel_wifi_rescan", "Scan again"),
            onClick = function()
                if not wifiLoading then
                    refreshWifi()
                end
            end,
        }),
    })

    local networksLabel = lb.tr("panel_networks", "Nearby networks")
    if #wifiList > 0 then
        networksLabel = string.format("%s · %d", networksLabel, #wifiList)
    end
    wifiChildren[#wifiChildren + 1] = ui.row({
        key = "toggle-wifi",
        gap = 6,
        align = "center",
        paddingV = 2,
        onClick = function()
            wifiExpanded = not wifiExpanded
            maybeRender()
        end,
    }, {
        ui.glyph({
            name = wifiExpanded and "chevron-down" or "chevron-right",
            size = 14,
            color = "on_surface_variant",
        }),
        ui.label({ text = networksLabel, color = "on_surface_variant", fontSize = 11 }),
    })

    if wifiExpanded then
    if wifiLoading then
        wifiChildren[#wifiChildren + 1] = ui.label({
            text = lb.tr("panel_wifi_scanning", "Scanning networks…"),
            color = "on_surface_variant",
            fontSize = 11,
        })
    elseif #wifiList == 0 then
        wifiChildren[#wifiChildren + 1] = ui.label({
            text = lb.tr("panel_wifi_none", "No networks found"),
            color = "on_surface_variant",
            fontSize = 11,
        })
    else
        for _, network in ipairs(wifiList) do
            local secured = type(network.security) == "string" and network.security ~= ""
            local rowChildren = {}
            rowChildren[#rowChildren + 1] = ui.glyph({
                name = "wifi",
                size = 14,
                color = network.active and "primary" or "on_surface_variant",
            })
            rowChildren[#rowChildren + 1] = ui.label({ text = network.ssid, flexGrow = 1, maxLines = 1 })
            if secured then
                rowChildren[#rowChildren + 1] = ui.glyph({ name = "lock", size = 12, color = "on_surface_variant" })
            end
            rowChildren[#rowChildren + 1] = ui.label({
                text = string.format("%d%%", lb.round(tonumber(network.signal) or 0)),
                color = "on_surface_variant",
                fontSize = 11,
            })
            if network.active then
                rowChildren[#rowChildren + 1] = ui.glyph({ name = "check", size = 14, color = "primary" })
            end
            local clickHandler = nil
            if not network.active then
                clickHandler = function()
                    connectWifi(network.ssid, nil)
                end
            end
            wifiChildren[#wifiChildren + 1] = ui.row({
                key = "wifi-" .. network.ssid,
                gap = 8,
                align = "center",
                paddingH = 8,
                paddingV = 6,
                radius = 8,
                fill = network.active and "secondary/0.18" or nil,
                onClick = clickHandler,
            }, rowChildren)

            if wifiTarget == network.ssid and secured then
                local pwChildren = {}
                pwChildren[#pwChildren + 1] = ui.input({
                    key = "wifi-pw-" .. network.ssid,
                    password = true,
                    placeholder = string.format(lb.tr("panel_wifi_password", "Password for %s"), network.ssid),
                    onChange = function(value)
                        wifiPassword = value
                    end,
                    onSubmit = function()
                        connectWifi(network.ssid, wifiPassword)
                    end,
                })
                pwChildren[#pwChildren + 1] = ui.row({ gap = 8, align = "center" }, {
                    ui.button({
                        text = wifiBusy and lb.tr("panel_wifi_connecting", "Connecting…") or lb.tr("panel_wifi_connect", "Connect"),
                        variant = "primary",
                        onClick = function()
                            connectWifi(network.ssid, wifiPassword)
                        end,
                    }),
                    ui.button({
                        text = lb.tr("panel_wifi_cancel", "Cancel"),
                        variant = "ghost",
                        onClick = function()
                            wifiTarget = nil
                            wifiPassword = ""
                            maybeRender()
                        end,
                    }),
                })
                wifiChildren[#wifiChildren + 1] = ui.column({
                    key = "wifi-pw-box-" .. network.ssid,
                    gap = 6,
                    paddingH = 8,
                    paddingV = 2,
                }, pwChildren)
            end
        end
    end
    if wifiBusy then
        wifiChildren[#wifiChildren + 1] = ui.label({
            text = lb.tr("panel_wifi_connecting", "Connecting…"),
            color = "on_surface_variant",
            fontSize = 11,
        })
    end
    if wifiError ~= nil and wifiError ~= "" then
        wifiChildren[#wifiChildren + 1] = ui.label({ text = wifiError, color = "error", fontSize = 11 })
    end
    end

    local sections = {}
    sections[#sections + 1] = ui.column({ gap = 10, align = "stretch" }, {
        sectionTitle(lb.tr("panel_overview", "Overview"), "gauge"),
        ui.column({ gap = 12, align = "stretch" }, metrics),
    })
    sections[#sections + 1] = ui.column({ gap = 10, align = "stretch" }, {
        sectionTitle(lb.tr("panel_volume", "Volume"), "volume"),
        ui.column({ gap = 8, align = "stretch" }, volumeChildren),
    })
    sections[#sections + 1] = ui.column({ gap = 10, align = "stretch" }, {
        sectionTitle(lb.tr("panel_wifi", "Wi-Fi"), "wifi"),
        ui.column({ gap = 6, align = "stretch" }, wifiChildren),
    })

    local rootChildren = {}
    if type(message) == "string" and message ~= "" then
        rootChildren[#rootChildren + 1] = ui.label({ text = message, color = "primary" })
    end
    rootChildren[#rootChildren + 1] = ui.scroll({ flexGrow = 1, gap = 18 }, sections)

    panel.render(ui.column({ flexGrow = 1, gap = 14, align = "stretch" }, rootChildren))
end

function onOpen(_context)
    open = true
    snap = noctalia.state.get(lb.SNAP_KEY) or {}
    wifiError = nil
    audioError = nil
    message = nil
    wifiTarget = nil
    wifiPassword = ""
    pendingVolume = nil
    refreshAll()
    render()
end

function onClose()
    open = false
end

noctalia.state.watch(lb.SNAP_KEY, function(value)
    if type(value) ~= "table" then
        return
    end
    snap = value
    if pendingVolume ~= nil then
        local actual = type(snap.volume) == "table" and tonumber(snap.volume.level)
        if type(actual) == "number" and math.abs(actual - pendingVolume.level) < 0.02 then
            pendingVolume = nil
        elseif os.clock() - pendingVolume.at > 3 then
            pendingVolume = nil
        end
    end
    if open then
        render()
    end
end)
