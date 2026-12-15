--!nocheck

local snap = stateTable["superbar.snap"]
ok(type(snap) == "table", "service publishes a snapshot on load")

eq(snap.cpu, 12, "snapshot cpu")
eq(snap.cpuTemp, 48, "snapshot cpu temp")
eq(snap.ram.usedMb, 4096, "snapshot ram")
eq(snap.swap.totalMb, 2048, "snapshot swap")
eq(snap.net.rxBytesPerSec, 1536, "snapshot net rx")

ok(type(snap.battery) == "table", "snapshot battery")
eq(snap.battery.percent, 67, "battery percent")
eq(snap.battery.status, "Discharging", "battery status")
eq(snap.battery.charging, false, "battery not charging")
eq(snap.battery.plug, false, "battery not on external power")
eq(snap.battery.minutes, 211, "battery time left minutes")
eq(type(snap.brightness), "number", "snapshot brightness number")
ok(math.abs(snap.brightness - 413 / 552) < 0.001, "brightness ratio from sysfs")

ok(type(snap.volume) == "table", "snapshot volume")
eq(snap.volume.level, 0.42, "volume level")
eq(snap.volume.muted, false, "volume not muted")

ok(type(snap.wifi) == "table", "snapshot wifi")
eq(snap.wifi.ssid, "YlxcRouter", "wifi active ssid")
eq(snap.wifi.signal, 74, "wifi signal")

local function called(needle)
    for _, cmd in ipairs(commandCalls) do
        if cmd:find(needle, 1, true) then
            return true
        end
    end
    return false
end
ok(called("wpctl get-volume @DEFAULT_AUDIO_SINK@"), "service samples volume")
ok(called("nmcli -t -f IN-USE,SSID,SIGNAL,SECURITY dev wifi list"), "service samples wifi")

procFiles["/sys/class/power_supply/AC0/online"] = "1\n"
procFiles["/sys/class/power_supply/BAT0/status"] = "Charging\n"
setState("superbar.poke", os.time())
snap = stateTable["superbar.snap"]
eq(snap.battery.charging, true, "poke resamples charging")
eq(snap.battery.plug, true, "poke resamples plug")
eq(snap.battery.status, "Charging", "poke resamples status")

fakeStats = nil
procFiles["/proc/meminfo"] = "MemTotal: 16000 kB\nMemAvailable: 4000 kB\n"
procFiles["/proc/net/dev"] =
    "Inter-| Receive | Transmit\n"
    .. " face |bytes packets errs drop fifo frame compressed multicast|bytes packets errs drop fifo colls carrier compressed\n"
    .. " eth0: 1000 10 0 0 0 0 0 0 2000 20 0 0 0 0 0 0\n"
procFiles["/proc/stat"] = "cpu  100 0 50 850 0 0 0 0 0 0\n"
noctalia.systemStats = function()
    return nil
end
update()
procFiles["/proc/stat"] = "cpu  200 0 100 1650 0 0 0 0 0 0\n"
procFiles["/proc/net/dev"] =
    "Inter-| Receive | Transmit\n"
    .. " face |bytes packets errs drop fifo frame compressed multicast|bytes packets errs drop fifo colls carrier compressed\n"
    .. " eth0: 3000 10 0 0 0 0 0 0 5000 20 0 0 0 0 0 0\n"
update()
snap = stateTable["superbar.snap"]
eq(snap.ram.usedMb, 12, "fallback ram usedMb (12000 kB)")
ok(tonumber(snap.cpu) ~= nil, "fallback cpu is a number")
ok(type(snap.net) == "table", "fallback net exists")
ok(snap.net.rxBytesPerSec >= 0, "fallback net rx non-negative")
