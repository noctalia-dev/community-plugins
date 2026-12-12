--!nonstrict

local track = require("./track.luau")
local progress = require("./progress.luau")
local lyricRows = require("./lyric-rows.luau")
local playbackModes = require("./playback-modes.luau")
local earbuds = require("./earbuds.luau")
local capsule = track.capsule
local rowHeight = capsule.rowHeight
local scrollMs = 640
local manualScrollTimeoutMs = 5000
local focusMs = 500
local offsetRequest = 0

local function media(action)
    return function()
        noctalia.runAsync({ "/usr/bin/noctalia", "msg", "media", action }, function(result)
            if result and result.exitCode ~= 0 then
                noctalia.notifyError("Vinyl Lyrics", noctalia.tr("ui.media_failed"))
            end
        end)
    end
end

local function stamp(milliseconds)
    local seconds = math.floor(math.max(0, milliseconds) / 1000)
    return string.format("%d:%02d", math.floor(seconds / 60), seconds % 60)
end

local function timeLabel(text)
    return ui.column({
        width = 29, minWidth = 29, height = 22, align = "center", justify = "center",
    }, {
        ui.label({
            text = text, fontSize = 11, color = "on_surface_variant",
            textAlign = "center", baseline = "inkCentered", translateY = 5,
        }),
    })
end

local function scrollPosition(cursor, now)
    local fraction = (now - cursor.startedAt) / (cursor.scrollDuration or scrollMs)
    local eased = track.glide(fraction)
    if cursor.wheelMotion then
        eased = 1 - (1 - math.max(0, math.min(1, fraction))) ^ 3
    end
    return cursor.from + (cursor.target - cursor.from) * eased
end

local function rgb(role)
    local value = noctalia.getColor(role) or ""
    local red, green, blue = value:match("^#(%x%x)(%x%x)(%x%x)")
    if red then return { tonumber(red, 16), tonumber(green, 16), tonumber(blue, 16) } end
end

local function tint(base, accent, amount, fallback)
    if amount <= 0 then return fallback end
    if not base or not accent then return "primary" end
    return string.format("#%02x%02x%02x",
        math.floor(base[1] + (accent[1] - base[1]) * amount + 0.5),
        math.floor(base[2] + (accent[2] - base[2]) * amount + 0.5),
        math.floor(base[3] + (accent[3] - base[3]) * amount + 0.5))
end

