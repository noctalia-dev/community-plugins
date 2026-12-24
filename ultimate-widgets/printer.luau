--!nonstrict
local K = require("./lib/kit.luau")
local have, list, jobs, job, render = K.has("lpstat"), {}, {}, nil, nil

function render()
    local rows = {}
    for _, p in ipairs(list) do
        table.insert(
            rows,
            K.tile(
                {
                    K.glyph("printer", 20, p.off and K.muted or K.accent),
                    K.col(
                        {
                            K.line(p.name, 200, 13, "on_surface", "bold"),
                            K.note(p.off and "Paused" or p.busy and "Printing" or "Ready"),
                        },
                        { gap = 0 }
                    ),
                },
                { key = p.name }
            )
        )
    end
    for _, j in ipairs(jobs) do
        table.insert(
            rows,
            K.row(
                {
                    K.glyph("file", 15, K.muted),
                    K.line(j, 220, 12),
                    K.space(),
                    K.icon("x", function()
                        K.run({ "cancel", j }, function()
                            job.now()
                        end)
                    end, { width = 24, height = 24, glyphSize = 12 }),
                },
                { key = j }
            )
        )
    end
    if #rows == 0 then
        rows = { K.empty("printer", have and "No printers set up." or "This widget needs CUPS (cups-client).") }
    end
    K.show(
        "printer",
        "Printers",
        rows,
        { gap = 6, right = { K.icon("settings", function()
            K.open("http://localhost:631")
        end) } }
    )
end
render()
job = K.every(10, function()
    if not have then
        return
    end
    K.run("LC_ALL=C lpstat -p; echo ---; LC_ALL=C lpstat -o", function(out)
        local p = string.split(out, "---\n")
        list, jobs = {}, {}
        for _, l in ipairs(K.lines(p[1] or "")) do
            local n = l:match("^printer (%S+)")
            if n then
                table.insert(
                    list,
                    { name = n, off = l:find("disabled", 1, true) ~= nil, busy = l:find("now printing", 1, true) ~= nil }
                )
            end
        end
        for _, l in ipairs(K.lines(p[2] or "")) do
            local n = l:match("^(%S+)")
            if n then
                table.insert(jobs, n)
            end
        end
        render()
    end)
end)
function update()
    K.tick()
end
