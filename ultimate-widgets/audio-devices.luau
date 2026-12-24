--!nonstrict
local K = require("./lib/kit.luau")
local kind, list, current = "sink", {}, ""
local job, render

function render()
    local rows = {}
    for _, d in ipairs(list) do
        local on = d.name == current
        table.insert(
            rows,
            K.tile({
                K.glyph(
                    kind == "source" and "microphone"
                        or d.name:find("bluez", 1, true) and "bluetooth"
                        or d.name:find("hdmi", 1, true) and "device-tv"
                        or d.name:find("usb", 1, true) and "headphones"
                        or "device-speaker",
                    18,
                    on and K.accent or K.muted
                ),
                K.line(d.description or d.name, 210, 12, "on_surface", on and "bold" or "normal"),
                K.space(),
                on and K.glyph("check", 16) or nil,
            }, {
                key = d.name,
                fill = on and K.alpha(K.accent, 0.14) or K.soft,
                onClick = function()
                    current = d.name
                    K.run({ "pactl", "set-default-" .. kind, d.name })
                    render()
                end,
            })
        )
    end
    if #rows == 0 then
        rows = {
            K.empty(
                "device-speaker-off",
                K.has("pactl") and "No devices found." or "This widget needs pactl (pulseaudio-utils)."
            ),
        }
    end
    K.show(
        "headphones",
        "Audio Devices",
        rows,
        {
            gap = 6,
            right = {
                K.chips({ { "sink", "Output" }, { "source", "Input" } }, kind, function(k)
                    kind = k
                    list = {}
                    job.now()
                end),
            },
        }
    )
end

job = K.every(5, function()
    local want = kind
    K.run("pactl get-default-" .. kind .. " && LC_ALL=C pactl -f json list " .. kind .. "s", function(out, ok)
        if want ~= kind then
            return
        end
        local nl = ok and out:find("\n", 1, true)
        if nl then
            current, list = out:sub(1, nl - 1), {}
            for _, d in ipairs(noctalia.json.decode(out:sub(nl + 1)) or {}) do
                if d.name:sub(-8) ~= ".monitor" then
                    table.insert(list, d)
                end -- monitors are loopbacks, not inputs
            end
        end
        render()
    end)
end)
function update()
    K.tick()
end