local function lyricFill(line, following, position, length)
    if line.segments and #line.segments > 0 then
        local ranges = {}
        local progress = #line.segments
        for index, segment in ipairs(line.segments) do
            table.insert(ranges, segment.first)
            table.insert(ranges, segment.last)
            if position < segment.endMs and progress == #line.segments then
                local fraction = (position - segment.startMs) / (segment.endMs - segment.startMs)
                progress = index - 1 + math.max(0, math.min(1, fraction))
            end
        end
        return ranges, progress
    end
    local finish = line.finish or (following and following.time)
        or (length > line.time and math.min(length, line.time + 4000) or line.time + 4000)
    local progress = (position - line.time) / math.max(1, finish - line.time)
    return { 1, #line.text }, math.max(0, math.min(1, progress))
end

local function lyricsViewport(song, position, length, cursor, now)
    local lines = song.lines or {}
    local plain = song.lyricsStatus == "plain"
    local visibleRows = capsule.lyricRows
    local height = visibleRows * rowHeight
    if #lines == 0 then
        local text = (song.lyricsStatus == "loading" or song.lyricsStatus == "deferred") and noctalia.tr("ui.lyrics_loading") or noctalia.tr("ui.lyrics_missing")
        local empty = {
            ui.label({ text = text, color = "on_surface_variant", fontSize = 14, maxLines = 2 }),
        }
        if song.key and song.lyricsStatus == "missing" then
            table.insert(empty, ui.button({
                text = noctalia.tr("ui.lyrics_retry"), variant = "outline", height = 28, fontSize = 11,
                onClick = function()
                    noctalia.state.set("vinylRetryLyricsRequest", { key = song.key, at = noctalia.nowMs() })
                end,
            }))
        end
        return ui.column({ height = height, gap = 9, justify = "center", align = "center" }, empty)
    end

    if cursor.lineCount ~= #lines or cursor.plainLyrics ~= plain then
        cursor.plainLyrics = plain
        cursor.lineCount = #lines
        cursor.rows, cursor.firstRow = lyricRows.wrap(lines, track.capsule.expandedWidth - 118)
        cursor.target, cursor.manualTarget = nil, nil
        cursor.windowFirst, cursor.windowLast = nil, nil
    end
    local source = plain and 0 or track.currentLine(lines, position)
    local active = 0
    local ranges, fillProgress
    if source > 0 then
        ranges, fillProgress = lyricFill(lines[source], lines[source + 1], position, length)
        local head = lyricRows.head(ranges, fillProgress)
        local firstActive = cursor.firstRow[source]
        local currentPart = firstActive
        while cursor.rows[currentPart + 1] and cursor.rows[currentPart + 1].source == source
            and cursor.rows[currentPart + 1].first <= head do
            currentPart = currentPart + 1
        end
        -- Small wrapped groups stay together. Follow the sung part only when it would leave the viewport.
        active = math.max(firstActive, currentPart - (visibleRows - 4))
    end
    if not plain and cursor.manualTarget and now >= cursor.manualScrollUntil then
        cursor.manualTarget = nil
    end
    local target = cursor.manualTarget or (plain and 1 or math.max(1, active) - 3)
    local newSeek = cursor.seek and cursor.seek ~= cursor.lastAnimatedSeek
    cursor.lastAnimatedSeek = cursor.seek
    -- Playback can advance several lines during a long scroll. Keep its destination
    -- until it lands unless the user scrolls or seeks again.
    local holdDestination = cursor.longScroll and now < cursor.startedAt + cursor.scrollDuration
        and not cursor.manualTarget and not newSeek
    if cursor.target == nil then
        cursor.from, cursor.target, cursor.startedAt = target, target, now
        cursor.longScroll = false
    elseif cursor.target ~= target and not holdDestination then
        local previous = scrollPosition(cursor, now)
        local distance = math.abs(previous - target)
        cursor.from, cursor.target, cursor.startedAt = previous, target, now
        cursor.wheelMotion = cursor.manualTarget ~= nil
        cursor.longScroll = not cursor.wheelMotion and (newSeek or distance > visibleRows)
        cursor.scrollDuration = cursor.wheelMotion and 260 or math.min(1400, scrollMs + math.max(0, distance - 8) * 9)
    end
    if cursor.source ~= source then
        cursor.previousSource, cursor.source, cursor.focusAt = cursor.source, source, now
    end
    local focus = track.glide((now - cursor.focusAt) / focusMs)
    local offset = scrollPosition(cursor, now)
    local firstNeeded = math.floor(offset)
    local lastNeeded = math.ceil(offset) + visibleRows - 1
    if not cursor.windowFirst or firstNeeded < cursor.windowFirst or lastNeeded > cursor.windowLast
        or firstNeeded > cursor.windowFirst + visibleRows then
        cursor.windowFirst, cursor.windowLast = firstNeeded - 2, lastNeeded + 3
    end
    local first = cursor.windowFirst
    local rows = {}
    local last = cursor.windowLast
    local foreground, muted, accent = rgb("on_surface"), rgb("on_surface_variant"), rgb("primary")
    local surface = rgb("surface")
    local brighterAccent = accent
    if accent and surface and (surface[1] + surface[2] + surface[3]) / 3 < 128 then
        local low, high = math.min(table.unpack(accent)), math.max(table.unpack(accent))
        local range = high - low
        if range >= 8 then
            brighterAccent = {}
            for index, value in ipairs(accent) do
                brighterAccent[index] = 120 + 135 * (value - low) / range
            end
        else
            brighterAccent = { 255, 255, 255 }
        end
    end
    local activeColor = tint(foreground, accent, 0.10 * focus, "on_surface")
    local sungColor = tint(foreground, brighterAccent, 1, "on_surface")
    local previousColor = tint(muted, accent, 1 - focus, "on_surface_variant")
    for index = first, last do
        local row = cursor.rows[index]
        local label
        local seek
        if row then
            local current = row.source == source
            local color = "on_surface"
            local localRanges, localProgress = { 1, #row.text }, 0
            if current then
                color = activeColor
                localRanges, localProgress = lyricRows.rowFill(row, ranges, fillProgress)
            elseif row.source == cursor.previousSource then
                color = previousColor
            elseif row.source < source then
                color = "on_surface_variant"
            end
            label = ui.fillLabel({
                text = row.text, maxWidth = track.capsule.expandedWidth - 68, baseline = "inkCentered",
                fontSize = 14, fontWeight = "medium", color = color, textAlign = "center",
                fillColor = sungColor, fillRanges = localRanges, fillProgress = localProgress,
            })
            if not plain and length > 0 then
                local line = lines[row.source]
                local timestamp = line.time
                for _, segment in ipairs(line.segments or {}) do
                    if segment.last >= row.first then
                        timestamp = segment.startMs
                        break
                    end
                end
                seek = function()
                    progress.seek(cursor, song.key, timestamp - (tonumber(song.lyricOffset) or 0))
                end
            end
        end
        table.insert(rows, ui.column({
            key = tostring(index), height = rowHeight, minHeight = rowHeight,
            justify = "center", align = "center", paddingH = 8,
            onClick = seek,
        }, label and { label } or {}))
    end

    local tree = ui.column({
        height = #rows * rowHeight, minHeight = #rows * rowHeight,
        translateY = (first - offset) * rowHeight,
    }, rows)
    local textViewport = ui.column({
        flexGrow = 1, height = height, minHeight = height, clip = true, justify = "start",
    }, { tree })
    local scrollbar = ui.column({ width = 4, minWidth = 4, height = height }, {})
    if cursor.manualTarget and now < cursor.manualScrollUntil and #cursor.rows > visibleRows then
        local thumbHeight = math.max(16, height * visibleRows / #cursor.rows)
        local fraction = math.max(0, math.min(1, (offset - 1) / (#cursor.rows - visibleRows)))
        scrollbar = ui.column({
            width = 4, minWidth = 4, height = height, justify = "start", radius = 2,
            fill = "outline_variant/0.55",
        }, {
            ui.column({
                width = 4, height = thumbHeight, minHeight = thumbHeight,
                translateY = (height - thumbHeight) * fraction, radius = 2, fill = "primary/0.85",
            }, {}),
        })
    end
    return ui.row({ height = height, minHeight = height, gap = 3, align = "start" }, {
        ui.column({ width = 4, minWidth = 4, height = height }, {}),
        textViewport,
        scrollbar,
    })
end

local function adjustLyricOffset(song, delta)
    return function()
        offsetRequest = offsetRequest + 1
        noctalia.state.set("vinylLyricOffsetRequest", {
            key = song.key, delta = delta, nonce = offsetRequest .. ":" .. noctalia.nowMs(),
        })
    end
end

local function lyricTimingControls(song, cursor)
    local offset = tonumber(song.lyricOffset) or 0
    local buttons = {
        ui.button({
            glyph = "minus", width = 25, height = 22, glyphSize = 12, variant = "ghost",
            tooltip = noctalia.tr("ui.lyrics_later"), onClick = adjustLyricOffset(song, -100),
        }),
        ui.label({
            text = string.format(noctalia.tr("ui.lyrics_offset"), offset == 0 and "0" or string.format("%+d", offset)),
            fontSize = 10, fontWeight = "bold", color = offset == 0 and "on_surface_variant" or "primary",
        }),
        ui.button({
            glyph = "plus", width = 25, height = 22, glyphSize = 12, variant = "ghost",
            tooltip = noctalia.tr("ui.lyrics_earlier"), onClick = adjustLyricOffset(song, 100),
        }),
    }
    if offset ~= 0 then
        table.insert(buttons, ui.button({
            glyph = "restore", width = 25, height = 22, glyphSize = 13, variant = "outline",
            tooltip = noctalia.tr("ui.lyrics_reset"), onClick = adjustLyricOffset(song, 0),
        }))
    end
    if cursor.manualTarget then
        table.insert(buttons, ui.button({
            text = noctalia.tr("ui.lyrics_follow"), height = 22, fontSize = 10, variant = "outline",
            onClick = function()
                cursor.manualTarget = nil
                if cursor.wake then cursor.wake() end
            end,
        }))
    end
    return ui.row({ height = 24, gap = 4, align = "center", justify = "center" }, buttons)
end

local function lyricsFooter(song, hasLyrics, cursor)
    local details
    if song.lyricsStatus == "plain" then
        details = { ui.label({
            text = noctalia.tr("ui.lyrics_plain"), fontSize = 10,
            color = "on_surface_variant", textAlign = "center",
        }) }
    elseif hasLyrics then
        details = { lyricTimingControls(song, cursor) }
    end
    return ui.row({ height = 24, gap = 4, align = "center" }, {
        ui.column({ width = 25 }, {}),
        ui.column({ flexGrow = 1, height = 24, align = "center", justify = "center" }, details or {}),
        ui.button({
            glyph = "history", width = 25, height = 22, glyphSize = 14, variant = "ghost",
            tooltip = noctalia.tr("ui.history"),
            onClick = function() noctalia.state.set("vinylHistoryToggle", noctalia.nowMs()) end,
        }),
    })
end

local function historyContent(history, close, motion)
    local contents = {
        ui.row({ height = 22, gap = 4, align = "center" }, {
            ui.label({ text = noctalia.tr("ui.history"), flexGrow = 1, fontSize = 12, fontWeight = "bold" }),
            ui.button({ glyph = "x", width = 24, height = 22, glyphSize = 13, variant = "ghost",
                tooltip = noctalia.tr("ui.history_close"), onClick = close }),
        }),
    }
    local dataDir = #history > 0 and noctalia.pluginDataDir()
    local compact = capsule.lyricRows == 6
    local titleHeight = math.min(15, capsule.lyricRows + 7)
    local artistHeight = math.min(13, 10 + math.floor((capsule.lyricRows - 6) * 1.5))
    local entryHeight = titleHeight + artistHeight
    local entryGap = 2
    local coverSize = entryHeight - 3
    local entries = {}
    for index, entry in ipairs(history) do
        local cover = dataDir and entry.cover and ui.image({
            key = entry.cover, path = dataDir .. "/" .. entry.cover, width = coverSize, height = coverSize,
            fit = "cover", radius = coverSize / 2, border = "primary/0.75", borderWidth = 1,
        }) or ui.column({
            width = coverSize, height = coverSize, radius = coverSize / 2, fill = "surface_container_high",
            align = "center", justify = "center",
        }, { ui.glyph({ name = "music", size = 12, color = "on_surface_variant" }) })
        table.insert(entries, ui.row({
            key = "history-track-" .. index, height = entryHeight, minHeight = entryHeight,
            paddingH = 6, gap = 8, align = "center",
            opacity = index == 1 and motion or 1,
            translateX = index == 1 and (1 - motion) * 22 or 0,
            translateY = index == 1 and 0 or (motion - 1) * (entryHeight + entryGap),
        }, {
            ui.column({ flexGrow = 1, height = entryHeight, gap = 0, justify = "center" }, {
                ui.label({ text = entry.title, height = titleHeight, fontSize = compact and 11 or 12,
                    baseline = "inkCentered", fontWeight = "bold", maxLines = 1, maxWidth = 252 }),
                ui.label({ text = entry.artist, height = artistHeight, fontSize = compact and 8 or 9,
                    baseline = "inkCentered", translateY = -1, color = "on_surface_variant", maxLines = 1, maxWidth = 252 }),
            }),
            cover,
        }))
        table.insert(entries, ui.row({
            height = entryGap, minHeight = entryGap, paddingH = 6, align = "center",
            opacity = motion,
        }, {
            ui.column({ width = 260, height = 2, minHeight = 2, fill = "outline_variant/0.28" }, {}),
        }))
    end
    if #history > 0 then
        local height = #history * (entryHeight + entryGap) + 1
        table.insert(contents, ui.column({
            height = height, minHeight = height, gap = 0, clip = motion < 1, justify = "start",
        }, entries))
    else
        table.insert(contents, ui.label({ text = noctalia.tr("ui.history_empty"), fontSize = 11, color = "on_surface_variant" }))
    end
    return contents
end

local function draw(song, player, cursor, now, history, closeHistory, historyMotion)
    local sameTrack = track.key(player) ~= nil and track.key(player) == song.key
    local position = sameTrack and player.positionMs or 0
    local length = sameTrack and player.lengthMs or 0
    local playing = sameTrack and player.status == "Playing"
    local lyricPosition = position
    if playing and not cursor.seek and cursor.lyricPosition
        and position < cursor.lyricPosition and cursor.lyricPosition - position < 300 then
        lyricPosition = cursor.lyricPosition
    end
    cursor.lyricPosition = lyricPosition
    if cursor.seek and cursor.seek.key == song.key then
        lyricPosition = cursor.seek.target
    end
    local offset = tonumber(song.lyricOffset) or 0
    local hasLyrics = #(song.lines or {}) > 0
    cursor.playingLyrics = not history and playing and hasLyrics and song.lyricsStatus ~= "plain"
    local lyricContent
    if history then
        lyricContent = historyContent(history, closeHistory, historyMotion or 1)
    else
        lyricContent = { lyricsViewport(song, math.max(0, lyricPosition + offset), length, cursor, now) }
    end
    if not history then table.insert(lyricContent, lyricsFooter(song, hasLyrics, cursor)) end
    local modes = playbackModes.read(sameTrack and player or nil, now)
    local loopStatus = modes and modes.LoopStatus.value
    local shuffle = modes and modes.Shuffle.value

    return ui.column({
        width = track.capsule.expandedWidth, height = track.capsule.playerHeight, minHeight = track.capsule.playerHeight,
        gap = 7, padding = 12, justify = "start", radius = 18, fill = "surface/0.93",
        border = "outline_variant/0.60", borderWidth = 1,
    }, {
        ui.row({
            width = track.capsule.expandedWidth - 24, height = 22, align = "center", justify = "start", gap = 4,
        }, {
            timeLabel(stamp(position)),
            progress.draw(position, length, player, cursor, now),
            timeLabel(length > 0 and stamp(length) or "—"),
        }),
        ui.row({
            height = 44, align = "center", justify = "center", gap = 11,
            radius = 14, fill = "surface_container/0.86",
        }, {
            ui.button({
                glyph = loopStatus == "Track" and "repeat-once" or "repeat", variant = "ghost", glyphSize = 19,
                selected = loopStatus == "Track" or loopStatus == "Playlist", enabled = loopStatus ~= nil,
                tooltip = loopStatus and noctalia.tr("ui.repeat") or noctalia.tr("ui.repeat_unavailable"),
                onClick = function() playbackModes.toggle(modes, "LoopStatus") end,
            }),
            ui.button({ glyph = "player-track-prev-filled", variant = "ghost", glyphSize = 18, tooltip = noctalia.tr("ui.previous"), enabled = sameTrack, onClick = media("previous") }),
            ui.button({ glyph = playing and "player-pause-filled" or "player-play-filled", variant = "primary",
                width = 46, height = 44, glyphSize = 21, tooltip = playing and noctalia.tr("ui.pause") or noctalia.tr("ui.play"), enabled = sameTrack, onClick = media("toggle") }),
            ui.button({ glyph = "player-track-next-filled", variant = "ghost", glyphSize = 18, tooltip = noctalia.tr("ui.next"), enabled = sameTrack, onClick = media("next") }),
            ui.button({
                glyph = "arrows-shuffle", variant = "ghost", glyphSize = 19,
                selected = shuffle == true, enabled = modes ~= nil and shuffle ~= nil,
                tooltip = shuffle ~= nil and noctalia.tr("ui.shuffle") or noctalia.tr("ui.shuffle_unavailable"),
                onClick = function() playbackModes.toggle(modes, "Shuffle") end,
            }),
        }),
        ui.column({
            height = capsule.lyricRows * rowHeight + 44, paddingH = history and capsule.lyricRows == 6 and 6 or 8,
            paddingV = history and capsule.lyricRows == 6 and 3 or 8,
            gap = history and 2 or 4, radius = 15, fill = "surface_container/0.96",
            border = "outline_variant/0.82", borderWidth = 1,
        }, lyricContent),
        earbuds.draw(now),
    })
end

local function isAnimating(cursor, now)
    return now < math.max((cursor.startedAt or 0) + (cursor.scrollDuration or scrollMs), (cursor.focusAt or 0) + focusMs)
end

local function isScrolling(cursor, now)
    return cursor.from ~= cursor.target and now < (cursor.startedAt or 0) + (cursor.scrollDuration or scrollMs)
end

local function scroll(cursor, direction, now)
    if not cursor.rows or not cursor.target or #cursor.rows == 0 then return end
    local maximum = math.max(1, #cursor.rows - capsule.lyricRows + 1)
    local start = math.max(1, math.min(maximum, cursor.manualTarget or cursor.target))
    cursor.manualTarget = math.max(1, math.min(maximum, start + direction * capsule.scrollStep))
    cursor.manualScrollUntil = now + manualScrollTimeoutMs
    return true
end

return { draw = draw, isAnimating = isAnimating, isScrolling = isScrolling, scroll = scroll }
