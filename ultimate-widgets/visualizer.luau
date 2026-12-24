--!nonstrict
local K = require("./lib/kit.luau")
local bands, style = K.cfg("bands", 24), K.cfg("style", "bars")
local H, W = 90, 330
local level = table.create(bands, 0)
local shown

local function render()
    local sig = table.concat(level, ",")
    if sig == shown then
        return
    end
    shown = sig
    local w = (W - (bands - 1) * 3) / bands
    local cells = {}
    if style == "blocks" then
        for i, v in ipairs(level) do
            local lit, col = math.floor(v / 99 * 10 + 0.5), {}
            for j = 10, 1, -1 do
                col[11 - j] = ui.box({
                    key = "b" .. j,
                    width = w,
                    height = 6,
                    radius = 2,
                    fill = j <= lit and (j > 8 and "error" or j > 6 and "tertiary" or K.accent) or "on_surface/0.07",
                })
            end
            cells[i] = ui.column({ key = "c" .. i, gap = 3 }, col)
        end
    else
        for i, v in ipairs(level) do
            local h = math.max(w, v / 99 * H)
            cells[i] = ui.box({
                key = "c" .. i,
                width = w,
                height = h,
                radius = w / 2,
                fill = v > 85 and "tertiary" or K.accent,
            })
        end
    end
    desktopWidget.render(
        ui.row({ width = W, height = H, gap = 3, align = style == "mirror" and "center" or "end" }, cells)
    )
end

if not (K.has("parec") and K.has("python3")) then
    K.show(
        "wave-sine",
        "Visualizer",
        { K.empty("wave-sine", "This widget needs parec (pulseaudio-utils) and python3.") }
    )
else
    render()
    noctalia.runStream(
        "exec python3 '" .. noctalia.pluginDir():gsub("'", "'\\''") .. "/helpers/spectrum.py' " .. bands,
        function(line)
            for i, v in ipairs(string.split(line, ",")) do
                level[i] = tonumber(v) or 0
            end
            render()
        end
    )
end
