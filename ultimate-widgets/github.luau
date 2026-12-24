--!nonstrict
local K = require("./lib/kit.luau")
local gh = require("./lib/gh.luau")
local list, err, job, render = nil, nil, nil, nil
local GLYPH = {
    PullRequest = "git-pull-request",
    Issue = "circle-dot",
    Release = "tag",
    Discussion = "message",
    CheckSuite = "player-play",
    Commit = "git-commit",
}

function render()
    local rows = {}
    for i, n in ipairs(list or {}) do
        if i > K.cfg("count", 6) then
            break
        end
        local url = type(n.subject.url) == "string"
                and n.subject.url
                    :gsub("api%.github%.com/repos", "github.com")
                    :gsub("/pulls/", "/pull/")
                    :gsub("/releases/%d+$", "/releases")
            or n.repository.html_url
        table.insert(
            rows,
            K.tile(
                {
                    K.glyph(GLYPH[n.subject.type] or "bell", 18),
                    K.col(
                        {
                            K.line(n.subject.title, 235, 12, "on_surface", "bold"),
                            K.line(
                                n.repository.full_name .. ", " .. K.ago(K.iso(n.updated_at) or os.time()),
                                235,
                                10,
                                K.muted
                            ),
                        },
                        { gap = 1 }
                    ),
                },
                {
                    key = n.id,
                    onClick = function()
                        K.open(url)
                    end,
                }
            )
        )
    end
    if #rows == 0 then
        rows = { K.empty("brand-github", err or list and "You are all caught up." or "Loading...") }
    end
    K.show(
        "brand-github",
        "GitHub",
        rows,
        {
            gap = 5,
            right = {
                list and #list > 0 and K.badge(#list .. " new") or nil,
                K.icon("refresh", function()
                    job.now()
                end),
                K.icon("external-link", function()
                    K.open("https://github.com/notifications")
                end),
            },
        }
    )
end
render()
job = K.every(180, function()
    gh({ "gh", "api", "notifications" }, function(d, e)
        list, err = d or list, e
        render()
    end)
end)
function update()
    K.tick()
end
