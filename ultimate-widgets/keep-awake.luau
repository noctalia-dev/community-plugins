--!nonstrict
local K = require("./lib/kit.luau")
-- The shell does not report its caffeine state, so this shows what was last chosen in a widget.
local render

local function get()
    return noctalia.state.get("awake") or { on = false, untilTime = 0 }
end
local function set(on, minutes)
    noctalia.state.set("awake", { on = on, untilTime = on and minutes and os.time() + minutes * 60 or 0 })
    K.msg(on and "caffeine-enable" or "caffeine-disable")
    render()
end

function render()
    local s = get()
    if s.on and s.untilTime > 0 and os.time() >= s.untilTime then
        return set(false)
    end
    K.show("coffee", "Keep Awake", {
        K.row(
            {
                K.glyph(s.on and "coffee" or "zzz", 34, s.on and K.accent or K.muted),
                K.col(
                    {
                        K.text(s.on and "Staying awake" or "Sleeps as usual", 14, "on_surface", "bold"),
                        K.note(
                            s.on and s.untilTime > 0 and K.span(s.untilTime - os.time()) .. " left"
                                or s.on and "Until you turn it off"
                                or "No idle lock or screen-off while this is on"
                        ),
                    },
                    { gap = 1 }
                ),
            },
            { gap = 14 }
        ),
        K.chips({ { 30, "30 min" }, { 60, "1 hour" }, { 120, "2 hours" }, { 240, "4 hours" } }, nil, function(m)
            set(true, m)
        end, { grow = true }),
    }, { right = { K.toggle(s.on, function(v)
        set(v)
    end) } })
end

noctalia.state.watch("awake", function()
    render()
end)
K.every(10, function()
    render()
end)
function update()
    K.tick()
end
