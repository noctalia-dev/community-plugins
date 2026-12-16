--!nocheck

local snapshot = {
    t = os.time(),
    cpu = 15,
    cpuTemp = 48,
    ram = { usagePercent = 25, usedMb = 4096, totalMb = 16384 },
    net = { rxBytesPerSec = 1536, txBytesPerSec = 20480 },
    battery = {
        percent = 67,
        status = "Discharging",
        charging = false,
        plug = false,
        minutes = 60,
    },
    volume = { level = 0.42, muted = false },
    wifi = { ssid = "YlxcRouter", signal = 74 },
    gpu = { usagePercent = 35, tempC = 45 },
    brightness = 0.75,
}
setState("superbar.snap", snapshot)

update()

ok(widgets.tree ~= nil, "bar renders a tree")
local image = findNode(widgets.tree, function(n)
    return n.type == "image"
end)
ok(image ~= nil, "bar renders an image")
local path = image.props.path
ok(type(path) == "string" and path:sub(1, 6) == "/data/", "icon path under plugin data dir")
local svg = fs[path]
ok(type(svg) == "string", "icon svg written to disk")
contains(svg, "<svg ", "svg root")
contains(svg, 'viewBox="0 0 44.167 20.000"', "svg viewBox with two bars on each side")
contains(svg, 'stroke="#123456"', "ring uses theme on_surface color on battery")
contains(svg, 'stroke-linejoin="round"', "percentage digits drawn on battery")
contains(svg, 'A 8.700 8.700', "ring radius 8.7")
contains(svg, 'A 6.000 6.000', "wifi outer arc radius 6")
contains(svg, '<rect x="0.000" y="2.917"', "gpu outer bar present")
contains(svg, '<rect x="5.417" y="2.917"', "disk inner bar present")
contains(svg, '<rect x="35.417"', "cpu bar right of icon")
contains(svg, '<rect x="40.833"', "memory bar right of icon")
contains(svg, '<g transform="translate(12.083 0)">', "icon shifted right by left bars")
contains(svg, 'fill="#ffe680"', "volume dots colored by 75% screen brightness")
eq(image.props.height, 20, "icon height from settings")
eq(image.props.width, 44, "icon width keeps aspect at height 20")

ok(type(widgets.tooltip) == "table", "tooltip rows")
local function tooltipValue(key)
    for _, row in ipairs(widgets.tooltip) do
        if row.key == key then
            return row.value
        end
    end
    return nil
end
eq(tooltipValue("tt_cpu"), "15% · 48°C", "tooltip cpu")
eq(tooltipValue("tt_mem"), "4.0G / 16G (25%)", "tooltip memory")
eq(tooltipValue("tt_net"), "↓ 1.5K/s ↑ 20K/s", "tooltip network")
eq(tooltipValue("tt_volume"), "42%", "tooltip volume")
contains(tooltipValue("tt_wifi"), "YlxcRouter", "tooltip wifi")
contains(tooltipValue("tt_battery"), "67%", "tooltip battery")
contains(tooltipValue("tt_battery"), "On battery", "tooltip battery status")

cfgTable.show_cpu_bars = false
update()
local image2 = findNode(widgets.tree, function(n)
    return n.type == "image"
end)
eq(image2.props.width, 39, "icon width without CPU bar")
cfgTable.show_cpu_bars = true

local charging = {
    t = os.time(),
    battery = { percent = 80, status = "Charging", charging = true, plug = true },
    volume = { level = 1, muted = false },
    wifi = { ssid = "YlxcRouter", signal = 80 },
    cpu = 100,
    ram = { usagePercent = 95, usedMb = 15000, totalMb = 16384 },
    net = { rxBytesPerSec = 0, txBytesPerSec = 0 },
}
setState("superbar.snap", charging)
local image3 = findNode(widgets.tree, function(n)
    return n.type == "image"
end)
local svg3 = fs[image3.props.path]
contains(svg3, 'stroke="#34c759"', "charging ring green")
contains(svg3, 'fill="#ff3b30"', "memory bar red above 90%")

