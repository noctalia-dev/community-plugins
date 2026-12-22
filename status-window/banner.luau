--!nonstrict
-- Dramatic Click-Through Alert Banner ([[layer]]).
-- Pure native UI glowing double-border frame (zero PNG images).

local Storage = require("./lib/storage.luau")
local Theme = require("./lib/theme.luau")

local BANNER_WIDTH = 480
local BANNER_HEIGHT = 128
local DISPLAY_MS = 2800

local shownAtMs = noctalia.nowMs()
local payload = {
    kind = "level_up",
    title = "[ LEVEL UP! ]",
    subtitle = "",
}

local function render()
    local state = Storage.load()
    local t = Theme.get(state)

    local titleColor = t.textBright
    local borderCol = t.frameBorder
    local auraCol = t.auraBorder
    if payload.kind == "fatigued" then
        titleColor = t.danger
        borderCol = t.danger
        auraCol = "#FF5E7E66"
    elseif payload.kind == "daily_clear" then
        titleColor = t.gold
        borderCol = t.gold
        auraCol = "#FFE26A66"
    elseif payload.rank then
        local rs = Theme.rankStyle(payload.rank)
        titleColor = rs.text
        borderCol = rs.border
        auraCol = rs.aura
    end

    local framed = Theme.wrapFrame(t, {
        width = BANNER_WIDTH,
        height = BANNER_HEIGHT,
        paddingH = 22,
        paddingV = 14,
        gap = 8,
        borderColor = borderCol,
        auraColor = auraCol,
        borderWidth = 2,
        align = "center",
        justify = "center",
    }, {
        ui.column({
            align = "center",
            justify = "center",
            gap = 4,
            flexGrow = 1,
        }, {
            ui.label({
                text = tostring(payload.title or "[ SYSTEM ]"),
                fontSize = 20,
                fontWeight = "bold",
                color = titleColor,
            }),
            ui.label({
                text = tostring(payload.subtitle or ""),
                fontSize = 12,
                fontWeight = "bold",
                color = t.text,
            }),
        }),
    })

    layer.render(framed)
end

local function startFromState(data)
    local src = data or noctalia.state.get("banner")
    if type(src) == "table" then
        payload = src
    end
    shownAtMs = noctalia.nowMs()
    render()
end

noctalia.setUpdateInterval(200)

function update()
    if (noctalia.nowMs() - shownAtMs) >= DISPLAY_MS then
        noctalia.layer.hide("banner")
    end
end

noctalia.state.watch("banner", function(data)
    if type(data) == "table" then
        startFromState(data)
    end
end)

function onOpen()
    startFromState(nil)
end

-- Layers execute top-level immediately when shown via noctalia.layer.show()
startFromState(nil)
