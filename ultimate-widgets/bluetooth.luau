--!nonstrict
local K = require("./lib/kit.luau")
local list, on, busy = {}, true, {}
local job, render

function render()
    local rows = {}
    for i, d in ipairs(list) do
        if i > 7 then
            break
        end
        table.insert(
            rows,
            K.tile(
                {
                    K.glyph(
                        d.connected and "bluetooth-connected" or "bluetooth",
                        18,
                        d.connected and K.accent or K.muted
                    ),
                    K.line(d.name, 160, 13, "on_surface", d.connected and "bold" or "normal"),
                    K.space(),
                    busy[d.mac] and K.note("Working...") or d.connected and K.badge("connected") or nil,
                },
                {
                    key = d.mac,
                    fill = d.connected and K.alpha(K.accent, 0.14) or K.soft,
                    onClick = function()
                        busy[d.mac] = true
                        render()
                        K.run({ "bluetoothctl", d.connected and "disconnect" or "connect", d.mac }, function(_, ok)
                            busy[d.mac] = nil
                            if not ok then
                                noctalia.notifyError(
                                    "Bluetooth",
                                    "Could not " .. (d.connected and "disconnect " or "connect to ") .. d.name
                                )
                            end
                            job.now()
                        end, 25000)
                    end,
                }
            )
        )
    end
    if not on then
        rows = { K.empty("bluetooth-off", "Bluetooth is off.") }
    elseif #rows == 0 then
        rows = {
            K.empty("bluetooth", "No paired devices.", "Pair a device", function()
                K.msg("panel-open", "control-center", "bluetooth")
            end),
        }
    end
    K.show(
        "bluetooth",
        "Bluetooth",
        rows,
        {
            gap = 5,
            right = {
                K.toggle(on, function(v)
                    on = v
                    K.msg(on and "bluetooth-enable" or "bluetooth-disable")
                    job.soon(2)
                    render()
                end),
            },
        }
    )
end

job = K.every(6, function()
    K.run(
        "noctalia msg bluetooth-status; echo ---; bluetoothctl devices Connected; echo ---; bluetoothctl devices Paired",
        function(out)
            local p = string.split(out, "---\n")
            if #p < 3 then
                return
            end
            on = p[1]:find("on", 1, true) ~= nil
            local up = {}
            for _, l in ipairs(K.lines(p[2])) do
                local m = l:match("^Device (%S+)")
                if m then
                    up[m] = true
                end
            end
            list = {}
            for _, l in ipairs(K.lines(p[3])) do
                local m, n = l:match("^Device (%S+) (.+)$")
                if m then
                    table.insert(list, { mac = m, name = n, connected = up[m] or false })
                end
            end
            table.sort(list, function(a, b)
                if a.connected ~= b.connected then
                    return a.connected
                end
                return a.name < b.name
            end)
            render()
        end
    )
end)
render()
function update()
    K.tick()
end
