--!nonstrict
local K = require("./lib/kit.luau")
local gh = require("./lib/gh.luau")
local tab, data, err, job, render = "mine", {}, nil, nil, nil

function render()
    local rows = {}
    for i, p in ipairs(data[tab] or {}) do
        if i > 7 then
            break
        end
        table.insert(
            rows,
            K.tile(
                {
                    K.glyph(
                        p.isDraft and "git-pull-request-draft" or "git-pull-request",
                        18,
                        p.isDraft and K.muted or "tertiary"
                    ),
                    K.col(
                        {
                            K.line(p.title, 235, 12, "on_surface", "bold"),
                            K.line(
                                p.repository.nameWithOwner
                                    .. " #"
                                    .. p.number
                                    .. ", "
                                    .. K.ago(K.iso(p.updatedAt) or os.time()),
                                235,
                                10,
                                K.muted
                            ),
                        },
                        { gap = 1 }
                    ),
                },
                {
                    key = p.url,
                    onClick = function()
                        K.open(p.url)
                    end,
                }
            )
        )
    end
    if #rows == 0 then
        rows = {
            K.empty(
                "git-pull-request",
                err
                    or data[tab] and (tab == "mine" and "You have no open pull requests." or "Nobody is waiting for your review.")
                    or "Loading..."
            ),
        }
    end
    table.insert(
        rows,
        1,
        K.chips(
            {
                { "mine", "Mine" .. (data.mine and " " .. #data.mine or "") },
                { "review", "To review" .. (data.review and " " .. #data.review or "") },
            },
            tab,
            function(t)
                tab = t
                render()
            end,
            { grow = true }
        )
    )
    K.show(
        "git-pull-request",
        "Pull Requests",
        rows,
        { gap = 5, right = { K.icon("refresh", function()
            job.now()
        end) } }
    )
end
render()
job = K.every(300, function()
    for key, flag in pairs({ mine = "--author=@me", review = "--review-requested=@me" }) do
        gh(
            {
                "gh",
                "search",
                "prs",
                flag,
                "--state=open",
                "--limit",
                "20",
                "--json",
                "number,title,repository,url,isDraft,updatedAt",
            },
            function(d, e)
                data[key], err = d or data[key], e
                render()
            end
        )
    end
end)
function update()
    K.tick()
end
