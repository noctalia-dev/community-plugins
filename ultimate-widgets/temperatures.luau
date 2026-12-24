--!nonstrict
local K = require("./lib/kit.luau")
local read = require("./lib/hwmon.luau")
local fahrenheit, max = K.cfg("unit", "c") == "f", K.cfg("count", 8)

local function refresh()
    read("temp", function(list)
        table.sort(list, function(a, b)
            return a.value > b.value
        end)
        local rows = {}
        for i, s in ipairs(list) do
            if i > max then
                break
            end
            local c = s.value / 1000
            local color = c >= 85 and "error" or c >= 70 and "tertiary" or K.accent
            table.insert(
                rows,
                K.row(
                    {
                        K.cell(s.name, 118, "start", 12),
                        K.bar(c / 100, color, { width = 120 }),
                        K.space(),
                        K.text(K.round(fahrenheit and c * 1.8 + 32 or c) .. "°", 13, color, "bold"),
                    },
                    { key = s.name }
                )
            )
        end
        if #rows == 0 then
            rows = { K.empty("temperature", "No temperature sensors found.") }
        end
        K.show("temperature", "Temperatures", rows, { gap = 8 })
    end)
end

K.every(4, refresh)
function update()
    K.tick()
end
