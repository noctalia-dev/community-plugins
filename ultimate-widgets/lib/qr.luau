--!nonstrict
-- QR code encoder: byte mode, error correction level L, versions 1 to 10 (271 bytes).
-- Returns rows of booleans (true is dark) and the size, or nil and a message.
-- A large code takes longer than one callback may run, so `pause` is called between
-- steps: pass coroutine.yield and resume it from update().
local EXP, LOG = {}, {}
do
    local x = 1
    for i = 0, 254 do
        EXP[i], LOG[x] = x, i
        x *= 2
        if x > 255 then
            x = bit32.bxor(x, 0x11D)
        end
    end
end
local function mul(a, b)
    return (a == 0 or b == 0) and 0 or EXP[(LOG[a] + LOG[b]) % 255]
end

-- version = { error codewords per block, { blocks, data codewords per block }... , alignment centers }
local V = {
    { 7, { { 1, 19 } }, {} },
    { 10, { { 1, 34 } }, { 6, 18 } },
    { 15, { { 1, 55 } }, { 6, 22 } },
    { 20, { { 1, 80 } }, { 6, 26 } },
    { 26, { { 1, 108 } }, { 6, 30 } },
    { 18, { { 2, 68 } }, { 6, 34 } },
    { 20, { { 2, 78 } }, { 6, 22, 38 } },
    { 24, { { 2, 97 } }, { 6, 24, 42 } },
    { 30, { { 2, 116 } }, { 6, 26, 46 } },
    { 18, { { 2, 68 }, { 2, 69 } }, { 6, 28, 50 } },
}

local function remainder(data, n, pause)
    local gen = { 1 }
    for i = 0, n - 1 do
        local nxt = table.create(#gen + 1, 0)
        for j, g in ipairs(gen) do
            nxt[j] = bit32.bxor(nxt[j], g)
            nxt[j + 1] = bit32.bxor(nxt[j + 1], mul(g, EXP[i]))
        end
        gen = nxt
    end
    local r = table.create(n, 0)
    for k, d in ipairs(data) do
        if k % 24 == 0 then
            pause()
        end
        local f = bit32.bxor(d, r[1])
        for i = 1, n - 1 do
            r[i] = bit32.bxor(r[i + 1], mul(gen[i + 1], f))
        end
        r[n] = mul(gen[n + 1], f)
    end
    return r
end

local function bch(value, poly, bits)
    local v = bit32.lshift(value, bits)
    local top = 32 - bit32.countlz(poly)
    while 32 - bit32.countlz(v) >= top do
        v = bit32.bxor(v, bit32.lshift(poly, 32 - bit32.countlz(v) - top))
    end
    return bit32.bor(bit32.lshift(value, bits), v)
end

return function(text, pause)
    local version, total
    for i, v in ipairs(V) do
        total = 0
        for _, g in ipairs(v[2]) do
            total += g[1] * g[2]
        end
        if #text <= total - (i >= 10 and 3 or 2) then
            version = i
            break
        end
    end
    if not version then
        return nil, "Too long for a QR code here (271 characters at most)"
    end

    -- Data: mode 0100, length, bytes, terminator 0000. The 4-bit mode shifts everything by
    -- half a byte, so each codeword is the low half of one byte and the high half of the next.
    local raw = version >= 10 and { #text // 256, #text % 256 } or { #text }
    for i = 1, #text do
        table.insert(raw, (string.byte(text, i)))
    end
    local words, carry = {}, 4
    for _, b in ipairs(raw) do
        table.insert(words, carry * 16 + b // 16)
        carry = b % 16
    end
    table.insert(words, carry * 16)
    local pad = 0xEC
    while #words < total do
        table.insert(words, pad)
        pad = bit32.bxor(pad, 0xEC, 0x11)
    end

    -- Split into blocks, add error correction, interleave.
    local ecc, blocks, at = V[version][1], {}, 1
    for _, g in ipairs(V[version][2]) do
        for _ = 1, g[1] do
            local d = table.move(words, at, at + g[2] - 1, 1, {})
            at += g[2]
            table.insert(blocks, { d = d, e = remainder(d, ecc, pause) })
        end
    end
    local out = {}
    for i = 1, #blocks[#blocks].d do
        for _, b in ipairs(blocks) do
            if b.d[i] then
                table.insert(out, b.d[i])
            end
        end
    end
    for i = 1, ecc do
        for _, b in ipairs(blocks) do
            table.insert(out, b.e[i])
        end
    end

    pause()
    local n = version * 4 + 17
    local m, fixed = {}, {}
    for y = 0, n - 1 do
        m[y], fixed[y] = {}, {}
    end
    local function set(x, y, dark)
        if x >= 0 and y >= 0 and x < n and y < n then
            m[y][x], fixed[y][x] = dark, true
        end
    end
    for i = 0, n - 1 do
        set(i, 6, i % 2 == 0)
        set(6, i, i % 2 == 0)
    end
    for _, c in ipairs({ { 3, 3 }, { n - 4, 3 }, { 3, n - 4 } }) do
        for dy = -4, 4 do
            for dx = -4, 4 do
                local r = math.max(math.abs(dx), math.abs(dy))
                set(c[1] + dx, c[2] + dy, r ~= 2 and r ~= 4)
            end
        end
    end
    local al = V[version][3]
    for i, y in ipairs(al) do
        for j, x in ipairs(al) do
            local corner = (i == 1 and j == 1) or (i == 1 and j == #al) or (i == #al and j == 1)
            if not corner then
                for dy = -2, 2 do
                    for dx = -2, 2 do
                        set(x + dx, y + dy, math.max(math.abs(dx), math.abs(dy)) ~= 1)
                    end
                end
            end
        end
    end
    -- Format: level L (01), mask 0. The same 15 bits are written twice.
    local f = bit32.bxor(bch(8, 0x537, 10), 0x5412)
    local function bit(v, i)
        return bit32.extract(v, i) == 1
    end
    for i = 0, 5 do
        set(8, i, bit(f, i))
    end
    set(8, 7, bit(f, 6))
    set(8, 8, bit(f, 7))
    set(7, 8, bit(f, 8))
    for i = 9, 14 do
        set(14 - i, 8, bit(f, i))
    end
    for i = 0, 7 do
        set(n - 1 - i, 8, bit(f, i))
    end
    for i = 8, 14 do
        set(8, n - 15 + i, bit(f, i))
    end
    set(8, n - 8, true)
    if version >= 7 then
        local v = bch(version, 0x1F25, 12)
        for i = 0, 17 do
            local a, b = n - 11 + i % 3, i // 3
            set(a, b, bit(v, i))
            set(b, a, bit(v, i))
        end
    end

    pause()
    -- Data, in a zigzag from the bottom right, with mask 0 applied.
    local index, last, up, x = 0, #out * 8, true, n - 1
    while x >= 1 do
        if x == 6 then
            x = 5
        end
        for k = 0, n - 1 do
            local y = up and n - 1 - k or k
            for j = 0, 1 do
                local cx = x - j
                if not fixed[y][cx] then
                    local dark = index < last and bit32.extract(out[index // 8 + 1], 7 - index % 8) == 1
                    index += 1
                    if (cx + y) % 2 == 0 then
                        dark = not dark
                    end
                    m[y][cx] = dark
                end
            end
        end
        up = not up
        x -= 2
        if x % 8 < 2 then
            pause()
        end
    end
    return m, n
end
