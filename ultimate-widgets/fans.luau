--!nonstrict
local K = require("./lib/kit.luau")
local read = require("./lib/hwmon.luau")
local fans, angle, top = {}, 0, {}

local function render()
    local cells = {}
    for i, f in ipairs(fans) do
        top[f.name] = math.max(top[f.name] or 1500, f.value)
        cells[i] = K.box(
            {
                K.ring(
                    f.value / top[f.name],
                    66,
                    K.glyph(
                        "propeller",
                        28,
                        f.value > 0 and K.accent or K.muted,
                        { rotation = angle * (f.value / 1200) }
                    ),
                    nil,
                    5
                ),
                K.text(f.value .. " rpm", 13, "on_surface", "bold"),
                K.line(f.name, 120, 10, K.muted),
            },
            { key = f.name, width = 146, align = "center" }
        )
    end
    K.show(
        "propeller",
        "Fans",
        {
            #cells > 0 and K.grid(cells, 2, 8)
                or K.empty(
                    "propeller-off",
                    "No fan sensors found. Many laptops and boards need a kernel module such as nct6775 for this."
                ),
        }
    )
end

render()
K.every(3, function()
    read("fan", function(l)
        fans = l
        render()
    end)
end)
K.every(0.1, function()
    if #fans > 0 then
        angle += 24
        render()
    end
end)
function update()
    K.tick()
end