local plugged = {
    t = os.time(),
    battery = { percent = 80, status = "Not charging", charging = false, plug = true },
    volume = { level = 0.75, muted = false },
    wifi = { ssid = "YlxcRouter", signal = 60 },
}
setState("superbar.snap", plugged)
local imagePlug = findNode(widgets.tree, function(n)
    return n.type == "image"
end)
local svgPlug = fs[imagePlug.props.path]
contains(svgPlug, '<rect x="7.7" y="1.700" width="4.6" height="2.9" rx="1.1"', "plug body drawn when plugged not charging")
ok(countOf(svgPlug, 'stroke-linejoin="round"') == 0, "no percentage digits when plugged")

local low = {
    t = os.time(),
    battery = { percent = 15, status = "Discharging", charging = false, plug = false },
    volume = { level = 0.42, muted = true },
    wifi = { ssid = "YlxcRouter", signal = 30 },
}
setState("superbar.snap", low)
local image4 = findNode(widgets.tree, function(n)
    return n.type == "image"
end)
local svg4 = fs[image4.props.path]
contains(svg4, 'stroke="#ff3b30"', "low battery uses system red")
contains(svg4, 'stroke-linejoin="round"', "15 digits drawn")

setState("superbar.snap", {
    t = os.time(),
    cpu = 10,
    ram = { usagePercent = 25, usedMb = 4096, totalMb = 16384 },
    gpu = { usagePercent = 35, tempC = 45 },
    brightness = 0.1,
    volume = { level = 0.5, muted = false },
    wifi = { ssid = "YlxcRouter", signal = 74 },
})
local imageDim = findNode(widgets.tree, function(n)
    return n.type == "image"
end)
local svgDim = fs[imageDim.props.path]
contains(svgDim, 'fill="#957100"', "volume dots dark yellow at 10% brightness")
ok(countOf(svgDim, 'r="1.1"') >= 4, "volume dots still drawn")

fakeDiskUsage = 95
setState("superbar.snap", {
    t = os.time(),
    cpu = 10,
    ram = { usagePercent = 10, usedMb = 1024, totalMb = 16384 },
    gpu = { usagePercent = 92, tempC = 70 },
    volume = { level = 0.5, muted = false },
    wifi = { ssid = "YlxcRouter", signal = 50 },
})
local imageLeft = findNode(widgets.tree, function(n)
    return n.type == "image"
end)
local svgLeft = fs[imageLeft.props.path]
contains(svgLeft, 'fill="#ff3b30"', "gpu/disk bars turn red under load")
eq(tooltipValue("tt_disk"), "95%", "tooltip disk updated")
eq(tooltipValue("tt_gpu"), "92% · 70°C", "tooltip gpu updated")
fakeDiskUsage = 42

cfgTable.show_gpu_bars = false
cfgTable.show_disk_bars = false
update()
local imageNoLeft = findNode(widgets.tree, function(n)
    return n.type == "image"
end)
eq(imageNoLeft.props.width, 32, "width without left bars")
cfgTable.show_gpu_bars = true
cfgTable.show_disk_bars = true

cfgTable.show_brightness = false
setState("superbar.snap", snapshot)
update()
local imageNoBright = findNode(widgets.tree, function(n)
    return n.type == "image"
end)
local svgNoBright = fs[imageNoBright.props.path]
ok(svgNoBright:find('fill="#ffe680"', 1, true) == nil, "no brightness tint when brightness display is off")
eq(countOf(svgNoBright, 'r="1.1" fill="#123456"'), 4, "volume dots use the text colour when brightness display is off")
cfgTable.show_brightness = true

stateTable["superbar.poke"] = nil
onRightClick()
ok(stateTable["superbar.poke"] ~= nil, "right click pokes service")

local before = 0
for key in pairs(fs) do
    if key:find("/data/icons/", 1, true) then
        before += 1
    end
end
setState("superbar.snap", low)
update()
local after = 0
for key in pairs(fs) do
    if key:find("/data/icons/", 1, true) then
        after += 1
    end
end
eq(after, before, "identical icon reused by content hash")
