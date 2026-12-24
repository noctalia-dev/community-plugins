--!nonstrict
local K = require("./lib/kit.luau")
local gh = require("./lib/gh.luau")
local repos, runs, err, job, render = K.cfg("repos", {}), {}, nil, nil, nil
local auto = #repos == 0

function render()
    local rows = {}
    for _, name in ipairs(repos) do
        local r = runs[name]
        if r or not auto then
            local busy, ok = r and r.status ~= "completed", r and r.conclusion == "success"
            local color = not r and K.muted
                or busy and "secondary"
                or ok and "tertiary"
                or (r.conclusion == "cancelled" or r.conclusion == "skipped") and K.muted
                or "error"
            table.insert(
                rows,
                K.tile(
                    {
                        K.glyph(
                            not r and "circle-dashed" or busy and "loader" or ok and "circle-check" or "circle-x",
                            20,
                            color
                        ),
                        K.col(
                            {
                                K.line(name:match("/(.+)$") or name, 220, 13, "on_surface", "bold"),
                                K.line(
                                    r
                                            and (r.workflowName .. " on " .. r.headBranch .. ", " .. K.ago(
                                                K.iso(r.updatedAt) or os.time()
                                            ))
                                        or "No runs",
                                    220,
                                    10,
                                    K.muted
                                ),
                            },
                            { gap = 1 }
                        ),
                    },
                    { key = name, onClick = r and function()
                        K.open(r.url)
                    end or nil }
                )
            )
        end
    end
    if #rows == 0 then
        rows = { K.empty("brand-github", err or "No recent workflow runs in your repositories.") }
    end
    K.show(
        "circle-check",
        "CI Status",
        rows,
        { gap = 5, right = { K.icon("refresh", function()
            job.now()
        end) } }
    )
end
local function check()
    for _, name in ipairs(repos) do
        gh(
            {
                "gh",
                "run",
                "list",
                "-R",
                name,
                "--limit",
                "1",
                "--json",
                "status,conclusion,workflowName,headBranch,updatedAt,url",
            },
            function(d, e)
                local was = runs[name]
                if d then
                    runs[name] = d[1]
                    if
                        was
                        and d[1]
                        and was.status ~= "completed"
                        and d[1].status == "completed"
                        and d[1].conclusion == "failure"
                        and K.cfg("notify", true)
                    then
                        noctalia.notify("CI failed", name .. ": " .. d[1].workflowName)
                    end
                end
                err = e
                render()
            end
        )
    end
end
render()
job = K.every(120, function()
    if not auto then
        return check()
    end
    gh({ "gh", "api", "user/repos?sort=pushed&per_page=6" }, function(d, e)
        if not d then
            err = e
            return render()
        end
        repos = {}
        for _, r in ipairs(d) do
            table.insert(repos, r.full_name)
        end
        check()
    end)
end)
function update()
    K.tick()
end
