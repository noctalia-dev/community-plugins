--!nonstrict
local K = require("./lib/kit.luau")
local D = require("./lib/desk.luau")

local function render()
    local rows = {}
    for i, w in ipairs(D.windows) do
        if i > K.cfg("count", 10) then
            break
        end
        table.insert(
            rows,
            K.tile(
                {
                    D.icon(w.app or "", 24),
                    K.col(
                        {
                            K.line(w.title or "", 200, 12, "on_surface", w.focused and "bold" or "medium"),
                            K.line(w.app or "", 200, 10, K.muted),
                        },
                        { gap = 0 }
                    ),
                    K.space(),
                    K.icon("x", function()
                        D.close(w)
                    end, { width = 24, height = 24, glyphSize = 12 }),
                },
                {
                    key = "w" .. tostring(w.id),
                    padding = 6,
                    fill = w.urgent and "error/0.15" or w.focused and K.alpha(K.accent, 0.16) or K.soft,
                    onClick = function()
                        D.focus(w)
                    end,
                }
            )
        )
    end
    if #rows == 0 then
        rows = { K.empty("app-window", "No open windows.") }
    end
    K.show("app-window", "Windows", rows, { gap = 5, right = { K.badge(#D.windows .. " open") } })
end

render()
D.watch(render)
