--!nonstrict
local K = require("./lib/kit.luau")
local nets, on, saved, busy = {}, true, {}, nil
local job, render

function render()
    local rows = {}
    for i, n in ipairs(nets) do
        if i > 6 then
            break
        end
        local glyph = n.signal >= 70 and "wifi" or n.signal >= 35 and "wifi-2" or "wifi-1"
        table.insert(
            rows,
            K.tile(
                {
                    K.glyph(glyph, 18, n.active and K.accent or K.muted),
                    K.line(n.ssid, 160, 13, "on_surface", n.active and "bold" or "normal"),
                    K.space(),
                    busy == n.ssid and K.note("Connecting...")
                        or n.active and K.badge("connected")
                        or saved[n.ssid] and K.note("saved")
                        or nil,
                    n.secure and K.glyph("lock", 12, K.muted) or nil,
                },
                {
                    key = "n" .. i,
                    fill = n.active and K.alpha(K.accent, 0.14) or K.soft,
                    onClick = function()
                        if n.active then
                            return
                        end
                        -- A new protected network needs its password; Noctalia's own panel asks for it safely.
                        if n.secure and not saved[n.ssid] then
                            return K.msg("panel-open", "control-center", "network")
                        end
                        busy = n.ssid
                        render()
                        K.run(
                            saved[n.ssid] and { "nmcli", "connection", "up", "id", n.ssid }
                                or { "nmcli", "device", "wifi", "connect", n.ssid },
                            function(_, ok, r)
                                busy = nil
                                if not ok then
                                    noctalia.notifyError("Could not connect to " .. n.ssid, K.trim(r.stderr or ""))
                                end
                                job.now()
                            end,
                            40000
                        )
                    end,
                }
            )
        )
    end
    if not on then
        rows = { K.empty("wifi-off", "Wi-Fi is off.") }
    elseif #rows == 0 then
        rows = { K.empty("wifi", K.has("nmcli") and "No networks found." or "This widget needs NetworkManager.") }
    end
    K.show(
        "wifi",
        "Wi-Fi",
        rows,
        {
            gap = 5,
            right = {
                K.icon("refresh", function()
                    K.run("nmcli device wifi rescan", function()
                        job.soon(2)
                    end, 15000)
                end),
                K.toggle(on, function(v)
                    on = v
                    K.msg(on and "wifi-enable" or "wifi-disable")
                    job.soon(3)
                    render()
                end),
            },
        }
    )
end

-- nmcli -t escapes ":" and "\" inside names; the name is always the last field here.
local function name(s)
    return (s:gsub("\\(.)", "%1"))
end
job = K.every(15, function()
    K.run(
        [[nmcli -t -f WIFI radio; echo ---; nmcli -t -f TYPE,NAME connection show; echo ---; nmcli -t -f ACTIVE,SIGNAL,SECURITY,SSID device wifi list --rescan no]],
        function(out)
            local p = string.split(out, "---\n")
            if #p < 3 then
                return render()
            end
            on = p[1]:find("enabled", 1, true) ~= nil
            saved, nets = {}, {}
            for _, l in ipairs(K.lines(p[2])) do
                local n = l:match("^802%-11%-wireless:(.*)$")
                if n then
                    saved[name(n)] = true
                end
            end
            local best = {}
            for _, l in ipairs(K.lines(p[3])) do
                local active, signal, sec, ssid = l:match("^(%a+):(%d+):([^:]*):(.+)$")
                if ssid then
                    ssid = name(ssid)
                    local n = { ssid = ssid, active = active == "yes", signal = tonumber(signal), secure = sec ~= "" }
                    if not best[ssid] then
                        best[ssid] = n
                        table.insert(nets, n)
                    else
                        local b = best[ssid]
                        b.active = b.active or n.active
                        b.signal = math.max(b.signal, n.signal)
                    end
                end
            end
            table.sort(nets, function(a, b)
                if a.active ~= b.active then
                    return a.active
                end
                return a.signal > b.signal
            end)
            render()
        end
    )
end)
render()
function update()
    K.tick()
end
