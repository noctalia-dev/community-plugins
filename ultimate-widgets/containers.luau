--!nonstrict
local K = require("./lib/kit.luau")
local tool = K.has("docker") and "docker" or K.has("podman") and "podman" or nil
local list, err, busy, job, render = {}, nil, {}, nil, nil

function render()
    local rows, up = {}, 0
    for i, c in ipairs(list) do
        if c.up then
            up += 1
        end
        if i <= 8 then
            table.insert(
                rows,
                K.tile(
                    {
                        ui.box({ width = 9, height = 9, radius = 5, fill = c.up and "tertiary" or K.muted }),
                        K.col(
                            {
                                K.line(c.name, 175, 13, "on_surface", "bold"),
                                K.line(busy[c.id] and "Working..." or c.status, 175, 10, K.muted),
                            },
                            { gap = 0 }
                        ),
                        K.space(),
                        c.up and K.icon("refresh", function()
                            busy[c.id] = true
                            render()
                            K.run({ tool, "restart", c.id }, function()
                                busy[c.id] = nil
                                job.now()
                            end, 60000)
                        end) or nil,
                        K.icon(c.up and "player-stop" or "player-play", function()
                            busy[c.id] = true
                            render()
                            K.run({ tool, c.up and "stop" or "start", c.id }, function(_, ok, r)
                                busy[c.id] = nil
                                if not ok then
                                    noctalia.notifyError(c.name, K.trim(r.stderr))
                                end
                                job.now()
                            end, 60000)
                        end),
                    },
                    { key = c.id }
                )
            )
        end
    end
    if #rows == 0 then
        rows =
            { K.empty("brand-docker", not tool and "This widget needs Docker or Podman." or err or "No containers.") }
    end
    K.show("brand-docker", "Containers", rows, { gap = 5, right = { up > 0 and K.badge(up .. " running") or nil } })
end
render()
job = K.every(8, function()
    if not tool then
        return
    end
    K.run({ tool, "ps", "-a", "--format", "{{.ID}}\t{{.Names}}\t{{.Status}}" }, function(out, ok, r)
        list, err = {}, not ok and K.trim(r.stderr:sub(1, 200)) or nil
        for _, l in ipairs(K.lines(out)) do
            local f = string.split(l, "\t")
            if f[3] then
                table.insert(list, { id = f[1], name = f[2], status = f[3], up = f[3]:sub(1, 2) == "Up" })
            end
        end
        table.sort(list, function(a, b)
            if a.up ~= b.up then
                return a.up
            end
            return a.name < b.name
        end)
        render()
    end)
end)
function update()
    K.tick()
end
