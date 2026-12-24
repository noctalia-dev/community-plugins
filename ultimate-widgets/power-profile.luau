--!nonstrict
local K = require("./lib/kit.luau")
local LOOK = {
    ["power-saver"] = { "Saver", "leaf", "tertiary" },
    balanced = { "Balanced", "scale", "secondary" },
    performance = { "Performance", "rocket", "error" },
}
local current, have, job, render = nil, {}, nil, nil

function render()
    local cells = {}
    for _, id in ipairs({ "power-saver", "balanced", "performance" }) do
        if have[id] then
            local l, on = LOOK[id], id == current
            table.insert(
                cells,
                K.box(
                    {
                        K.glyph(l[2], 26, on and l[3] or K.muted),
                        K.text(l[1], 12, "on_surface", on and "bold" or "normal"),
                    },
                    {
                        key = id,
                        align = "center",
                        flexGrow = 1,
                        paddingV = 12,
                        gap = 6,
                        fill = on and K.alpha(l[3], 0.16) or K.soft,
                        onClick = function()
                            current = id
                            K.msg("power-set", id)
                            job.soon(1)
                            render()
                        end,
                    }
                )
            )
        end
    end
    K.show(
        "bolt",
        "Power Profile",
        {
            #cells > 0 and K.row(cells, { align = "stretch" })
                or K.empty("bolt-off", "This widget needs power-profiles-daemon or tuned-ppd."),
        }
    )
end

job = K.every(5, function()
    local prop =
        "busctl get-property org.freedesktop.UPower.PowerProfiles /org/freedesktop/UPower/PowerProfiles org.freedesktop.UPower.PowerProfiles "
    K.run(prop .. "ActiveProfile; " .. prop .. "Profiles", function(out)
        current = out:match('^s "([^"]+)"')
        for id in pairs(LOOK) do
            have[id] = current ~= nil and out:find('"' .. id .. '"', 1, true) ~= nil
        end
        render()
    end)
end)
function update()
    K.tick()
end
