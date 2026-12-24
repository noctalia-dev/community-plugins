--!nonstrict
local K = require("./lib/kit.luau")
local list, job, render = {}, nil, nil
local have = K.has("kdeconnect-cli")

function render()
    local rows = {}
    for _, p in ipairs(list) do
        local function act(glyph, ...)
            local a = { "kdeconnect-cli", "-d", p.id, ... }
            return K.icon(glyph, function()
                K.run(a)
            end, { variant = "secondary", width = 38, height = 34 })
        end
        table.insert(
            rows,
            K.box(
                {
                    K.row({
                        K.glyph("device-mobile", 24),
                        K.line(p.name, 170, 14, "on_surface", "bold"),
                        K.space(),
                        p.charge
                                and K.row(
                                    {
                                        K.glyph(
                                            p.charging and "battery-charging" or "battery-3",
                                            18,
                                            p.charge <= 20 and "error" or "tertiary"
                                        ),
                                        K.text(p.charge .. "%", 13, "on_surface", "bold"),
                                    },
                                    { gap = 4 }
                                )
                            or nil,
                    }),
                    p.charge and K.bar(p.charge / 100, p.charge <= 20 and "error" or "tertiary") or nil,
                    K.row(
                        {
                            act("bell-ringing", "--ring"),
                            act("clipboard-text", "--send-clipboard"),
                            act("message-circle", "--ping"),
                            act("lock", "--lock"),
                        },
                        { justify = "space_between" }
                    ),
                },
                { key = p.id, gap = 9, padding = 10 }
            )
        )
    end
    if #rows == 0 then
        rows = {
            K.empty(
                "device-mobile",
                have and "No phone is connected. Open KDE Connect on your phone on the same network."
                    or "This widget needs KDE Connect on this computer and your phone."
            ),
        }
    end
    K.show("device-mobile", "Phone", rows, { gap = 6 })
end
render()
job = K.every(15, function()
    if not have then
        return
    end
    K.run(
        [[kdeconnect-cli -a --id-name-only 2>/dev/null | while read -r id name; do
p="/modules/kdeconnect/devices/$id/battery"; i=org.kde.kdeconnect.device.battery
printf '%s\t%s\t%s\t%s\n' "$id" "$name" "$(busctl --user get-property org.kde.kdeconnect "$p" $i charge 2>/dev/null)" "$(busctl --user get-property org.kde.kdeconnect "$p" $i isCharging 2>/dev/null)"; done]],
        function(out)
            list = {}
            for _, l in ipairs(K.lines(out)) do
                local f = string.split(l, "\t")
                local c = tonumber((f[3] or ""):match("%-?%d+"))
                table.insert(
                    list,
                    {
                        id = f[1],
                        name = f[2] or "Phone",
                        charge = c and c >= 0 and c or nil,
                        charging = (f[4] or ""):find("true", 1, true) ~= nil,
                    }
                )
            end
            render()
        end
    )
end)
function update()
    K.tick()
end
