--!nonstrict
local K = require("./lib/kit.luau")
local watch, list, job, render = K.cfg("units", {}), {}, nil, nil
local names = {}
for _, u in ipairs(watch) do
    -- "user:name" watches one of your own services instead of a system one.
    local own, n = u:match("^(user:)(.+)$")
    n = n or u
    if n:match("^[%w@%.:_%-\\]+$") and n:sub(1, 1) ~= "-" then
        table.insert(names, { user = own ~= nil, name = n:find("%.%a+$") and n or n .. ".service" })
    end
end

function render()
    local rows, failed = {}, 0
    for i, s in ipairs(list) do
        local bad, ok = s.state == "failed", s.state == "active"
        if bad then
            failed += 1
        end
        if i <= 10 then
            table.insert(
                rows,
                K.tile(
                    {
                        ui.box({
                            width = 9,
                            height = 9,
                            radius = 5,
                            fill = bad and "error" or ok and "tertiary" or K.muted,
                        }),
                        K.col(
                            {
                                K.line((s.name:gsub("%.service$", "")), 170, 13, "on_surface", "bold"),
                                K.note(s.state .. (s.user and ", yours" or ""), 10),
                            },
                            { gap = 0 }
                        ),
                        K.space(),
                        K.icon("file-text", function()
                            noctalia.runInTerminal(
                                "journalctl " .. (s.user and "--user " or "") .. "-eu '" .. s.name .. "'"
                            )
                        end),
                        K.icon("refresh", function()
                            K.run(
                                { "systemctl", s.user and "--user" or "--system", "restart", s.name },
                                function(_, done, r)
                                    if not done then
                                        noctalia.notifyError(s.name, K.trim(r.stderr))
                                    end
                                    job.now()
                                end,
                                60000
                            )
                        end),
                    },
                    { key = s.name .. tostring(s.user), fill = bad and "error/0.12" or K.soft }
                )
            )
        end
    end
    if #rows == 0 then
        rows =
            { K.empty("circle-check", "All services are fine. Add units to always watch in this widget's settings.") }
    end
    K.show(
        "server-cog",
        "Services",
        rows,
        { gap = 5, right = { failed > 0 and K.badge(failed .. " failed", "error") or nil } }
    )
end

job = K.every(15, function()
    local cmd = {
        "systemctl list-units --failed --plain --no-legend | cut -d' ' -f1 | sed 's/^/s failed /'",
        "systemctl --user list-units --failed --plain --no-legend 2>/dev/null | cut -d' ' -f1 | sed 's/^/u failed /'",
    }
    for _, n in ipairs(names) do
        table.insert(
            cmd,
            "echo "
                .. (n.user and "u" or "s")
                .. " $(systemctl "
                .. (n.user and "--user " or "")
                .. "is-active '"
                .. n.name
                .. "' 2>/dev/null) '"
                .. n.name
                .. "'"
        )
    end
    K.run(table.concat(cmd, "; "), function(out)
        list = {}
        local seen = {}
        for _, l in ipairs(K.lines(out)) do
            local f = string.split(l, " ")
            if f[3] and f[3] ~= "" and not seen[f[1] .. f[3]] then
                seen[f[1] .. f[3]] = true
                table.insert(list, { user = f[1] == "u", state = f[2], name = f[3] })
            end
        end
        render()
    end)
end)
render()
function update()
    K.tick()
end
