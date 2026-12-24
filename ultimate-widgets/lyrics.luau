--!nonstrict
local K = require("./lib/kit.luau")
local lines, plain, status, key, render = {}, false, "", nil, nil
local shown

local function parse(text)
    local out = {}
    for _, l in ipairs(K.lines(text)) do
        local m, s, rest = l:match("^%[(%d+):([%d.]+)%](.*)$")
        if m then
            table.insert(out, { t = tonumber(m) * 60 + tonumber(s), text = K.trim(rest) })
        end
    end
    return out
end

local function use(d)
    if d and d.syncedLyrics then
        lines, plain = parse(d.syncedLyrics), false
        return #lines > 0
    end
    if d and d.plainLyrics then
        lines, plain = {}, true
        for i, l in ipairs(K.lines(d.plainLyrics)) do
            lines[i] = { t = 0, text = l }
        end
        return true
    end
end

local function fetch(p, id)
    status = "Looking for lyrics..."
    local artist = p.artists and p.artists[1] or ""
    K.get(
        string.format(
            "https://lrclib.net/api/get?artist_name=%s&track_name=%s&album_name=%s&duration=%d",
            K.enc(artist),
            K.enc(p.title),
            K.enc(p.album or ""),
            math.floor(p.lengthMs / 1000)
        ),
        function(d)
            if key ~= id then
                return
            end
            if use(d) then
                shown = nil
                return render()
            end
            K.get("https://lrclib.net/api/search?q=" .. K.enc(artist .. " " .. p.title), function(list, e)
                if key ~= id then
                    return
                end
                for _, x in ipairs(list or {}) do
                    if x.syncedLyrics and use(x) then
                        shown = nil
                        return render()
                    end
                end
                status = e or "No lyrics found for this song."
                render()
            end)
        end
    )
end

function render()
    local p = noctalia.mediaPlayer()
    if not p or p.title == "" then
        key, lines = nil, {}
        if shown ~= "none" then
            shown = "none"
            K.show("microphone-2", "Lyrics", { K.empty("music-off", "Play a song to see its lyrics.") })
        end
        return
    end
    local id = p.title .. "|" .. table.concat(p.artists or {}, ",")
    if id ~= key then
        key, lines, plain, shown = id, {}, false, nil
        fetch(p, id)
    end
    local at, now = 0, p.positionMs / 1000 + 0.25
    if plain then
        at = math.max(1, math.floor(#lines * p.positionMs / math.max(1, p.lengthMs)))
    else
        for i, l in ipairs(lines) do
            if l.t <= now then
                at = i
            else
                break
            end
        end
    end
    local sig = id .. at .. status .. #lines
    if sig == shown then
        return
    end
    shown = sig
    local rows = {}
    for d = -2, 3 do
        local l = lines[at + d]
        table.insert(
            rows,
            K.wrap(
                l and (l.text ~= "" and l.text or "♪") or " ",
                330,
                2,
                (d == 0 and not plain) and 19 or 14,
                (d == 0 and not plain) and K.accent or d < 0 and "on_surface/0.35" or "on_surface/0.7",
                d == 0 and "bold" or "medium",
                { textAlign = "center", key = "l" .. d }
            )
        )
    end
    K.show(
        "microphone-2",
        p.title,
        #lines > 0 and { ui.column({ gap = 9, align = "center" }, rows) } or { K.empty("microphone-2", status) },
        { width = 340 }
    )
end

K.every(0.3, render)
function update()
    K.tick()
end
