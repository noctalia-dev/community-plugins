--!nonstrict
local K = require("./lib/kit.luau")
local render

function render(s)
    s = s or noctalia.nightlight.state()
    local kelvin = s.currentTemperature > 0 and s.currentTemperature or 6500
    K.show("moon-stars", "Night Light", {
        K.row(
            {
                K.stack(
                    64,
                    64,
                    {
                        ui.box({
                            width = 64,
                            height = 64,
                            radius = 32,
                            fill = s.active and "#ff9d4d" or "#e8f0ff",
                            opacity = 0.9,
                        }),
                        ui.glyph({ name = s.active and "moon-filled" or "sun-filled", size = 28, color = "#3a2a1a" }),
                    }
                ),
                K.col(
                    {
                        K.text(
                            s.active and "Warm light on" or s.enabled and "Waiting for the evening" or "Off",
                            15,
                            "on_surface",
                            "bold"
                        ),
                        K.note(math.floor(kelvin) .. " K now, " .. math.floor(s.nightTemperature) .. " K at night"),
                    },
                    { gap = 2 }
                ),
            },
            { gap = 14 }
        ),
        K.chips(
            { { "off", "Off" }, { "auto", "Evening" }, { "on", "Always" } },
            s.force and "on" or s.enabled and "auto" or "off",
            function(m)
                noctalia.nightlight.setForce(m == "on")
                if m ~= "on" then
                    noctalia.nightlight.setEnabled(m == "auto")
                end
            end,
            { grow = true }
        ),
    })
end

render()
noctalia.nightlight.watch(render)
