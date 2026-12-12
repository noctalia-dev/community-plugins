--!nonstrict

local runtimeDir = noctalia.getenv("XDG_RUNTIME_DIR") or "/tmp"
local cachePath = runtimeDir .. "/oppo_pods_state.json"
local stateHome = noctalia.getenv("NOCTALIA_STATE_HOME")
    or ((noctalia.getenv("XDG_STATE_HOME") or noctalia.expandPath("~/.local/state")) .. "/noctalia")
local iconDirectory = stateHome .. "/plugins/materialized/community/oppo-pods/icons/"
local hasPodIcons = noctalia.fileExists(iconDirectory .. "earbud-left.svg")
local modes = {
    { key = "anc", icon = "shield-check", label = noctalia.tr("ui.noise_canceling") },
    { key = "transparency", icon = "ear", label = noctalia.tr("ui.transparency") },
    { key = "off", icon = "volume-off", label = noctalia.tr("ui.noise_off") },
}
local oppoPlugin = "osp54/oppo-pods"
local snapshot
local nextRead = 0
local checkedDevice
local bluetoothConnected
local checking = false

local bluetoothCache = noctalia.state.get("vinylBluetoothHeadset") or {}
local bluetoothDevice = bluetoothCache.device
local nextDiscovery = bluetoothCache.nextDiscovery or 0
local discovering = false
local macPattern = "%x%x:%x%x:%x%x:%x%x:%x%x:%x%x"

local function bluetoothCommand(args, callback)
    local command = { "/usr/bin/env", "LC_ALL=C", "bluetoothctl", "--timeout", "2" }
    for _, arg in ipairs(args) do table.insert(command, arg) end
    return noctalia.runAsync(command, callback)
end

local function discoverBluetooth(now)
    if discovering or now < nextDiscovery then return bluetoothDevice end
    discovering = true
    local function finish(device)
        bluetoothDevice = device
        nextDiscovery = noctalia.nowMs() + (device and 4000 or 20000)
        discovering = false
        noctalia.state.set("vinylBluetoothHeadset", { device = device, nextDiscovery = nextDiscovery })
    end
    local accepted = bluetoothCommand({ "devices", "Connected" }, function(result)
        local addresses = {}
        if result and result.exitCode == 0 then
            for address in (result.stdout or ""):gmatch("Device (" .. macPattern .. ")") do
                table.insert(addresses, address)
            end
        end
        -- Keep the displayed headset stable when several audio devices are connected.
        table.sort(addresses, function(a, b)
            local previous = bluetoothDevice and bluetoothDevice.address
            if a == previous or b == previous then return a == previous and b ~= previous end
            return a < b
        end)
        local function inspect(index)
            local address = addresses[index]
            if not address then finish(nil) return end
            local started = bluetoothCommand({ "info", address }, function(info)
                local text = info and info.exitCode == 0 and info.stdout or ""
                local icon = text:match("Icon:%s*([^%s]+)")
                local handsfree = text:find("0000111e-", 1, true) or text:find("00001108-", 1, true)
                local inputDevice = (icon and icon:match("^input%-"))
                    or text:find("00001124-", 1, true) or text:find("00001812-", 1, true)
                local headset = icon == "audio-headphones" or icon == "audio-headset"
                    or ((not icon or icon == "audio-card") and handsfree)
                if text:match("Connected:%s*yes") and headset and not inputDevice then
                    local percentage = text:match("Battery Percentage:[^\r\n]*%((%d+)%)")
                        or text:match("Battery Percentage:%s*(0[xX]%x+)")
                        or text:match("Battery Percentage:%s*(%d+)")
                    local name = text:match("Alias:[ \t]*([^\r\n]+)") or text:match("Name:[ \t]*([^\r\n]+)")
                    finish({ address = address, name = name or noctalia.tr("ui.bluetooth_headphones"), battery = tonumber(percentage) })
                else
                    inspect(index + 1)
                end
            end)
            if not started then finish(nil) end
        end
        inspect(1)
    end)
    if not accepted then finish(nil) end
    return bluetoothDevice
end

local function checkBluetooth(address)
    if checkedDevice ~= address then
        checkedDevice, bluetoothConnected = address, nil
    end
    if checking or type(address) ~= "string"
        or not address:match("^" .. macPattern .. "$") then return end

    checking = true
    local accepted = bluetoothCommand({ "info", address }, function(result)
        checking = false
        if checkedDevice ~= address then return end
        local status = result and result.exitCode == 0 and (result.stdout or ""):match("Connected:%s*(%a+)")
        if status == "yes" then
            bluetoothConnected = true
        elseif status == "no" then
            bluetoothConnected = false
        end
    end)
    if not accepted then checking = false end
end

local function read(now)
    if now >= nextRead then
        nextRead = now + 4000
        local enabled = false
        for _, id in ipairs(noctalia.getSetting("plugins.enabled") or {}) do
            if id == oppoPlugin then enabled = true break end
        end
        snapshot = nil
        local raw = enabled and noctalia.readFile(cachePath)
        if raw then
            local ok, value = pcall(noctalia.json.decode, raw)
            if ok and type(value) == "table" then snapshot = value end
        end
        checkBluetooth(snapshot and snapshot.connected and snapshot.mac or nil)
    end
    local stamp = snapshot and tonumber(snapshot.timestamp)
    if not stamp or now - stamp * 1000 > 12000 or not snapshot.connected or bluetoothConnected == false then
        return nil
    end
    return snapshot
