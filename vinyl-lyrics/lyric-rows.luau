--!nonstrict

local function glyphWidth(code)
    if code == 32 or code == 9 then return 4 end
    if code >= 0x2e80 then return 15 end
    if code == 77 or code == 87 or (code >= 0x410 and code <= 0x42f) then return 11 end
    if code >= 65 and code <= 90 then return 10 end
    if code == 105 or code == 108 or code == 46 or code == 44 then return 5 end
    return 8
end

local function wrap(lines, limit)
    local rows, firstRow = {}, {}
    for index, line in ipairs(lines) do
        local glyphs = {}
        for offset, code in utf8.codes(line.text) do
            table.insert(glyphs, {
                offset = offset, width = glyphWidth(code), gap = code == 32 or code == 9 or code == 10 or code == 13,
            })
        end
        firstRow[index] = #rows + 1
        local start = 1
        while start <= #glyphs do
            local finish, lastGap, width = start, nil, 0
            while finish <= #glyphs do
                local glyph = glyphs[finish]
                if width + glyph.width > limit and finish > start then break end
                width = width + glyph.width
                if glyph.gap then lastGap = finish end
                finish = finish + 1
            end
            if finish <= #glyphs and not glyphs[finish].gap and lastGap and lastGap > start then
                finish = lastGap
            end
            local last = finish - 1
            while last >= start and glyphs[last].gap do last = last - 1 end
            if last >= start then
                local firstByte = glyphs[start].offset
                local lastByte = glyphs[last + 1] and glyphs[last + 1].offset - 1 or #line.text
                table.insert(rows, {
                    source = index, first = firstByte, last = lastByte,
                    text = line.text:sub(firstByte, lastByte),
                })
            end
            start = finish
            while glyphs[start] and glyphs[start].gap do start = start + 1 end
        end
    end
    return rows, firstRow
end

local function head(ranges, progress)
    local index = math.min(math.floor(progress) * 2 + 1, #ranges - 1)
    local fraction = math.min(1, progress - (index - 1) / 2)
    return ranges[index] + math.floor((ranges[index + 1] - ranges[index]) * fraction)
end

local function rowFill(row, ranges, progress)
    local localRanges, localProgress = {}, 0
    for index = 1, #ranges, 2 do
        local first, last = ranges[index], ranges[index + 1]
        local start, finish = math.max(row.first, first), math.min(row.last, last)
        if start <= finish then
            table.insert(localRanges, start - row.first + 1)
            table.insert(localRanges, finish - row.first + 1)
            local fraction = math.max(0, math.min(1, progress - (index - 1) / 2))
            local split = first + fraction * (last - first + 1)
            localProgress = localProgress + math.max(0, math.min(1, (split - start) / (finish - start + 1)))
        end
    end
    return localRanges, localProgress
end

return { wrap = wrap, head = head, rowFill = rowFill }
