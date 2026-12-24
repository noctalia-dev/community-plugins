--!nonstrict
local K = require("./lib/kit.luau")
local hosts, data, render = K.cfg("hosts", {}), {}, nil

function render()
    local rows = {}
    for _, h in ipairs(hosts) do
        local d = data[h] or { log = {} }
        local down = d.done and not d.ms
        local color = down and "error" or (d.ms or 0) > 150 and "secondary" or "tertiary"
        local peak = 20
        for _, v in ipairs(d.log) do
            peak = math.max(peak, v)
        end
        local bars = {}
        for i = 1, 20 do
            local v = d.log[#d.log - 20 + i]
            bars[i] = ui.box({
                key = "b" .. i,
                width = 4,
                height = not v and 3 or v < 0 and 24 or math.max(3, v / peak * 24),
                radius = 2,
                fill = not v and "on_surface/0.1" or v < 0 and "error" or v > 150 and "secondary" or "tertiary",
            })
        end
        table.insert(
            rows,
            K.tile(
                {
                    ui.box({ width = 9, height = 9, radius = 5, fill = d.done and color or K.muted }),
                    K.line(h, 96, 12, "on_surface", "bold"),
                    K.space(),
                    ui.row({ gap = 2, height = 24, align = "end" }, bars),
                    K.cell(
                        down and "down" or d.ms and K.round(d.ms) .. " ms" or "...",
                        48,
                        "end",
                        12,
                        d.done and color or K.muted,
                        "bold"
                    ),
                },
                { key = h }
            )
        )
    end
    if #rows == 0 then
        rows = { K.empty("access-point", "Add hosts in this widget's settings.") }
    end
    K.show("access-point", "Ping", rows, { gap = 5 })
end
render()
K.every(K.cfg("seconds", 10), function()
    for _, h in ipairs(hosts) do
        if h:match("^[%w][%w%.:%-]*$") then
            K.run({ "ping", "-n", "-c", "1", "-W", "2", h }, function(out)
                local ms = tonumber(out:match("time=([%d.]+)"))
                local was = data[h] or { log = {} }
                if was.done and was.ms and not ms and K.cfg("notify", false) then
                    noctalia.notify(h .. " is not answering")
                end
                was.done, was.ms = true, ms
                K.push(was.log, ms or -1, 20)
                data[h] = was
                render()
            end, 4000)
        end
    end
end)
function update()
    K.tick()
end
