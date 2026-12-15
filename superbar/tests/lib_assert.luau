--!nocheck

eq(lb.bytes(0), "0B", "bytes(0)")
eq(lb.bytes(1023), "1023B", "bytes(1023)")
eq(lb.bytes(1024), "1.0K", "bytes(1024)")
eq(lb.bytes(10 * 1024), "10K", "bytes(10K)")
eq(lb.bytes(12 * 1024 * 1024 * 1024), "12G", "bytes(12G)")
eq(lb.bytes(nil), "--", "bytes(nil)")
eq(lb.bytes(-1), "--", "bytes(-1)")

eq(lb.rate(0), "0B", "rate(0)")
eq(lb.rate(512), "512B", "rate(512)")
eq(lb.rate(1536), "1.5K", "rate(1.5K)")
eq(lb.rate(35 * 1024), "35K", "rate(35K)")
eq(lb.rate(2.4 * 1024 * 1024), "2.4M", "rate(2.4M)")

eq(lb.duration(0), "", "duration(0)")
eq(lb.duration(45), "45m", "duration(45)")
eq(lb.duration(125), "2h 05m", "duration(125)")

eq(lb.bars(0), 0, "bars(0)")
eq(lb.bars(0.1), 1, "bars(0.1)")
eq(lb.bars(0.5), 2, "bars(0.5)")
eq(lb.bars(0.9), 3, "bars(0.9)")
eq(lb.bars(1), 3, "bars(1)")
eq(lb.bars(2), 3, "bars(>1)")

eq(lb.volumeDots(0, false), 0, "dots(0)")
eq(lb.volumeDots(0.1, false), 1, "dots(0.1)")
eq(lb.volumeDots(0.5, false), 2, "dots(0.5)")
eq(lb.volumeDots(1, false), 4, "dots(1)")
eq(lb.volumeDots(0.5, true), 0, "dots(muted)")

eq(lb.signalBars(0), 0, "signal(0)")
eq(lb.signalBars(10), 1, "signal(10)")
eq(lb.signalBars(49), 1, "signal(49)")
eq(lb.signalBars(50), 2, "signal(50)")
eq(lb.signalBars(69), 2, "signal(69)")
eq(lb.signalBars(70), 3, "signal(70)")
eq(lb.signalBars(80), 3, "signal(80)")

local v = lb.parseVolume("Volume: 0.42\n")
ok(v ~= nil, "parseVolume ok")
eq(v.level, 0.42, "volume level")
eq(v.muted, false, "volume not muted")
local vm = lb.parseVolume("Volume: 0.70 [MUTED]\n")
eq(vm.muted, true, "volume muted")
eq(lb.parseVolume("garbage"), nil, "parseVolume garbage")

