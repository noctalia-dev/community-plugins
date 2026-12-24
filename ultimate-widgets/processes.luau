--!nonstrict
local K = require("./lib/kit.luau")
local sort, list, armed, cores = K.cfg("sort", "cpu"), {}, nil, 1
local max = K.cfg("count", 8)
local render, job

function render()
    local rows = {}
    for i, p in ipairs(list) do
        local value = sort == "cpu" and p.cpu or p.mem
        local hot = value > 50
        table.insert(
            rows,
            K.row({
                K.line(p.name, 124, 12, "on_surface", "medium"),
                K.space(),
                K.bar(value / 100, hot and "error" or nil, { width = 60, height = 5 }),
                K.cell(string.format("%.1f%%", value), 46, "end", 12, hot and "error" or "on_surface", "bold"),
                armed == p.pid and K.btn("End", function()
                    K.run({ "kill", tostring(p.pid) })
                    armed = nil
                    job.soon(0.5)
                    render()
                end, { variant = "destructive", height = 24, fontSize = 10 }) or K.icon("x", function()
                    armed = p.pid
                    render()
                end, { width = 24, height = 24, glyphSize = 11 }),
            }, { key = "p" .. p.pid, height = 24 })
        )
    end
    K.show(
        "list-details",
        "Processes",
        rows,
        {
            gap = 4,
            right = {
                K.chips({ { "cpu", "CPU" }, { "mem", "Memory" } }, sort, function(v)
                    sort = v
                    armed = nil
                    job.now()
                end),
            },
        }
    )
end

-- top's second sample shows current use; ps would show the average since each process started.
job = K.every(4, function()
    K.run(
        "nproc; LC_ALL=C top -b -n 2 -d 0.5 -w 200 -o "
            .. (sort == "cpu" and "%CPU" or "%MEM")
            .. " | awk '/^ *PID/{n++;next} n==2&&NF>=12{print $1,$9,$10,substr($0,index($0,$12))}' | head -n "
            .. max,
        function(out)
            list = {}
            for i, l in ipairs(K.lines(out)) do
                local pid, cpu, mem, name = l:match("^(%d+) ([%d.]+) ([%d.]+) (.-)%s*$")
                if pid then
                    table.insert(
                        list,
                        { pid = tonumber(pid), cpu = tonumber(cpu) / cores, mem = tonumber(mem), name = name }
                    )
                elseif i == 1 then
                    cores = tonumber(l) or 1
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
