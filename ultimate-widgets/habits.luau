--!nonstrict
local K = require("./lib/kit.luau")
local store = K.store("habits", { list = {} })
local editing, render = false, nil

local function save()
    store.save()
    render()
end
local function add()
    K.ask1("New habit", "target", "Read for 20 minutes", nil, function(t)
        table.insert(store.data.list, { name = t, days = {} })
        save()
    end, "Add")
end

function render()
    local today, rows = K.today(), {}
    for i, h in ipairs(store.data.list) do
        local streak, d = 0, h.days[tostring(today)] and today or today - 1
        while h.days[tostring(d)] do
            streak += 1
            d -= 1
        end
        local dots = {}
        for n = today - 6, today do
            local on, now = h.days[tostring(n)], n == today
            table.insert(
                dots,
                ui.column(
                    {
                        key = "d" .. n,
                        width = now and 34 or 26,
                        height = 26,
                        radius = K.r(9),
                        align = "center",
                        justify = "center",
                        fill = on and K.accent or K.soft,
                        border = now and K.accent or "surface/0",
                        borderWidth = now and 2 or 0,
                        onClick = function()
                            h.days[tostring(n)] = not on or nil
                            save()
                        end,
                    },
                    {
                        K.text(
                            ({ "T", "F", "S", "S", "M", "T", "W" })[n % 7 + 1],
                            10,
                            on and K.on(K.accent) or K.muted,
                            "bold"
                        ),
                    }
                )
            ) -- 1970-01-01 was a Thursday
        end
        table.insert(
            rows,
            K.box(
                {
                    K.row(
                        {
                            K.line(h.name, 200, 13, "on_surface", "bold"),
                            K.space(),
                            K.glyph("flame", 15, streak > 0 and "error" or K.muted),
                            K.text(streak, 13, streak > 0 and "error" or K.muted, "bold"),
                            editing and K.icon("trash", function()
                                table.remove(store.data.list, i)
                                save()
                            end, { width = 22, height = 22, glyphSize = 12 }) or nil,
                        },
                        { gap = 4 }
                    ),
                    K.row(dots, { justify = "space_between", gap = 4 }),
                },
                { key = "h" .. i, gap = 7 }
            )
        )
    end
    local any = #rows > 0
    if not any then
        rows = { K.empty("target", "Build a streak, one day at a time.", "Add a habit", add) }
    end
    K.show(
        "target",
        "Habits",
        rows,
        {
            gap = 6,
            right = any and {
                K.icon(editing and "check" or "pencil", function()
                    editing = not editing
                    render()
                end),
                K.icon("plus", add),
            } or nil,
        }
    )
end

store.changed = function()
    render()
end
K.every(60, function()
    render()
end)
function update()
    K.tick()
end
