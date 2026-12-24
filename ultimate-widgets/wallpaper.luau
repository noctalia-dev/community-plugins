--!nonstrict
local K = require("./lib/kit.luau")
local render, job
local output = K.cfg("output", "")

function render()
    local out = output ~= "" and output or noctalia.focusedOutputName()
    local path = out and noctalia.wallpaperPath(out)
    local function go(what)
        K.msg("wallpaper-" .. what)
        job.soon(1)
    end
    K.show("photo", "Wallpaper", {
        path and ui.image({
            key = "img",
            path = path,
            width = 300,
            height = 168,
            fit = "cover",
            radius = K.r(12),
            onClick = function()
                K.msg("panel-toggle", "wallpaper")
            end,
        }) or K.empty("photo-off", "No wallpaper set."),
        path and K.line(path:match("([^/]+)%.%w+$") or path, 300, 11, K.muted) or nil,
        K.row(
            {
                K.icon("player-skip-back", function()
                    go("previous")
                end, { variant = "secondary", width = 40, height = 34 }),
                K.btn("Shuffle", function()
                    go("random")
                end, { variant = "primary", glyph = "arrows-shuffle", height = 34, width = 140 }),
                K.icon("player-skip-forward", function()
                    go("next")
                end, { variant = "secondary", width = 40, height = 34 }),
            },
            { justify = "center" }
        ),
    })
end

job = K.every(5, function()
    render()
end)
function update()
    K.tick()
end
