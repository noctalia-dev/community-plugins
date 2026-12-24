--!nonstrict
local K = require("./lib/kit.luau")
local store = K.store("quote", { day = 0, q = "", a = "" })
local job, render, err = nil, nil, nil

function render()
    local d = store.data
    if d.q == "" then
        return K.show("quote", "Quote", { K.empty("quote", err or "Loading...") })
    end
    K.show(
        "quote",
        "Quote",
        {
            K.row(
                {
                    ui.box({ width = 4, height = 60, radius = 2, fill = K.accent }),
                    K.wrap(d.q, 270, 7, 15, "on_surface", "medium"),
                },
                { gap = 12 }
            ),
            K.text(d.a, 12, K.accent, "bold", { textAlign = "end" }),
        },
        {
            right = {
                K.icon("copy", function()
                    noctalia.copyToClipboard(d.q .. " (" .. d.a .. ")", "text/plain")
                end),
                K.icon("refresh", function()
                    d.day = 0
                    job.now()
                end),
            },
        }
    )
end
store.changed = function()
    render()
end
render()
job = K.every(600, function()
    if store.data.day == K.today() then
        return render()
    end
    K.get("https://zenquotes.io/api/random", function(d, e)
        if d and d[1] and d[1].a ~= "zenquotes.io" then
            store.data = { day = K.today(), q = d[1].q, a = d[1].a }
            store.save()
        else
            err = e or "Too many requests, trying again later"
            job.soon(60)
        end
        render()
    end)
end)
function update()
    K.tick()
end
