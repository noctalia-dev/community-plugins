--!nonstrict
local K = require("./lib/kit.luau")
-- Marks our own player, so stopping the radio never touches another mpv.
local TAG = (noctalia.getenv("XDG_RUNTIME_DIR") or "/tmp") .. "/ultimate-widgets-radio.sock"
local store = K.store("radio", { id = "", volume = 70 })
local stations, page, playing, err, job, render = {}, 0, false, nil, nil, nil

for i, s in ipairs(K.cfg("stations", {})) do
    local name, url = s:match("^%s*([^=]-)%s*=%s*(https?://.+)$")
    if url then
        table.insert(stations, { id = "own" .. i, name = name, info = "Your station", url = K.trim(url) })
    end
end
local own = #stations

local function stop(cb)
    K.run({ "pkill", "-u", noctalia.getenv("USER") or "", "-f", "--", "--input-ipc-server=" .. TAG }, function()
        playing = false
        if cb then
            cb()
        end
        render()
    end)
end
local function play(s)
    store.data.id = s.id
    store.save()
    stop(function()
        K.run({
            "mpv",
            "--no-video",
            "--no-terminal",
            "--force-media-title=" .. s.name,
            "--volume=" .. store.data.volume,
            "--input-ipc-server=" .. TAG,
            "--",
            s.url,
        })
        playing = true
        job.soon(4)
        render()
    end)
end

function render()
    if not K.has("mpv") then
        return K.show("radio", "Radio", { K.empty("radio", "This widget needs mpv.") })
    end
    local rows, per = {}, 5
    local pages = math.max(1, math.ceil(#stations / per))
    page %= pages
    for i = page * per + 1, math.min(#stations, page * per + per) do
        local s = stations[i]
        local on = playing and s.id == store.data.id
        table.insert(
            rows,
            K.tile(
                {
                    K.glyph(on and "player-stop" or "player-play", 18, on and K.accent or K.muted),
                    K.col(
                        { K.line(s.name, 230, 13, "on_surface", "bold"), K.line(s.info, 230, 11, K.muted) },
                        { gap = 0 }
                    ),
                },
                {
                    key = s.id,
                    fill = on and K.alpha(K.accent, 0.16) or K.soft,
                    onClick = function()
                        if on then
                            stop()
                        else
                            play(s)
                        end
                    end,
                }
            )
        )
    end
    if #rows == 0 then
        rows = { K.empty("radio", err or "Loading stations...") }
    end
    table.insert(
        rows,
        K.row({
            K.glyph("volume", 16, K.muted),
            K.slider(272, {
                min = 0,
                max = 100,
                step = 5,
                value = store.data.volume,
                onChange = function(v)
                    store.data.volume = tonumber(v)
                    store.save()
                    if playing then
                        K.run({
                            "python3",
                            "-c",
                            'import socket,sys;s=socket.socket(socket.AF_UNIX);s.connect(sys.argv[1]);s.sendall((\'{"command":["set_property","volume",\'+sys.argv[2]+\']}\\n\').encode())',
                            TAG,
                            tostring(store.data.volume),
                        })
                    end
                end,
            }),
        })
    )
    K.show(
        "radio",
        "Radio",
        rows,
        {
            gap = 5,
            right = {
                pages > 1 and K.icon("chevron-left", function()
                    page -= 1
                    render()
                end) or nil,
                pages > 1 and K.icon("chevron-right", function()
                    page += 1
                    render()
                end) or nil,
            },
        }
    )
end

job = K.every(10, function()
    noctalia.processMatches(function(m)
        if m ~= playing then
            playing = m
            render()
        end
    end, "mpv", TAG)
end)
local list
list = K.every(86400, function()
    K.get("https://somafm.com/channels.json", function(d, e)
        if not d then
            err = e
            if list then
                list.soon(60)
            end
            return render()
        end
        for i = #stations, own + 1, -1 do
            stations[i] = nil
        end
        table.sort(d.channels, function(a, b)
            return (tonumber(a.listeners) or 0) > (tonumber(b.listeners) or 0)
        end)
        for _, c in ipairs(d.channels) do
            table.insert(
                stations,
                {
                    id = c.id,
                    name = c.title,
                    info = "SomaFM, " .. (c.genre or ""):gsub("|", ", "),
                    url = c.playlists[1].url,
                }
            )
        end
        render()
    end)
end)
render()
function update()
    K.tick()
end
