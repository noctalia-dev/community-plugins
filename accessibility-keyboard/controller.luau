--!nonstrict
-- Accessibility Keyboard: the speech controller, a small floating bar with the
-- Speak Selection controls, like the macOS Spoken Content controller. The
-- service shows, hides and places it, and runs the speech.

local C = require("./lib/colors.luau")
local command = require("./lib/command.luau")
local Motion = require("./lib/motion.luau")

local BUTTON = 30
local SPEED_WIDTH = 52
local BUTTON_RADIUS = 7
local BUTTON_BORDER = 1

local hovered = nil
local render

Motion.configure()

local function glyph(name)
    return ui.glyph({ name = name, size = 16, color = C.text })
end

local function text(value, color)
    return ui.label({ text = value, fontSize = 13, color = color or C.text })
end

local function button(id, child, action, tooltip, width)
    return ui.column({
        key = id,
        width = width or BUTTON,
        height = BUTTON,
        fill = Motion.mix(
            Motion.mix(C.key, C.keyHover, Motion.get("hover:" .. id)),
            C.keyPressed,
            Motion.get("press:" .. id)
        ),
        scale = 1 - 0.07 * Motion.get("press:" .. id),
        border = C.keyBorder,
        borderWidth = BUTTON_BORDER,
        radius = BUTTON_RADIUS,
        align = "center",
        justify = "center",
        tooltip = tooltip,
        onClick = function()
            command(action)
            Motion.flash("press:" .. id, 280)
            render()
        end,
        onHover = function(state)
            if state == "true" then
                if hovered then
                    Motion.to("hover:" .. hovered, 0, 220)
                end
                hovered = id
                Motion.to("hover:" .. id, 1, 80)
            elseif hovered == id then
                Motion.to("hover:" .. id, 0, 220)
                hovered = nil
            end
            render()
        end,
    }, { child })
end

render = function()
    local speech = noctalia.state.get("speech") or {}
    local children
    if speech.engine == false then
        children = {
            text(noctalia.tr("speech.no_engine_short"), C.dim),
            button("stop", glyph("x"), "speak-stop", noctalia.tr("speech.stop")),
        }
    else
        local speaking = speech.status == "speaking"
        children = {
            button("back", glyph("player-track-prev"), "speak-back", noctalia.tr("speech.back")),
            button(
                "play",
                glyph(speaking and "player-pause" or "player-play"),
                "speak-pause",
                noctalia.tr(speaking and "speech.pause" or "speech.play")
            ),
            button("forward", glyph("player-track-next"), "speak-forward", noctalia.tr("speech.forward")),
            button("speed", text(speech.speed or "1×"), "speak-speed", noctalia.tr("speech.speed"), SPEED_WIDTH),
            button("stop", glyph("x"), "speak-stop", noctalia.tr("speech.stop")),
        }
    end
    layer.render(ui.row({
        key = "panel",
        gap = 6,
        paddingH = 8,
        paddingV = 6,
        fill = C.panel,
        border = C.panelBorder,
        borderWidth = 1,
        radius = 12,
        align = "center",
        opacity = Motion.get("open"),
        scale = 0.97 + 0.03 * Motion.get("open"),
    }, children))
    layer.setNeedsFrameTick(Motion.moving())
end

function onFrameTick(deltaMs)
    if Motion.step(math.min(tonumber(deltaMs) or 16, 50)) then
        render()
    end
end

function onConfigChanged()
    Motion.configure()
    render()
end

noctalia.state.watch("speech", function()
    render()
end)

Motion.to("open", 1, 200)
render()
