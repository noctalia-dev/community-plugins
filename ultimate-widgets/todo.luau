--!nonstrict
local K = require("./lib/kit.luau").sized()
local store = K.store("todo-" .. (K.cfg("list", "main"):gsub("[^%w_-]", "_")), { items = {} })
local page, render = 0, nil
local free, small = K.size == "free", K.size == "small"
local PER = free and 1000 or K.fit(K.ih - 30, 26, 3) * (K.size == "xlarge" and 2 or 1)

local function save()
    store.save()
    render()
end
local function add()
    K.ask1("New task", "checklist", "Buy milk", nil, function(t)
        table.insert(store.data.items, 1, { text = t, done = false })
        save()
    end, "Add")
end

local function row(items, i, w)
    local it = items[i]
    local side = small and 0 or 30
    return ui.row(
        { key = "t" .. i, gap = 8, align = "center", width = w, minHeight = 26 },
        K.solid({
            ui.column({
                width = 20,
                height = 20,
                radius = K.r(7),
                align = "center",
                justify = "center",
                fill = it.done and K.accent or "surface/0",
                border = it.done and K.accent or K.muted,
                borderWidth = 2,
                onClick = function()
                    it.done = not it.done
                    save()
                end,
            }, { it.done and K.glyph("check", 13, K.on(K.accent)) or ui.spacer({}) }),
            ui.row(
                {
                    flexGrow = 1,
                    align = "center",
                    onClick = function()
                        K.ask1("Edit task", "pencil", "", it.text, function(t)
                            it.text = t
                            save()
                        end)
                    end,
                },
                {
                    K.wrap(
                        it.text,
                        w - 28 - side,
                        free and 4 or 1,
                        small and 12 or 13,
                        it.done and K.muted or "on_surface",
                        it.done and "normal" or "medium"
                    ),
                }
            ),
            side > 0 and (it.done and K.icon("x", function()
                table.remove(items, i)
                save()
            end, { width = 22, height = 22, glyphSize = 11 }) or K.icon("arrow-up", function()
                table.insert(items, 1, table.remove(items, i))
                save()
            end, { width = 22, height = 22, glyphSize = 11 })) or nil,
        })
    )
end

function render()
    local items, order = store.data.items, {}
    for i, it in ipairs(items) do
        if not it.done then
            table.insert(order, i)
        end
    end
    local left = #order
    for i, it in ipairs(items) do
        if it.done then
            table.insert(order, i)
        end
    end
    if #items == 0 then
        return K.show("checklist", "To-do", { K.empty("checklist", "Nothing to do.", "Add a task", add) }, { gap = 4 })
    end
    -- When the list is too long, the last row says how many more there are and turns the page.
    local per = #order > PER and PER - 1 or PER
    local pages = math.ceil(#order / per)
    page %= pages
    local rows, wide = {}, K.size == "xlarge"
    local w = wide and 316 or K.iw
    for j = page * per + 1, math.min(#order, page * per + per) do
        table.insert(rows, row(items, order[j], w))
    end
    if pages > 1 then
        local rest = #order - (page + 1) * per
        table.insert(
            rows,
            ui.row(
                {
                    key = "more",
                    height = 26,
                    align = "center",
                    gap = 4,
                    onClick = function()
                        page += 1
                        render()
                    end,
                },
                {
                    K.text(rest > 0 and "+" .. rest .. " more" or "Back to the top", 11, K.accent, "bold"),
                    K.glyph(rest > 0 and "chevron-right" or "chevron-up", 12),
                }
            )
        )
    end
    if wide then
        local a, b = {}, {}
        for i, r in ipairs(rows) do
            table.insert(i <= PER / 2 and a or b, r)
        end
        rows = {
            ui.row(
                { key = "sides", gap = 28 },
                { ui.column({ key = "a", width = w, gap = 3 }, a), ui.column({ key = "b", width = w, gap = 3 }, b) }
            ),
        }
    end
    K.show(
        "checklist",
        small and tostring(left) or left > 0 and "To-do (" .. left .. ")" or "All done",
        { ui.column({ key = "list", gap = 3 }, rows) },
        {
            gap = 6,
            width = free and K.iw or nil,
            right = {
                left < #items and not small and K.icon("eraser", function()
                    for i = #items, 1, -1 do
                        if items[i].done then
                            table.remove(items, i)
                        end
                    end
                    save()
                end, { tooltip = "Remove finished tasks" }) or nil,
                K.icon("plus", add),
            },
        }
    )
end

store.changed = function()
    render()
end
render()
