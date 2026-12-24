--!nonstrict
local K = require("./lib/kit.luau")
local data, job, render = nil, nil, nil
local function short(n)
    return n >= 1e6 and string.format("%.1fM", n / 1e6) or n >= 1e3 and string.format("%.0fK", n / 1e3) or tostring(n)
end

function render()
    if not data or not data.found then
        return K.show(
            "robot",
            "AI Usage",
            { K.empty("robot", data and "No Claude Code logs found on this computer." or "Reading logs...") }
        )
    end
    local peak, bars, today = 1, {}, data.days[#data.days]
    for _, d in ipairs(data.days) do
        peak = math.max(peak, d["in"] + d.out)
    end
    for i, d in ipairs(data.days) do
        local y, m, dd = d.date:match("(%d+)-(%d+)-(%d+)")
        bars[i] = K.col(
            {
                ui.column(
                    { height = 70, width = 30, justify = "end", gap = 0 },
                    {
                        ui.box({
                            width = 30,
                            height = math.max(3, (d["in"] + d.out) / peak * 70),
                            radius = K.r(6),
                            fill = i == #data.days and K.accent or K.alpha(K.accent, 0.35),
                        }),
                    }
                ),
                K.note(os.date("%a", os.time({ year = y, month = m, day = dd, hour = 12 })):sub(1, 2), 10),
            },
            { key = d.date, align = "center", gap = 4 }
        )
    end
    local models = {}
    for i, m in ipairs(data.models) do
        models[i] = K.row({ K.line(m[1], 200, 11, K.muted), K.space(), K.note(short(m[2]) .. " out") }, { key = m[1] })
    end
    local function stat(v, name)
        return K.col({ K.text(short(v), 19, "on_surface", "bold"), K.note(name, 10) }, { gap = 0, align = "center" })
    end
    K.show(
        "robot",
        "Claude Code Usage",
        {
            K.row(
                { stat(today["in"], "in today"), stat(today.out, "out today"), stat(today.cache, "from cache") },
                { justify = "space_between" }
            ),
            K.row(bars, { justify = "space_between" }),
            #models > 0 and K.col(models, { gap = 2 }) or nil,
        }
    )
end
render()
job = K.every(300, function()
    K.run({ "python3", noctalia.pluginDir() .. "/helpers/usage.py" }, function(out)
        data = noctalia.json.decode(out) or data
        render()
    end, 60000)
end)
function update()
    K.tick()
end
