--!nonstrict
local K = require("./lib/kit.luau")
local store = K.store("emoji", { recent = {} })
local all = noctalia.json.decode(noctalia.readFile("/usr/share/noctalia/assets/emoji.json") or "[]") or {}
local view, page, query, copied, render = "recent", 0, "", "", nil
local COLS, ROWS = 8, 5
local groups, order = {}, {}
for _, e in ipairs(all) do
    local c = e.category or "other"
    if not groups[c] then
        groups[c] = {}
        table.insert(order, c)
    end
    table.insert(groups[c], e)
end
if #store.data.recent == 0 then
    view = order[1] or "recent"
end

local function pick(e)
    copied = e.emoji
    noctalia.copyToClipboard(e.emoji, "text/plain")
    local r = store.data.recent
    for i, x in ipairs(r) do
        if x.emoji == e.emoji then
            table.remove(r, i)
            break
        end
    end
    table.insert(r, 1, { emoji = e.emoji, name = e.name })
    while #r > COLS * ROWS do
        table.remove(r)
    end
    store.save()
    render()
end
local function search()
    K.ask1("Find an emoji", "mood-search", "party", nil, function(q)
        query, view, page = q, "search", 0
        local found = {}
        for _, e in ipairs(all) do
            local s = noctalia.fuzzyScore(q, e.name .. " " .. table.concat(e.keywords or {}, " "))
            if s then
                table.insert(found, { e = e, s = s })
            end
        end
        table.sort(found, function(a, b)
            return a.s > b.s
        end)
        groups.search = {}
        for i, f in ipairs(found) do
            if i <= 120 then
                groups.search[i] = f.e
            end
        end
        render()
    end, "Search")
end

function render()
    local list = view == "recent" and store.data.recent or groups[view] or {}
    local pages = math.max(1, math.ceil(#list / (COLS * ROWS)))
    page %= pages
    local cells = {}
    for i = page * COLS * ROWS + 1, math.min(#list, (page + 1) * COLS * ROWS) do
        local e = list[i]
        cells[#cells + 1] = ui.column({
            key = "e" .. i,
            width = 34,
            height = 34,
            radius = K.r(9),
            align = "center",
            justify = "center",
            fill = copied == e.emoji and K.alpha(K.accent, 0.3) or "surface/0",
            onClick = function()
                pick(e)
            end,
        }, { K.text(e.emoji, 20, nil, nil, { baseline = "pictographic" }) })
    end
    local tabs = {
        ui.column({
            key = "recent",
            width = 27,
            height = 27,
            radius = K.r(9),
            align = "center",
            justify = "center",
            fill = view == "recent" and K.accent or K.soft,
            onClick = function()
                view, page = "recent", 0
                render()
            end,
        }, { K.glyph("history", 15, view == "recent" and K.on(K.accent) or K.muted) }),
    }
    for _, c in ipairs(order) do
        table.insert(
            tabs,
            ui.column({
                key = c,
                width = 27,
                height = 27,
                radius = K.r(9),
                align = "center",
                justify = "center",
                fill = view == c and K.accent or K.soft,
                onClick = function()
                    view, page = c, 0
                    render()
                end,
            }, { K.text(groups[c][1].emoji, 14, nil, nil, { baseline = "pictographic" }) })
        )
    end
    K.show(
        "mood-smile",
        copied ~= "" and "Copied " .. copied or view == "search" and '"' .. query .. '"' or "Emoji",
        { K.row(tabs, { gap = 3 }), #cells > 0 and K.grid(cells, COLS, 3) or K.empty("mood-sad", "Nothing here.") },
        {
            right = {
                K.icon("search", search),
                pages > 1 and K.icon("chevron-left", function()
                    page -= 1
                    render()
                end) or nil,
                pages > 1 and K.icon("chevron-right", function()
                    page += 1
                    render()
                end) or nil,
            },
        }
    )
end

store.changed = function()
    render()
end
render()
