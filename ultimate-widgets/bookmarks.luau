--!nonstrict
local K = require("./lib/kit.luau")
local store = K.store("bookmarks", { list = {} })
local editing, render = false, nil
local COLORS = { "primary", "secondary", "tertiary", "error" }

local function save()
    store.save()
    render()
end
local function add()
    K.ask(
        "New bookmark",
        "bookmark-plus",
        {
            { key = "url", label = "Address", placeholder = "https://example.com" },
            { key = "name", label = "Name (optional)" },
        },
        function(v)
            local url = K.trim(v.url)
            if url == "" then
                return
            end
            if not url:match("^%a+://") then
                url = "https://" .. url
            end
            if not url:match("^https?://") then
                return noctalia.notifyError("Bookmark not added", "Only web addresses work here.")
            end
            local host = url:match("//w*%.?([^/:]+)") or url
            table.insert(store.data.list, { url = url, name = K.trim(v.name) ~= "" and K.trim(v.name) or host })
            save()
        end,
        "Add"
    )
end

function render()
    local cells = {}
    for i, b in ipairs(store.data.list) do
        local c = COLORS[(i - 1) % 4 + 1]
        cells[i] = ui.column(
            {
                key = "b" .. i,
                width = 70,
                height = 72,
                radius = K.r(12),
                fill = editing and "error/0.12" or K.soft,
                align = "center",
                justify = "center",
                gap = 5,
                onClick = function()
                    if editing then
                        table.remove(store.data.list, i)
                        save()
                    else
                        K.open(b.url)
                    end
                end,
            },
            {
                ui.column(
                    {
                        width = 36,
                        height = 36,
                        radius = K.r(12),
                        fill = K.alpha(c, 0.22),
                        align = "center",
                        justify = "center",
                    },
                    {
                        editing and K.glyph("trash", 18, "error")
                            or K.text(b.name:match("^[%z\1-\127\194-\244][\128-\191]*"):upper(), 17, c, "bold"),
                    }
                ),
                K.line(b.name, 62, 10),
            }
        )
    end
    local any = #cells > 0
    K.show(
        "bookmark",
        "Bookmarks",
        {
            any and K.grid(cells, 4, 6)
                or K.empty("bookmark", "Keep your favorite sites one click away.", "Add a bookmark", add),
        },
        {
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
render()
