--!nonstrict
local K = require("./lib/kit.luau")
local gh = require("./lib/gh.luau")
local weeks, user = K.cfg("weeks", 26), K.cfg("user", "")
local cal, err, job, render, picked = nil, nil, nil, nil, nil

function render()
    if not cal then
        return K.show("brand-github", "Contributions", { K.empty("brand-github", err or "Loading...") })
    end
    local peak, cols, streak, days = 1, {}, 0, {}
    for i = math.max(1, #cal.weeks - weeks + 1), #cal.weeks do
        for _, d in ipairs(cal.weeks[i].contributionDays) do
            peak = math.max(peak, d.contributionCount)
        end
    end
    for _, w in ipairs(cal.weeks) do
        for _, d in ipairs(w.contributionDays) do
            table.insert(days, d.contributionCount)
        end
    end
    for i = #days, 1, -1 do
        if days[i] > 0 then
            streak += 1
        elseif i < #days then
            break
        end
    end
    for i = math.max(1, #cal.weeks - weeks + 1), #cal.weeks do
        local col = {}
        for _, d in ipairs(cal.weeks[i].contributionDays) do
            local n = d.contributionCount
            table.insert(
                col,
                ui.box({
                    key = d.date,
                    width = 11,
                    height = 11,
                    radius = 3,
                    fill = n == 0 and "on_surface/0.07"
                        or K.alpha(K.accent, 0.3 + 0.7 * math.min(1, math.sqrt(n / peak))),
                    border = picked == d and "on_surface" or "surface/0",
                    borderWidth = picked == d and 1 or 0,
                    onClick = function()
                        picked = d
                        render()
                    end,
                })
            )
        end
        table.insert(cols, ui.column({ key = "w" .. i, gap = 3 }, col))
    end
    K.show(
        "brand-github",
        "Contributions",
        {
            ui.row({ gap = 3, align = "start" }, cols),
            K.row({
                K.text(K.comma(cal.totalContributions), 14, K.accent, "bold"),
                K.note("in the last year"),
                K.space(),
                picked and K.note(picked.contributionCount .. " on " .. picked.date)
                    or K.row({ K.glyph("flame", 14, "error"), K.note(streak .. " day streak") }, { gap = 3 }),
            }),
        },
        { width = math.max(260, weeks * 14 - 3) }
    )
end
render()
job = K.every(1800, function()
    local q =
        "contributionsCollection{contributionCalendar{totalContributions weeks{contributionDays{date contributionCount}}}}"
    local args = { "gh", "api", "graphql", "-f" }
    if user ~= "" then
        table.insert(args, "query=query($u:String!){user(login:$u){" .. q .. "}}")
        table.insert(args, "-f")
        table.insert(args, "u=" .. user)
    else
        table.insert(args, "query={user:viewer{" .. q .. "}}")
    end
    gh(args, function(d, e)
        cal = d and d.data and d.data.user and d.data.user.contributionsCollection.contributionCalendar or cal
        err = e or not cal and "User not found" or nil
        render()
    end)
end)
function update()
    K.tick()
end
