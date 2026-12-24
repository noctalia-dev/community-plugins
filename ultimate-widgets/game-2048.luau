--!nonstrict
local K = require("./lib/kit.luau")
local store = K.store("2048", { grid = {}, score = 0, best = 0, won = false })
local render, before

local function spawn(g)
    local free = {}
    for i = 1, 16 do
        if g[i] == 0 then
            table.insert(free, i)
        end
    end
    if #free > 0 then
        g[free[math.random(#free)]] = math.random(10) == 1 and 4 or 2
    end
end
local function new()
    local g = table.create(16, 0)
    spawn(g)
    spawn(g)
    store.data = { grid = g, score = 0, best = store.data.best, won = false }
    before = nil
    store.save()
    render()
end
-- The four cells of a line, in the direction the tiles slide.
local function line(dir, n)
    local out = {}
    for k = 0, 3 do
        local a = (dir == "right" or dir == "down") and 3 - k or k
        out[k + 1] = (dir == "left" or dir == "right") and n * 4 + a + 1 or a * 4 + n + 1
    end
    return out
end
local function slide(g, dir)
    local out, gained, moved = table.clone(g), 0, false
    for n = 0, 3 do
        local idx, tiles, merged = line(dir, n), {}, false
        for _, i in ipairs(idx) do
            local v = g[i]
            if v > 0 then
                if #tiles > 0 and tiles[#tiles] == v and not merged then
                    tiles[#tiles] = v * 2
                    gained += v * 2
                    merged = true
                else
                    table.insert(tiles, v)
                    merged = false
                end
            end
        end
        for k, i in ipairs(idx) do
            local v = tiles[k] or 0
            if v ~= g[i] then
                moved = true
            end
            out[i] = v
        end
    end
    return out, gained, moved
end
local function over(g)
    for _, d in ipairs({ "left", "right", "up", "down" }) do
        if select(3, slide(g, d)) then
            return false
        end
    end
    return true
end
local function move(dir)
    local d = store.data
    local g, gained, moved = slide(d.grid, dir)
    if not moved then
        return
    end
    before = { grid = d.grid, score = d.score }
    spawn(g)
    d.grid, d.score = g, d.score + gained
    d.best = math.max(d.best, d.score)
    store.save()
    render()
end

function render()
    local d = store.data
    local cells = {}
    for i, v in ipairs(d.grid) do
        local p = v > 0 and math.log(v, 2) or 0
        local fill = v == 0 and "on_surface/0.05"
            or p <= 4 and K.alpha(K.accent, 0.14 + p * 0.15)
            or p <= 7 and K.accent
            or p <= 10 and "tertiary"
            or "error"
        local ink = v == 0 and K.muted
            or p <= 3 and "on_surface"
            or K.on(p <= 7 and K.accent or p <= 10 and "tertiary" or "error")
        cells[i] = ui.column(
            {
                key = "c" .. i,
                width = 58,
                height = 58,
                radius = K.r(12),
                align = "center",
                justify = "center",
                fill = fill,
            },
            { K.text(v > 0 and v or "", v >= 1000 and 17 or 22, ink, "heavy") }
        )
    end
    local lost = over(d.grid)
    local function key(glyph, dir)
        return K.icon(glyph, function()
            move(dir)
        end, { variant = "secondary", width = 46, height = 36, glyphSize = 18 })
    end
    K.show(
        "grid-4x4",
        lost and "Game over" or "2048",
        {
            K.grid(cells, 4, 6),
            lost and K.btn("Play again", new, { variant = "primary" }) or K.row(
                {
                    key("arrow-left", "left"),
                    key("arrow-down", "down"),
                    key("arrow-up", "up"),
                    key("arrow-right", "right"),
                },
                { justify = "space_between" }
            ),
            K.row({
                K.note("Best " .. K.comma(d.best)),
                K.space(),
                K.icon("arrow-back-up", function()
                    if before then
                        d.grid, d.score = before.grid, before.score
                        before = nil
                        store.save()
                        render()
                    end
                end, { enabled = before ~= nil }),
                K.icon("refresh", new),
            }),
        },
        { width = 250, right = { K.badge(K.comma(d.score)) } }
    )
end
store.changed = function()
    before = nil
    render()
end
if #store.data.grid ~= 16 then
    new()
else
    render()
end