end

local function choose(mode)
    return function()
        local device = read(noctalia.nowMs())
        if not device or device.has_anc == false or device.noise_mode == mode then return end
        local accepted = noctalia.runAsync({
            "/usr/bin/noctalia", "msg", "plugin", oppoPlugin .. ":service", "all", "set-noise", mode,
        }, function(result)
            if not result or result.exitCode ~= 0 then
                noctalia.notifyError(noctalia.tr("ui.headphones"), noctalia.tr("ui.noise_failed"))
            end
        end)
        if not accepted then noctalia.notifyError(noctalia.tr("ui.headphones"), noctalia.tr("ui.noise_launch_failed")) end
    end
end

local function battery(icon, name, level, charging, closed)
    local large = icon == "battery"
    level = tonumber(level)
    local known = level and level >= 0 and level <= 100
    local color = closed and "on_surface_variant/0.58" or (known and level <= 20 and "error" or "on_surface")
    local details = closed and name .. noctalia.tr("ui.case_closed") or name
    if charging then details = details .. noctalia.tr("ui.charging") end
    local symbol = icon ~= "battery" and hasPodIcons and ui.image({
        path = iconDirectory .. icon .. (noctalia.isDarkMode() and ".svg" or "-light.svg"),
        width = 12, height = 12, fit = "contain", opacity = (closed or not known) and 0.45 or 0.9,
    }) or ui.glyph({
        name = icon == "battery" and "battery" or (icon == "case" and "device-airpods-case" or "device-airpods"),
        size = large and 15 or 12, color = "on_surface_variant",
    })
    return ui.row({
        gap = 4, height = large and 25 or 20, paddingH = large and 8 or 5, align = "center", radius = 7,
        fill = "surface_container_high/0.76", tooltip = details,
    }, {
        symbol,
        ui.label({ text = known and tostring(math.floor(level)) .. "%" or "—", color = color, fontSize = large and 12 or 10, fontWeight = "bold" }),
    })
end

local function draw(now)
    local device = read(now)
    if not device then
        local bluetooth = discoverBluetooth(now)
        local labels = { ui.label({
            text = bluetooth and bluetooth.name or (discovering and nextDiscovery == 0 and noctalia.tr("ui.bluetooth_checking") or noctalia.tr("ui.headphones_disconnected")),
            fontSize = bluetooth and 13 or 12, fontWeight = "bold", maxLines = 1, textAlign = "left",
        }) }
        if bluetooth then
            labels[2] = ui.label({
                text = noctalia.tr("ui.bluetooth_connected"), fontSize = 10, color = "on_surface_variant", textAlign = "left",
            })
        end
        local entries = {
            ui.glyph({ name = "headphones", size = 22, color = bluetooth and "primary" or "on_surface_variant" }),
            ui.column({ flexGrow = 1, gap = 0, align = "start", justify = "center" }, labels),
        }
        if bluetooth then entries[3] = battery("battery", noctalia.tr("ui.headphones_battery"), bluetooth.battery) end
        return ui.column({
            key = "earbuds", height = 74, padding = 8, justify = "center", radius = 15,
            fill = "surface_container/0.96", border = "outline_variant/0.82", borderWidth = 1,
        }, {
            ui.row({ height = 38, gap = 8, paddingH = 3, align = "center" }, entries),
        })
    end

    local status = device
    local name = status.model_name or status.device_name or noctalia.tr("ui.headphones")
    local buttons = {}
    for _, mode in ipairs(modes) do
        local selected = status.noise_mode == mode.key
        buttons[#buttons + 1] = ui.button({
            key = mode.key, text = mode.label, glyph = mode.icon, fontSize = 11, glyphSize = 14,
            height = 25, flexGrow = 1, variant = selected and "primary" or "ghost", selected = selected,
            enabled = device ~= nil and status.has_anc ~= false, onClick = choose(mode.key),
        })
    end

    return ui.column({
        key = "earbuds", height = 74, padding = 8, gap = 5, justify = "center", radius = 15,
        fill = "surface_container/0.96", border = "outline_variant/0.82", borderWidth = 1,
    }, {
        ui.row({ height = 20, gap = 4, align = "center" }, {
            ui.glyph({ name = "headphones", size = 15, color = device and "primary" or "on_surface_variant" }),
            ui.label({ text = name, fontSize = 12, fontWeight = "bold", maxLines = 1, flexGrow = 1 }),
            battery("earbud-left", noctalia.tr("ui.left_earbud"), status.battery_left, status.charging_left),
            battery("case", noctalia.tr("ui.case"), status.battery_case, status.charging_case, status.case_offline),
            battery("earbud-right", noctalia.tr("ui.right_earbud"), status.battery_right, status.charging_right),
        }),
        ui.row({ height = 25, gap = 3, align = "center" }, buttons),
    })
end

return { draw = draw }
