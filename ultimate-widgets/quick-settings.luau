--!nonstrict
local K = require("./lib/kit.luau")
local s, job, render = {}, nil, nil

local function tile(key, name, glyph, off, on, fn)
    return ui.row(
        {
            key = key,
            width = 146,
            height = 52,
            radius = K.r(14),
            padding = 8,
            gap = 9,
            align = "center",
            fill = on and K.accent or K.soft,
            onClick = function()
                fn()
                job.soon(1.5)
                render()
            end,
        },
        {
            K.glyph(on and glyph or off, 20, on and K.on(K.accent) or K.muted),
            K.col(
                {
                    K.text(name, 12, on and K.on(K.accent) or "on_surface", "bold"),
                    K.text(on and "On" or "Off", 10, on and K.on(K.accent) or K.muted),
                },
                { gap = 0 }
            ),
        }
    )
end

function render()
    local night = noctalia.nightlight.state()
    local awake = noctalia.state.get("awake") or { on = false }
    local dark = noctalia.isDarkMode()
    K.show(
        "adjustments",
        "Quick Settings",
        {
            K.grid({
                tile("wifi", "Wi-Fi", "wifi", "wifi-off", s.wifi, function()
                    s.wifi = not s.wifi
                    K.msg("wifi-toggle")
                end),
                tile("bt", "Bluetooth", "bluetooth", "bluetooth-off", s.bt, function()
                    s.bt = not s.bt
                    K.msg("bluetooth-toggle")
                end),
                tile("dnd", "Do Not Disturb", "bell-off", "bell", s.dnd, function()
                    s.dnd = not s.dnd
                    K.msg("notification-dnd-toggle")
                end),
                tile("mic", "Microphone", "microphone", "microphone-off", s.mic, function()
                    s.mic = not s.mic
                    K.msg("mic-mute")
                end),
                tile("night", "Night Light", "moon-stars", "sun", night.force or night.active, function()
                    noctalia.nightlight.setForce(not (night.force or night.active))
                end),
                tile("awake", "Keep Awake", "coffee", "zzz", awake.on, function()
                    noctalia.state.set("awake", { on = not awake.on, untilTime = 0 })
                    K.msg(awake.on and "caffeine-disable" or "caffeine-enable")
                end),
                tile("dark", "Dark Mode", "moon", "sun", dark, function()
                    K.msg("theme-mode-toggle")
                end),
                tile("mute", "Sound", "volume", "volume-off", s.sound, function()
                    s.sound = not s.sound
                    K.msg("volume-mute")
                end),
            }, 2, 8),
        }
    )
end

job = K.every(5, function()
    K.run(
        'noctalia msg wifi-status; noctalia msg bluetooth-status; noctalia msg notification-dnd-status; echo "mic $(wpctl get-volume @DEFAULT_AUDIO_SOURCE@ 2>/dev/null)"; echo "out $(wpctl get-volume @DEFAULT_AUDIO_SINK@ 2>/dev/null)"',
        function(out)
            local l = K.lines(out)
            s.wifi, s.bt, s.dnd = l[1] == "on", l[2] == "on", l[3] == "on"
            -- Without a device the line only holds its label.
            local function live(line)
                return line ~= nil and line:find("Volume", 1, true) ~= nil and not line:find("MUTED", 1, true)
            end
            s.mic, s.sound = live(l[4]), live(l[5])
            render()
        end
    )
end)
render()
function update()
    K.tick()
end
