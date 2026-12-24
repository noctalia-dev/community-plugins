--!nonstrict
local K = require("./lib/kit.luau")
local mics, cams, muted = {}, {}, false
local job, render

local function names(list)
    return #list > 0 and table.concat(list, ", ") or nil
end
function render()
    local function row(glyph, off, title, users, extra)
        local live = users ~= nil
        return K.tile(
            {
                K.glyph(live and glyph or off, 22, live and "error" or "tertiary"),
                K.col(
                    {
                        K.text(title .. (live and " in use" or " idle"), 13, "on_surface", "bold"),
                        K.line(users or "Nothing is using it", 170, 11, K.muted),
                    },
                    { gap = 0 }
                ),
                K.space(),
                extra,
            },
            { key = title, fill = live and "error/0.12" or K.soft }
        )
    end
    K.show("shield-check", "Privacy", {
        row(
            "microphone",
            muted and "microphone-off" or "microphone",
            "Microphone",
            names(mics),
            K.btn(muted and "Unmute" or "Mute", function()
                muted = not muted
                K.msg("mic-mute")
                job.soon(1)
                render()
            end, { variant = muted and "primary" or "secondary", height = 28 })
        ),
        row("camera", "camera", "Camera", names(cams)),
    }, { gap = 6 })
end

job = K.every(4, function()
    K.run(
        [[wpctl get-volume @DEFAULT_AUDIO_SOURCE@; echo ---; pactl list short sources; echo ---
for l in $(find /proc/[0-9]*/fd -lname '/dev/video*' 2>/dev/null | cut -d/ -f3 | sort -u); do cat /proc/$l/comm; done; echo ---; LC_ALL=C pactl -f json list source-outputs]],
        function(out)
            local p = string.split(out, "---\n")
            if #p < 4 then
                return
            end
            muted = p[1]:find("MUTED", 1, true) ~= nil
            local monitor, seen = {}, {}
            for _, l in ipairs(K.lines(p[2])) do
                local f = string.split(l, "\t")
                monitor[f[1]] = f[2] and f[2]:sub(-8) == ".monitor"
            end
            cams, mics = {}, {}
            -- wireplumber and pipewire keep the device open without recording
            for _, n in ipairs(K.lines(p[3])) do
                if n ~= "wireplumber" and n ~= "pipewire" then
                    table.insert(cams, n)
                end
            end
            for _, s in ipairs(noctalia.json.decode(p[4]) or {}) do
                local n = s.properties and (s.properties["application.name"] or s.properties["node.name"])
                    or "Unknown app"
                if not monitor[tostring(s.source)] and not seen[n] then
                    seen[n] = true
                    table.insert(mics, n)
                end
            end
            render()
        end
    )
end)
render()
function update()
    K.tick()
end
