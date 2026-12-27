--!nonstrict
-- Bar button: left click opens the picker, right click jumps to a random wallpaper.

local shared = require("./shared.luau")

local function draw()
    barWidget.setGlyph(shared.GLYPH)
    barWidget.setTooltip({
        { key = "Wallhive", value = "Pick a wallpaper" },
        { key = "Right click", value = "Random wallpaper" },
    })
end

function update()
    noctalia.setUpdateInterval(3600000)
    draw()
end

function onClick()
    -- togglePanel cannot pass a view along, so leave it where the panel looks when it opens.
    local view = noctalia.getConfig("view")
    noctalia.state.set("wh.want", table.find(shared.VIEWS, view) and view or "")
    noctalia.togglePanel(shared.PANEL)
end

function onRightClick()
    noctalia.runAsync({ "noctalia", "msg", "wallpaper-random" })
end
