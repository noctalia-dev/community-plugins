--!nonstrict
local K = require("./lib/kit.luau")
local D = require("./lib/desk.luau")
local last

local function render()
    local w
    for _, x in ipairs(D.windows) do
        if x.focused then
            w = x
        end
    end
    if w then
        last = w
    end
    K.show(
        "focus-2",
        "Active Window",
        {
            last
                    and w
                    and K.row(
                        {
                            D.icon(w.app or "", 44),
                            K.col(
                                {
                                    K.wrap(w.title or "", 230, 2, 14, "on_surface", "bold"),
                                    K.line(w.app or "", 230, 11, K.muted),
                                },
                                { gap = 2 }
                            ),
                        },
                        { gap = 12 }
                    )
                or K.empty("app-window", "No window has focus."),
        }
    )
end

render()
D.watch(render)
