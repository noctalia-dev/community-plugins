--!nonstrict

local function parseLrc(lyrics)
    local result = {}
    local offset = tonumber(lyrics:match("%[offset:([+-]?%d+)%]")) or 0
    for row in lyrics:gmatch("[^\r\n]+") do
        local timestamps = {}
        local minutes, seconds, words = row:match("^%[(%d+):(%d+%.?%d*)%](.*)$")
        while minutes do
            table.insert(timestamps, (tonumber(minutes) * 60 + tonumber(seconds)) * 1000 - offset)
            local nextMinutes, nextSeconds, remainder = words:match("^%[(%d+):(%d+%.?%d*)%](.*)$")
            if not nextMinutes then break end
            minutes, seconds, words = nextMinutes, nextSeconds, remainder
        end
        for _, time in ipairs(timestamps) do
            table.insert(result, { time = time, text = words:match("^%s*(.-)%s*$") })
        end
    end
    table.sort(result, function(a, b) return a.time < b.time end)
    return result
end

local function normalizedName(text)
    return type(text) == "string" and text:lower():gsub("[%s%p]+", "") or ""
end

local function maskedWordCount(lines)
    local count = 0
    for _, line in ipairs(lines) do
        local text = line.text:gsub("•", "*"):gsub("█", "*"):gsub("■", "*")
        for token in text:gmatch("%S+") do
            local word = token:gsub("^[%(%[%{\"']+", ""):gsub("[%s%.,!?;:%)%]%}\"']+$", "")
            if word:find("[%a\128-\255][*#]+[%a\128-\255]")
                or word:find("[%a\128-\255][*#][*#]+$")
                or word:find("^[*#][*#]+[%a\128-\255]")
                or (word:match("^[*#][*#][*#]+$") and text:find("[%a\128-\255]")) then
                count = count + 1
            end
        end
    end
    return count
end

local function searchResults(results, duration, player)
    local best, bestScore, bestDuration
    local plain, plainScore
    local title = normalizedName(player.title)
    local artist = normalizedName((player.artists or {})[1])
    local album = normalizedName(player.album)
    for _, entry in ipairs(type(results) == "table" and results or {}) do
        local candidateDuration = tonumber(entry.duration)
        local difference = duration == 0 and 0 or math.abs((candidateDuration or 0) - duration)
        local score = difference
        if title ~= "" and title ~= normalizedName(entry.trackName) then score = score + 6 end
        if artist ~= "" and artist ~= normalizedName(entry.artistName) then score = score + 2 end
        if album ~= "" and album ~= normalizedName(entry.albumName) then score = score + 1.5 end
        if type(entry.plainLyrics) == "string" and entry.plainLyrics:find("%S")
            and title == normalizedName(entry.trackName) and artist == normalizedName(entry.artistName)
            and (not candidateDuration or difference <= 5) and (not plainScore or score < plainScore) then
            local lines = {}
            for row in entry.plainLyrics:gmatch("[^\r\n]+") do
                local text = row:match("^%s*(.-)%s*$")
                if text ~= "" then table.insert(lines, { text = text }) end
            end
            if #lines > 0 then plain, plainScore = lines, score end
        end
        if type(entry.syncedLyrics) == "string" and entry.syncedLyrics ~= "" and difference <= 5 then
            local lines = parseLrc(entry.syncedLyrics)
            if maskedWordCount(lines) > 0 then score = score + 9 end
            if #lines > 0 and (not bestScore or score < bestScore) then
                best, bestScore, bestDuration = lines, score, candidateDuration
            end
        end
    end
    return best or {}, bestDuration, plain
end

local ignoredPunctuation = {
    [0x00a0] = true, [0x00ab] = true, [0x00bb] = true, [0x2013] = true, [0x2014] = true,
    [0x2018] = true, [0x2019] = true, [0x201c] = true, [0x201d] = true, [0x2026] = true,
}

