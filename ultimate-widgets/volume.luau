--!nonstrict
local K = require("./lib/kit.luau")
local vols = {}
local job
local ROWS = {
    { "@DEFAULT_AUDIO_SINK@", "Speakers", "volume", "volume-off" },
    { "@DEFAULT_AUDIO_SOURCE@", "Microphone", "microphone", "microphone-off" },
}

local function render()
    local rows = {}
    for i, r in ipairs(ROWS) do
        local v = vols[i]
        if v then
            table.insert(
                rows,
                K.row({
                    K.icon(v.muted and r[4] or r[3], function()
                        v.muted = not v.muted
                        K.run({ "wpctl", "set-mute", r[1], "toggle" })
                        job.soon(1)
                        render()
                    end, {
                        width = 36,
                        height = 36,
                        glyphSize = 18,
                        variant = v.muted and "secondary" or "primary",
                    }),
                    K.col(
                        {
                            K.row({
                                K.text(r[2], 12, "on_surface", "medium"),
                                K.space(),
                                K.text(
                                    v.muted and "muted" or K.round(v.level * 100) .. "%",
                                    12,
                                    v.muted and K.muted or K.accent,
                                    "bold"
                                ),
                            }),
                            K.slider(250, {
                                key = "s" .. i,
                                min = 0,
                                max = 100,
                                step = 1,
                                value = K.round(v.level * 100),
                                onChange = function(x)
                                    v.level = tonumber(x) / 100
                                    K.run({ "wpctl", "set-volume", r[1], x .. "%" })
                                    job.soon(2)
                                    render()
                                end,
                            }),
                        },
                        { gap = 0, width = 250, align = "stretch" }
                    ),
                }, { key = "v" .. i, gap = 12 })
            )
        end
    end
    if #rows == 0 then
        rows = { K.empty("volume-off", "No audio devices found.") }
    end
    K.show("volume", "Volume", rows)
end

job = K.every(2, function()
    for i, r in ipairs(ROWS) do
        K.run({ "wpctl", "get-volume", r[1] }, function(out)
            local n = tonumber(out:match("Volume:%s*([%d.]+)"))
            vols[i] = n and { level = n, muted = out:find("MUTED", 1, true) ~= nil } or nil
            render()
        end)
    end
end)
function update()
    K.tick()
end
