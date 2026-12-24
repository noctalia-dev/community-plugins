--!nonstrict
local K = require("./lib/kit.luau")
local list, busy, job, render = {}, {}, nil, nil

function render()
    local rows, live = {}, false
    for _, v in ipairs(list) do
        live = live or v.on
        table.insert(
            rows,
            K.tile(
                {
                    K.glyph(v.on and "shield-lock" or "shield", 18, v.on and "tertiary" or K.muted),
                    K.col(
                        {
                            K.line(v.name, 170, 13, "on_surface", "bold"),
                            K.note(busy[v.id] and "Working..." or v.on and "Connected" or v.kind),
                        },
                        { gap = 0 }
                    ),
                    K.space(),
                    K.toggle(v.on, function(x)
                        busy[v.id] = true
                        render()
                        local done = function(_, ok, r)
                            busy[v.id] = nil
                            if not ok then
                                noctalia.notifyError("VPN", K.trim(r.stderr or ""))
                            end
                            job.now()
                        end
                        if v.kind == "Tailscale" then
                            K.run({ "tailscale", x and "up" or "down" }, done, 30000)
                        else
                            K.run({ "nmcli", "connection", x and "up" or "down", "uuid", v.id }, done, 40000)
                        end
                    end, { enabled = not busy[v.id] }),
                },
                { key = v.id }
            )
        )
    end
    if #rows == 0 then
        rows = { K.empty("shield-off", "No VPN set up. Add one in NetworkManager, or install Tailscale.") }
    end
    K.show(live and "shield-lock" or "shield", "VPN", rows, { gap = 6 })
end

job = K.every(8, function()
    K.run(
        "nmcli -t -f TYPE,ACTIVE,UUID,NAME connection show; command -v tailscale >/dev/null && { tailscale status >/dev/null 2>&1 && echo tailscale:yes:tailscale:Tailscale || echo tailscale:no:tailscale:Tailscale; }",
        function(out)
            list = {}
            for _, l in ipairs(K.lines(out)) do
                local kind, active, id, name = l:match("^([^:]+):(%a+):([^:]+):(.*)$")
                if kind == "vpn" or kind == "wireguard" or kind == "tailscale" then
                    table.insert(
                        list,
                        {
                            kind = kind == "vpn" and "VPN" or kind == "wireguard" and "WireGuard" or "Tailscale",
                            on = active == "yes",
                            id = id,
                            name = (name:gsub("\\(.)", "%1")),
                        }
                    )
                end
            end
            render()
        end
    )
end)
render()
function update()
    K.tick()
end
