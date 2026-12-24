--!nonstrict
local K = require("./lib/kit.luau")
local LINES = { { 1, 2, 3 }, { 4, 5, 6 }, { 7, 8, 9 }, { 1, 4, 7 }, { 2, 5, 8 }, { 3, 6, 9 }, { 1, 5, 9 }, { 3, 5, 7 } }
local store = K.store("tictactoe", { win = 0, loss = 0, tie = 0 })
local b, over, starts, render = {}, nil, "x", nil
local perfect = K.cfg("level", "normal") == "hard"

local function winner()
    for _, l in ipairs(LINES) do
        if b[l[1]] and b[l[1]] == b[l[2]] and b[l[1]] == b[l[3]] then
            return b[l[1]], l
        end
    end
    for i = 1, 9 do
        if not b[i] then
            return nil
        end
    end
    return "tie"
end
-- Many orders of moves lead to the same board, so remembered boards (as a base 3 number)
-- keep the search short enough for one callback.
local POW, seen = { 1, 3, 9, 27, 81, 243, 729, 2187, 6561 }, {}
local function score(turn, depth, id)
    if seen[id] then
        return seen[id]
    end
    local w = winner()
    local best = turn == "o" and -99 or 99
    if w then
        best = w == "o" and 10 - depth or w == "x" and depth - 10 or 0
    else
        for i = 1, 9 do
            if not b[i] then
                b[i] = turn
                local s = score(turn == "o" and "x" or "o", depth + 1, id + POW[i] * (turn == "o" and 1 or 2))
                b[i] = nil
                if turn == "o" and s > best or turn == "x" and s < best then
                    best = s
                end
            end
        end
    end
    seen[id] = best
    return best
end
local function reply()
    local free, taken = {}, 0
    for i = 1, 9 do
        if not b[i] then
            table.insert(free, i)
        else
            taken += 1
        end
    end
    if #free == 0 then
        return
    end
    -- The first two moves come from a table: searching a nearly empty board takes too long.
    if taken == 0 then
        b[({ 1, 3, 5, 7, 9 })[math.random(5)]] = "o"
        return
    end
    if taken == 1 then
        b[not b[5] and 5 or ({ 1, 3, 7, 9 })[math.random(4)]] = "o"
        return
    end
    if not perfect and math.random(4) == 1 then
        b[free[math.random(#free)]] = "o"
        return
    end
    local best, at, id = -99, free[1], 0
    for i = 1, 9 do
        if b[i] then
            id += POW[i] * (b[i] == "o" and 1 or 2)
        end
    end
    seen = {}
    for _, i in ipairs(free) do
        b[i] = "o"
        local s = score("x", 1, id + POW[i])
        b[i] = nil
        if s > best then
            best, at = s, i
        end
    end
    b[at] = "o"
end
local function check()
    local w = winner()
    if w then
        over = w
        local k = w == "x" and "win" or w == "o" and "loss" or "tie"
        store.data[k] += 1
        store.save()
    end
    return w
end
local function new()
    b, over = {}, nil
    if starts == "o" then
        reply()
    end
    render()
end

function render()
    local _, l = winner()
    local hot, cells = {}, {}
    for _, i in ipairs(l or {}) do
        hot[i] = true
    end
    for i = 1, 9 do
        cells[i] = ui.column(
            {
                key = "c" .. i,
                width = 66,
                height = 66,
                radius = K.r(14),
                align = "center",
                justify = "center",
                fill = hot[i] and K.alpha(over == "x" and "tertiary" or "error", 0.3) or K.soft,
                onClick = function()
                    if over then
                        starts = starts == "x" and "o" or "x"
                        return new()
                    end
                    if b[i] then
                        return
                    end
                    b[i] = "x"
                    if not check() then
                        reply()
                        check()
                    end
                    render()
                end,
            },
            {
                b[i] and K.glyph(b[i] == "x" and "x" or "circle", 38, b[i] == "x" and K.accent or "tertiary")
                    or ui.spacer({}),
            }
        )
    end
    local d = store.data
    K.show(
        "tic-tac",
        over == "x" and "You win!" or over == "o" and "You lose" or over and "A tie" or "Tic-Tac-Toe",
        {
            K.grid(cells, 3, 6),
            K.note(
                over and "Click the board to play again" or "Won " .. d.win .. ", lost " .. d.loss .. ", tied " .. d.tie,
                11,
                { textAlign = "center" }
            ),
        },
        { width = 210 }
    )
end
store.changed = function()
    render()
end
render()
