--!nonstrict
local K = require("./lib/kit.luau")
local D = require("./lib/desk.luau")

local function render()
    local rows, output, group = {}, nil, nil
    for _, w in ipairs(D.workspaces) do
        if w.output ~= output then
            output, group = w.output, {}
            table.insert(rows, { name = output, cells = group })
        end
        local apps = {}
        for _, x in ipairs(D.windows) do
            if x.workspace == w.id and #apps < 4 then
                table.insert(apps, D.icon(x.app or "", 18))
            end
        end
        table.insert(
            group,
            ui.column(
                {
                    key = "w" .. tostring(w.id),
                    width = 70,
                    height = 56,
                    radius = K.r(12),
                    align = "center",
                    justify = "center",
                    gap = 4,
                    fill = w.focused and K.alpha(K.accent, 0.22) or K.soft,
                    border = w.urgent and "error"
                        or w.focused and K.accent
                        or w.active and K.alpha(K.accent, 0.4)
                        or "surface/0",
                    borderWidth = 2,
                    onClick = function()
                        D.go(w)
                    end,
                },
                {
                    K.line(w.name, 60, 12, w.focused and K.accent or "on_surface", "bold"),
                    #apps > 0 and K.row(apps, { gap = 2 }) or K.note("empty", 9),
                }
            )
        )
    end
    local out = {}
    for _, r in ipairs(rows) do
        if #rows > 1 then
            table.insert(out, K.note(r.name or ""))
        end
        table.insert(out, K.grid(r.cells, 4, 6))
    end
    if #out == 0 then
        out = { K.empty("layout-grid", "Works on Umbriel, niri and Hyprland.") }
    end
    K.show("layout-grid", "Workspaces", out)
end

render()
D.watch(render)
