--!nonstrict
local K = require("./lib/kit.luau")
local history = {}

local function refresh()
    K.run(
        [[for d in /sys/class/power_supply/*; do [ "$(cat $d/type 2>/dev/null)" = Battery ] && [ "$(cat $d/scope 2>/dev/null)" != Device ] || continue
for k in capacity status energy_now energy_full energy_full_design charge_now charge_full charge_full_design power_now current_now voltage_now cycle_count; do [ -r $d/$k ] && echo "$k=$(cat $d/$k)"; done; break; done]],
        function(out)
            local v = {}
            for k, x in out:gmatch("([%w_]+)=([^\n]*)") do
                v[k] = tonumber(x) or x
            end
            if not v.capacity then
                return K.show(
                    "battery",
                    "Battery",
                    {
                        K.empty(
                            "plug",
                            "No battery in this computer. The Device Batteries widget shows mice, keyboards and headsets."
                        ),
                    }
                )
            end
            local volts = (v.voltage_now or 0) / 1e6
            local watts = v.power_now and v.power_now / 1e6 or (v.current_now or 0) / 1e6 * volts
            local now, full, design =
                v.energy_now or v.charge_now,
                v.energy_full or v.charge_full,
                v.energy_full_design or v.charge_full_design
            local scale = v.energy_now and 1e6 or 1e6 / math.max(volts, 0.1)
            local charging, idle = v.status == "Charging", math.abs(watts) < 0.1
            local left = not idle and now and full and (charging and full - now or now) / scale / math.abs(watts) * 3600
                or nil
            local color = charging and "tertiary" or v.capacity <= 15 and "error" or K.accent
            K.push(history, v.capacity / 100)
            K.show(charging and "battery-charging" or "battery-3", "Battery", {
                K.row(
                    {
                        K.ring(v.capacity / 100, 92, K.text(v.capacity .. "%", 20, "on_surface", "bold"), color, 9),
                        K.col({
                            K.text(v.status or "", 15, color, "bold"),
                            left and left < 172800 and K.note(K.span(left) .. (charging and " to full" or " left"), 12)
                                or nil,
                            not idle
                                    and K.note(
                                        string.format("%.1f W %s", math.abs(watts), charging and "in" or "draw"),
                                        12
                                    )
                                or nil,
                        }, { gap = 3 }),
                    },
                    { gap = 18 }
                ),
                K.graph(history, color, 36),
                K.row({
                    full and design and design > 0 and K.note("Health " .. K.round(full / design * 100) .. "%") or nil,
                    K.space(),
                    v.cycle_count and v.cycle_count ~= 0 and K.note(v.cycle_count .. " cycles") or nil,
                }),
            })
        end
    )
end

K.every(15, refresh)
function update()
    K.tick()
end
