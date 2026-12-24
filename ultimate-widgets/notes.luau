--!nonstrict
local K = require("./lib/kit.luau")
local COLORS = { "primary", "secondary", "tertiary", "error" }
local store = K.store(
    "notes-" .. (K.cfg("notebook", "main"):gsub("[^%w_-]", "_")),
    { list = { { text = "", color = 1 } }, at = 1 }
)
local render

local function save()
    store.save()
    render()
end
local function edit()
    local n = store.data.list[store.data.at]
    K.ask(
        "Edit note",
        "note",
        { { key = "text", value = n.text, placeholder = "Write something. Markdown works.", multiline = true } },
        function(v)
            n.text = v.text
            save()
        end
    )
end

function render()
    local d = store.data
    d.at = math.clamp(d.at, 1, math.max(1, #d.list))
    local n = d.list[d.at]
    local color = COLORS[n.color] or "primary"
    local dots = {}
    for i, c in ipairs(COLORS) do
        dots[i] = ui.box({
            key = c,
            width = 14,
            height = 14,
            radius = 7,
            fill = c,
            border = n.color == i and "on_surface" or "surface/0",
            borderWidth = 2,
            onClick = function()
                n.color = i
                save()
            end,
        })
    end
    K.show(
        "note",
        "Notes",
        {
            ui.column(
                {
                    width = 300,
                    minHeight = 150,
                    padding = 12,
                    radius = K.r(14),
                    fill = K.alpha(color, 0.14),
                    border = K.alpha(color, 0.35),
                    borderWidth = 1,
                    onClick = edit,
                },
                {
                    n.text ~= "" and ui.markdown({ key = "md", text = n.text, width = 276 })
                        or K.note("Click to write a note", 13),
                }
            ),
            K.row({
                K.row(dots, { gap = 6 }),
                K.space(),
                K.icon("trash", function()
                    table.remove(d.list, d.at)
                    if #d.list == 0 then
                        d.list[1] = { text = "", color = 1 }
                    end
                    save()
                end, { enabled = n.text ~= "" or #d.list > 1 }),
                K.icon("chevron-left", function()
                    d.at = (d.at - 2) % #d.list + 1
                    save()
                end),
                K.note(d.at .. "/" .. #d.list),
                K.icon("chevron-right", function()
                    d.at = d.at % #d.list + 1
                    save()
                end),
            }),
        },
        {
            right = {
                K.icon("pencil", edit),
                K.icon("plus", function()
                    table.insert(d.list, { text = "", color = #d.list % #COLORS + 1 })
                    d.at = #d.list
                    save()
                    edit()
                end),
            },
        }
    )
end

store.changed = function()
    render()
end
render()