local function timingText(text)
    local letters, starts, ends = {}, {}, {}
    for offset, codepoint in utf8.codes(text) do
        local spelling = utf8.char(codepoint)
        if not ignoredPunctuation[codepoint] and not spelling:match("^[%s%p]$") then
            table.insert(letters, spelling:lower())
            for byte = 1, #spelling do
                table.insert(starts, offset)
                table.insert(ends, offset + #spelling - 1)
            end
        end
    end
    return table.concat(letters), starts, ends
end

local function wordTimedResults(result)
    local found = {}
    if type(result) ~= "table" or type(result.lyrics) ~= "table" then return found end
    for _, row in ipairs(result.lyrics) do
        if type(row.time) == "number" and type(row.text) == "string" then
            local finish = type(row.duration) == "number" and row.duration > 0
                and row.time + row.duration or nil
            local segments = {}
            local cursor = 1
            local clean, starts, ends = timingText(row.text)
            for _, item in ipairs(type(row.syllabus) == "table" and row.syllabus or {}) do
                if type(item.text) == "string" and type(item.time) == "number"
                    and type(item.duration) == "number" and item.duration > 0
                then
                    local text = timingText(item.text)
                    local last = cursor + #text - 1
                    if text ~= "" and clean:sub(cursor, last) == text then
                        table.insert(segments, {
                            first = starts[cursor], last = ends[last], startMs = item.time, endMs = item.time + item.duration,
                        })
                        cursor = last + 1
                    end
                end
            end
            if cursor <= #clean then segments = {} end
            local start = row.time
            if segments[1] and math.abs(segments[1].startMs - start) <= 1500 then
                start = segments[1].startMs
            end
            table.insert(found, { time = start, text = row.text, finish = finish, segments = segments })
        end
    end
    table.sort(found, function(a, b) return a.time < b.time end)
    local metadata = type(result.metadata) == "table" and result.metadata or {}
    local rawDuration = metadata.totalDuration
    if type(rawDuration) == "string" then
        local hours, minutes, seconds = rawDuration:match("^(%d+):(%d+):(%d+%.?%d*)$")
        if not hours then
            minutes, seconds = rawDuration:match("^(%d+):(%d+%.?%d*)$")
        end
        if minutes then
            return found, (tonumber(hours) or 0) * 3600 + tonumber(minutes) * 60 + tonumber(seconds)
        end
    end
    return found
end

local function hasUsableLyrics(found, duration)
    local first, last, count = nil, nil, 0
    for _, line in ipairs(found) do
        if line.text:find("%S") then
            first = first or line.time
            last = line.finish or line.time
            count = count + 1
        end
    end
    if not first then return false end
    local span = last - first
    if duration <= 0 then return count >= 4 and span >= 12000 end

    local length = duration * 1000
    if first >= length or last > length + 5000 then return false end
    -- Some backends return only a fragment from the end of the recording.
    if length >= 60000 and (count < 4 or span < length * 0.25) then return false end
    return first < length * 0.6 or span >= length * 0.3
end

local function sources(player)
    local encode = noctalia.string.urlEncode
    local artist = (player.artists or {})[1] or ""
    local duration = (player.lengthMs or 0) / 1000
    local title, artistName = encode(player.title), encode(artist)
    local muxQuery = "?title=" .. title .. "&artist=" .. artistName
    if duration > 0 then muxQuery = muxQuery .. "&duration=" .. tostring(math.floor(duration + 0.5)) end
    return {
        { url = "https://api.lrcmux.dev/compat/kpoe/v2/lyrics/get" .. muxQuery, parse = wordTimedResults },
        { url = "https://lrclib.net/api/search?track_name=" .. title .. "&artist_name=" .. artistName,
            parse = function(results) return searchResults(results, duration, player) end },
    }, duration
end

return { sources = sources, hasUsableLyrics = hasUsableLyrics, maskedWordCount = maskedWordCount }
