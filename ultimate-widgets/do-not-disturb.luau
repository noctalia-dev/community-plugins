--!nonstrict
local K = require("./lib/kit.luau")
local store = K.store("dnd", { untilTime = 0 })
local on, job, render = false, nil, nil

local function set(v, minutes)
    on = v
    store.data.untilTime = v and minutes and os.time() + minutes * 60 or 0
    store.save()
    K.msg("notification-dnd-set", v and "on" or "off")
    render()
end

function render()
    local left = store.data.untilTime - os.time()
    K.show(on and "bell-off" or "bell", "Do Not Disturb", {
        K.row(
            {
                K.glyph(on and "bell-off" or "bell-ringing", 34, on and K.accent or K.muted),
                K.col(
                    {
                        K.text(on and "Notifications are silent" or "Notifications are on", 14, "on_surface", "bold"),
                        K.note(
                            on and left > 0 and "Until " .. K.clock(store.data.untilTime)
                                or on and "Until you turn it off"
                                or "Pick a time to silence them"
                        ),
                    },
                    { gap = 1 }
                ),
            },
            { gap = 14 }
        ),
        K.chips({ { 30, "30 min" }, { 60, "1 hour" }, { 120, "2 hours" }, { 480, "8 hours" } }, nil, function(m)
            set(true, m)
        end, { grow = true }),
    }, { right = { K.toggle(on, function(v)
        set(v)
    end) } })
end

store.changed = function()
    job.now()
end
job = K.every(5, function()
    if store.data.untilTime > 0 and os.time() >= store.data.untilTime then
        return set(false)
    end
    K.run({ "noctalia", "msg", "notification-dnd-status" }, function(out)
        on = K.trim(out) == "on"
        render()
    end)
end)
function update()
    K.tick()
end
