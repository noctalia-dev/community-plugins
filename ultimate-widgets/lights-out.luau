--!nonstrict
local K = require("./lib/kit.luau")
local N = 5
local store = K.store("lights-out", { level = 1 })
local on, moves, won, render = {}, 0, false, nil

local function press(i)
    local x, y = (i - 1) % N, (i - 1) // N
    for _, d in ipairs({ { 0, 0 }, { 1, 0 }, { -1, 0 }, { 0, 1 }, { 0, -1 } }) do
        local a, b = x + d[1], y + d[2]
        if a >= 0 and b >= 0 and a < N and b < N then
            local j = b * N + a + 1
            on[j] = not on[j]
        end
    end
end
local function lit()
    for i = 1, N * N do
        if on[i] then
            return true
        end
    end
    return false
end
-- Made by pressing random cells on an empty board, so every level can be solved.
local function new()
    moves, won = 0, false
    repeat
        on = table.create(N * N, false)
        local cells = {}
        for i = 1, N * N do
            cells[i] = i
        end
        K.shuffle(cells)
        for k = 1, math.min(14, store.data.level + 2) do
            press(cells[k])
        end
    until lit()
    render()
end
function render()
    local cells = {}
    for i = 1, N * N do
        cells[i] = ui.box({
            key = "l" .. i,
            width = 42,
            height = 42,
            radius = K.r(11),
            fill = on[i] and K.accent or "on_surface/0.07",
            border = on[i] and K.alpha(K.accent, 0.5) or "surface/0",
            borderWidth = 2,
            onClick = function()
                if won then
                    store.data.level += 1
                    store.save()
                    return new()
                end
                press(i)
                moves += 1
                won = not lit()
                render()
            end,
        })
    end
    K.show(
        "bulb",
        won and "Lights out!" or "Lights Out",
        {
            K.grid(cells, N, 6),
            K.note(
                won and "Click for level " .. store.data.level + 1
                    or "Turn off every light. " .. moves .. (moves == 1 and " move" or " moves"),
                11,
                { textAlign = "center" }
            ),
        },
        { width = 234, right = { K.badge("level " .. store.data.level), K.icon("refresh", new) } }
    )
end
new()
