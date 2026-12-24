--!nonstrict
local K = require("./lib/kit.luau")
local LEVELS = { easy = { 8, 8, 9 }, medium = { 10, 10, 18 }, hard = { 12, 12, 30 } }
local level = LEVELS[K.cfg("level", "easy")] or LEVELS.easy
local W, H, MINES = level[1], level[2], level[3]
local store = K.store("minesweeper", { best = {} })
local cells, state, flagging, started, took, render = {}, "new", false, 0, 0, nil
local INK = { "primary", "tertiary", "error", "secondary", "error", "tertiary", "on_surface", "on_surface" }

local function around(i)
    local x, y, out = (i - 1) % W, (i - 1) // W, {}
    for dy = -1, 1 do
        for dx = -1, 1 do
            local a, b = x + dx, y + dy
            if (dx ~= 0 or dy ~= 0) and a >= 0 and b >= 0 and a < W and b < H then
                table.insert(out, b * W + a + 1)
            end
        end
    end
    return out
end
local function new()
    cells, state, took = {}, "new", 0
    for i = 1, W * H do
        cells[i] = { n = 0 }
    end
    render()
end
-- Mines are placed after the first click, away from it, so it is never a loss.
local function lay(first)
    local safe, spots = { [first] = true }, {}
    for _, j in ipairs(around(first)) do
        safe[j] = true
    end
    for i = 1, W * H do
        if not safe[i] then
            table.insert(spots, i)
        end
    end
    K.shuffle(spots)
    for k = 1, MINES do
        cells[spots[k]].mine = true
    end
    for i, c in ipairs(cells) do
        for _, j in ipairs(around(i)) do
            if cells[j].mine then
                c.n += 1
            end
        end
    end
    state, started = "play", os.time()
end
local function open(i)
    local queue = { i }
    while #queue > 0 do
        local j = table.remove(queue)
        local c = cells[j]
        if not c.open and not c.flag then
            c.open = true
            if c.mine then
                state = "lost"
            elseif c.n == 0 then
                for _, k in ipairs(around(j)) do
                    table.insert(queue, k)
                end
            end
        end
    end
end
local function click(i)
    if state == "lost" or state == "won" then
        return
    end
    local c = cells[i]
    if flagging and not c.open then
        c.flag = not c.flag
        return render()
    end
    if c.flag then
        return
    end
    if state == "new" then
        lay(i)
    end
    if c.open then
        local flags = 0
        for _, j in ipairs(around(i)) do
            if cells[j].flag then
                flags += 1
            end
        end
        if flags == c.n then
            for _, j in ipairs(around(i)) do
                open(j)
            end
        end
    else
        open(i)
    end
    if state == "play" then
        local left = 0
        for _, x in ipairs(cells) do
            if not x.open then
                left += 1
            end
        end
        if left == MINES then
            state, took = "won", os.time() - started
            local key = W .. "x" .. H
            store.data.best[key] = math.min(store.data.best[key] or math.huge, took)
            store.save()
        end
    end
    render()
end

function render()
    local nodes, flags = {}, 0
    for i, c in ipairs(cells) do
        if c.flag then
            flags += 1
        end
        local show = c.open or (state == "lost" and c.mine)
        nodes[i] = ui.column(
            {
                key = "m" .. i,
                width = 28,
                height = 28,
                radius = K.r(7),
                align = "center",
                justify = "center",
                fill = show and (c.mine and "error/0.35" or "on_surface/0.04") or K.alpha(K.accent, 0.22),
                onClick = function()
                    click(i)
                end,
            },
            {
                show and c.mine and K.glyph("bomb", 16, "error")
                    or c.flag and K.glyph("flag-filled", 14, "error")
                    or K.text(show and c.n > 0 and c.n or "", 14, INK[math.max(1, c.n)], "bold"),
            }
        )
    end
    local best = store.data.best[W .. "x" .. H]
    K.show(
        "bomb",
        state == "won" and "You won!" or state == "lost" and "Boom!" or "Minesweeper",
        {
            K.grid(nodes, W, 3),
            K.row(
                {
                    K.glyph("flag", 14, "error"),
                    K.text(MINES - flags, 13, "on_surface", "bold"),
                    K.space(),
                    K.glyph("clock", 14, K.muted),
                    K.note(K.hms(state == "play" and os.time() - started or took)),
                    best and K.note("best " .. K.hms(best)) or nil,
                },
                { gap = 5 }
            ),
        },
        {
            width = W * 31 - 3,
            right = {
                K.icon("flag", function()
                    flagging = not flagging
                    render()
                end, { variant = flagging and "primary" or "ghost" }),
                K.icon("refresh", new),
            },
        }
    )
end
new()
K.every(1, function()
    if state == "play" then
        took = os.time() - started
        render()
    end
end)
function update()
    K.tick()
end
