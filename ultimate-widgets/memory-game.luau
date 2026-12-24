--!nonstrict
local K = require("./lib/kit.luau")
local ICONS = { "rocket", "ghost", "heart", "star", "moon", "bolt", "cat", "pizza", "crown", "flame", "leaf", "anchor" }
local COLORS = { "primary", "secondary", "tertiary", "error" }
local store = K.store("memory-game", { best = 0 })
local cards, open, moves, wait, left, render = {}, {}, 0, 0, 8, nil

local function new()
    cards, open, moves, wait, left = {}, {}, 0, 0, 8
    local pick = K.shuffle(table.clone(ICONS))
    for i = 1, 8 do
        for _ = 1, 2 do
            table.insert(cards, { icon = pick[i], color = COLORS[i % 4 + 1] })
        end
    end
    K.shuffle(cards)
    render()
end
local function hide()
    for _, i in ipairs(open) do
        cards[i].up = false
    end
    open, wait = {}, 0
end
local function click(i)
    local c = cards[i]
    if c.up then
        return
    end
    if wait > 0 then
        hide()
    end
    c.up = true
    table.insert(open, i)
    if #open == 2 then
        moves += 1
        if cards[open[1]].icon == cards[open[2]].icon then
            open = {}
            left -= 1
            if left == 0 and (store.data.best == 0 or moves < store.data.best) then
                store.data.best = moves
                store.save()
            end
        else
            wait = noctalia.nowMs() + 900
        end
    end
    render()
end
function render()
    local cells = {}
    for i, c in ipairs(cards) do
        cells[i] = ui.column({
            key = "c" .. i,
            width = 54,
            height = 54,
            radius = K.r(13),
            align = "center",
            justify = "center",
            fill = c.up and K.alpha(c.color, 0.22) or K.alpha(K.accent, 0.85),
            onClick = function()
                click(i)
            end,
        }, {
            c.up and K.glyph(c.icon, 28, c.color) or K.glyph("question-mark", 18, K.alpha(K.on(K.accent), 0.4)),
        })
    end
    K.show(
        "cards",
        left == 0 and "Solved in " .. moves .. "!" or "Memory",
        {
            K.grid(cells, 4, 7),
            K.row({
                K.note(moves .. (moves == 1 and " move" or " moves")),
                K.space(),
                store.data.best > 0 and K.note("best " .. store.data.best) or nil,
            }),
        },
        { width = 237, right = { K.icon("refresh", new) } }
    )
end
new()
K.every(0.2, function()
    if wait > 0 and noctalia.nowMs() > wait then
        hide()
        render()
    end
end)
function update()
    K.tick()
end