local list = lb.parseWifiList("*:YlxcRouter:74:WPA2\n :CMCC:100:WPA2\n :OpenCafe:40:\n")
eq(#list, 3, "wifi count")
eq(list[1].ssid, "YlxcRouter", "wifi active first")
eq(list[1].active, true, "wifi active flag")
eq(list[1].signal, 74, "wifi active signal")
eq(list[1].security, "WPA2", "wifi active security")
eq(list[2].ssid, "CMCC", "wifi second by signal")
eq(list[3].ssid, "OpenCafe", "wifi third by signal")
eq(list[3].security, "", "wifi open network")

local dup = lb.parseWifiList(" :Dup:30:WPA2\n :Dup:80:WPA2\n")
eq(#dup, 1, "wifi dedupe count")
eq(dup[1].signal, 80, "wifi dedupe max signal")

local esc = lb.parseWifiList("*:A\\:B:55:WPA2\n")
eq(#esc, 1, "wifi escaped count")
eq(esc[1].ssid, "A:B", "wifi escaped ssid")

local ram = lb.parseMeminfo("MemTotal:       16083356 kB\nMemFree:         1175180 kB\nMemAvailable:    4319676 kB\n")
ok(ram ~= nil, "meminfo ok")
eq(ram.totalMb, 15706, "meminfo totalMb")
eq(ram.usedMb, 11488, "meminfo usedMb")
ok(math.abs(ram.usagePercent - 73.15) < 0.1, "meminfo usagePercent")

local net = lb.parseNetDev(
    "Inter-|   Receive\n"
        .. " face |bytes    packets errs drop fifo frame compressed multicast|bytes    packets errs drop fifo colls carrier compressed\n"
        .. "    lo: 2122270534 4011899 0 0 0 0 0 0 2122270534 4011899 0 0 0 0 0 0\n"
        .. "  eth0: 1000 10 0 0 0 0 0 0 2000 20 0 0 0 0 0 0\n"
)
ok(net ~= nil, "netdev ok")
eq(net.rx, 1000, "netdev rx excludes lo")
eq(net.tx, 2000, "netdev tx excludes lo")

-- CPU
local cpu1 = lb.parseProcCpu("cpu  100 0 50 800 50 0 0 0 0 0\ncpu0 50 0 25 400 25 0 0 0 0 0\n")
eq(cpu1.total, 1000, "proc cpu total")
eq(cpu1.idle, 850, "proc cpu idle (idle+iowait)")
eq(lb.parseProcCpu("garbage"), nil, "proc cpu garbage")

eq(lb.batteryStatusText({ charging = true }), "Charging", "battery charging text")
eq(lb.batteryStatusText({ full = true }), "Fully charged", "battery full text")
eq(lb.batteryStatusText({ status = "Discharging" }), "On battery", "battery discharging text")
eq(lb.batteryStatusText({ status = "Not charging" }), "Plugged in, not charging", "battery not charging text")
eq(lb.batteryStatusText({ status = "Discharging", ac = true }), "Plugged in", "battery plugged but not charging text")
eq(lb.batteryStatusText({ status = "Discharging", ac = false }), "On battery", "battery on battery text")
eq(lb.batteryColor({ plug = true }, "#fff", "#0f0", "#f00"), "#0f0", "battery plug color")
eq(lb.batteryColor({ percent = 15, plug = false }, "#fff", "#0f0", "#f00"), "#f00", "battery low color")
eq(lb.batteryColor({ percent = 60, plug = false }, "#fff", "#0f0", "#f00"), "#fff", "battery normal color")
eq(lb.batteryColor({ percent = 60, plug = false, lowPower = true }, "#fff", "#0f0", "#f00"), lb.YELLOW, "battery low power color")
eq(lb.batteryColor(nil, "#fff", "#0f0", "#f00"), "#fff", "battery nil color")
eq(lb.GREEN, "#34c759", "system green")
eq(lb.RED, "#ff3b30", "system red")
eq(lb.YELLOW, "#ffcc00", "system yellow")
eq(lb.ORANGE, "#ff9500", "system orange")

local psi = lb.parseMemPressure("some avg10=0.02 avg60=1.02 avg300=1.38 total=129779382\nfull avg10=0.01 avg60=0.80 avg300=1.21 total=118406935\n")
eq(psi, 1, "psi normal")
eq(lb.parseMemPressure("some avg10=12.50 avg60=1.00\nfull avg10=0.00 avg60=0.00\n"), 2, "psi elevated")
eq(lb.parseMemPressure("some avg10=31.00 avg60=1.00\nfull avg10=0.00 avg60=0.00\n"), 4, "psi critical")
eq(lb.parseMemPressure("garbage"), nil, "psi garbage")

eq(lb.brightnessColor(0), "#7a5a00", "brightness 0 dim yellow")
eq(lb.brightnessColor(0.25), "#bd9300", "brightness 0.25")
eq(lb.brightnessColor(0.5), "#ffcc00", "brightness 0.5 bright yellow")
eq(lb.brightnessColor(0.75), "#ffe680", "brightness 0.75")
eq(lb.brightnessColor(1), "#ffffff", "brightness 1 white")
eq(lb.brightnessColor(nil), "#ffffff", "brightness nil defaults white")
eq(lb.brightnessColor(-1), "#7a5a00", "brightness clamp low")
eq(lb.brightnessColor(2), "#ffffff", "brightness clamp high")
