--!nonstrict
local K = require("./lib/kit.luau")
local text, err, job, render = nil, nil, nil, nil
function render()
    K.show(
        "bulb",
        "Did You Know?",
        { text and K.wrap(text, 296, 7, 14, "on_surface", "medium") or K.empty("bulb", err or "Loading...") },
        { right = { K.icon("arrows-shuffle", function()
            job.now()
        end) } }
    )
end
render()
job = K.every(3600, function()
    K.get("https://uselessfacts.jsph.pl/api/v2/facts/random?language=en", function(d, e)
        if d and d.text then
            text = d.text
        else
            err = e
            job.soon(60)
        end
        render()
    end)
end)
function update()
    K.tick()
end
