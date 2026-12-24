--!nonstrict
local K = require("./lib/kit.luau")
local league, team, max = K.cfg("league", "basketball/nba"), K.cfg("team", ""):lower(), K.cfg("count", 5)
local events, title, err, job

local function side(c)
    local t = c.team or {}
    return {
        name = t.shortDisplayName or t.displayName or "?",
        ab = t.abbreviation or "",
        score = c.score or "",
        win = c.winner,
    }
end

local function render()
    local rows = {}
    for _, e in ipairs(events or {}) do
        if #rows >= max then
            break
        end
        local comp = e.competitions and e.competitions[1]
        if comp and comp.competitors and #comp.competitors == 2 then
            local a, h = side(comp.competitors[2]), side(comp.competitors[1])
            local names = (e.name or ""):lower() .. " " .. a.ab:lower() .. " " .. h.ab:lower()
            if team == "" or names:find(team, 1, true) then
                local st = e.status.type
                local live, pre = st.state == "in", st.state == "pre"
                local start = K.iso(e.date)
                local function line(t)
                    return K.row({
                        K.line(
                            t.name,
                            130,
                            13,
                            (pre or live or t.win) and "on_surface" or K.muted,
                            t.win and "bold" or "medium"
                        ),
                        K.space(),
                        K.text(pre and "" or t.score, 14, t.win and K.accent or "on_surface", "bold"),
                    })
                end
                table.insert(
                    rows,
                    K.tile(
                        {
                            ui.column({ width = 185, gap = 2 }, { line(a), line(h) }),
                            ui.separator({ orientation = "vertical", color = "on_surface/0.1" }),
                            K.col(
                                {
                                    live and K.badge("LIVE", "error") or nil,
                                    K.wrap(
                                        pre and start and os.date("%a", start) .. " " .. K.clock(start)
                                            or st.shortDetail
                                            or "",
                                        76,
                                        2,
                                        11,
                                        live and "on_surface" or K.muted,
                                        "normal",
                                        { textAlign = "center" }
                                    ),
                                },
                                { width = 76, align = "center", gap = 2 }
                            ),
                        },
                        {
                            key = e.id,
                            onClick = e.links and e.links[1] and function()
                                K.open(e.links[1].href)
                            end or nil,
                        }
                    )
                )
            end
        end
    end
    if #rows == 0 then
        rows = { K.empty("ball-basketball", err or events and "No games right now." or "Loading...") }
    end
    K.show("trophy", title or "Scores", rows, { gap = 6 })
end

local function fetch()
    K.get("https://site.api.espn.com/apis/site/v2/sports/" .. league .. "/scoreboard", function(d, e)
        if d then
            events, err = d.events or {}, nil
            title = d.leagues and d.leagues[1] and (d.leagues[1].abbreviation or d.leagues[1].name)
            local live = false
            for _, x in ipairs(events) do
                live = live or x.status.type.state == "in"
            end
            if job then
                job.soon(live and 45 or 600)
            end
        else
            err = e
            if job then
                job.soon(120)
            end
        end
        render()
    end)
end

render()
job = K.every(600, fetch)
function update()
    K.tick()
end
