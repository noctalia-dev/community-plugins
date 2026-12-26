--!nonstrict
-- Shared Pomodoro Timer UI (Phase Pills, Circle / Progress Bar timer, Session Dots, Controls).
-- Used by both the popup panel and the desktop widget for 1:1 visual consistency.

local common = require("./common.luau")

local M = {}

local RING_SIZE = 166

local function phasePill(keyPrefix: string, label: string, phaseIndex: number, active: boolean, phaseColor: string, onPhaseColor: string)
    return ui.row({
        key = keyPrefix .. "-pill-" .. tostring(phaseIndex),
        height = 24,
        paddingH = 8,
        radius = 12,
        align = "center",
        justify = "center",
        fill = active and phaseColor or "surface_container/0.0",
        border = active and nil or "outline_variant/0.6",
        borderWidth = active and 0 or 1,
        onClick = function()
            common.sendCmd("go_to_phase", { phase = phaseIndex })
        end,
    }, {
        ui.label({
            text = label,
            fontSize = 11,
            fontWeight = active and "bold" or "normal",
            color = active and onPhaseColor or "on_surface/0.7",
            maxLines = 1,
        }),
    })
end

local function sessionDots(keyPrefix: string, stateVal: number, numberOfSessions: number, phaseColor: string)
    if numberOfSessions <= 1 then
        return nil
    end
    local currentSession = math.ceil(stateVal / 2)
    local dots = {}
    for i = 1, numberOfSessions do
        local dotColor
        if i < currentSession then
            dotColor = phaseColor
        elseif i == currentSession then
            dotColor = phaseColor .. "/0.75"
        else
            dotColor = "on_surface/0.25"
        end
        table.insert(dots, ui.box({
            key = keyPrefix .. "-dot-" .. tostring(i),
            width = 6,
            height = 6,
            radius = 3,
            fill = dotColor,
        }))
    end
    return ui.row({
        key = keyPrefix .. "-dots",
        gap = 5,
        align = "center",
        justify = "center",
    }, dots)
end

local function controlPill(opts: {
    key: string,
    label: string?,
    glyph: string?,
    tooltip: string?,
    isBarStyle: boolean,
    isPrimary: boolean?,
    phaseColor: string,
    onPhaseColor: string,
    onClick: () -> (),
})
    local isPrimary = opts.isPrimary == true
    local size = isPrimary and 46 or 36
    local radius = opts.isBarStyle and 12 or math.floor(size / 2)

    local content
    if opts.label and opts.label ~= "" then
        content = {
            ui.label({
                text = opts.label,
                fontSize = 12,
                fontWeight = "bold",
                color = isPrimary and opts.onPhaseColor or "on_surface",
                maxLines = 1,
            }),
        }
    else
        content = {
            ui.glyph({
                name = opts.glyph or "player-play",
                size = isPrimary and 22 or 16,
                color = isPrimary and opts.onPhaseColor or "on_surface",
            }),
        }
    end

    local props: { [string]: any } = {
        key = opts.key,
        height = opts.isBarStyle and 36 or size,
        radius = radius,
        align = "center",
        justify = "center",
        fill = isPrimary and opts.phaseColor or "surface_container/0.35",
        border = isPrimary and nil or (opts.phaseColor .. "/0.55"),
        borderWidth = isPrimary and 0 or 1,
        tooltip = opts.tooltip,
        onClick = opts.onClick,
    }
    if opts.isBarStyle then
        props.flexGrow = 1
    else
        props.width = size
    end

    return ui.row(props, content)
end

function M.render(timer: any, keyPrefix: string)
    local stateVal = (timer and timer.stateVal) or 1
    local numberOfSessions = (timer and timer.numberOfSessions) or 5
    local timerState = (timer and timer.timerState) or 0
    local timerStyle = (timer and timer.timerStyle) or "circle"
    local display = (timer and timer.display) or "25:00"
    local progress = (timer and timer.progress) or 1
    local isBarStyle = timerStyle == "progress_bar"

    local phaseColor, onPhaseColor = common.phaseColors(stateVal, numberOfSessions)
    local isBreak = common.isBreak(stateVal)
    local isLongBreak = common.isLongBreak(stateVal, numberOfSessions)
    local statusText = noctalia.tr(common.phaseStatusKey(stateVal, numberOfSessions))

    -- 1. Phase pills (Pomodoro | Short Break | Long Break)
    local pillsRow = ui.row({
        key = keyPrefix .. "-pills",
        gap = 4,
        align = "center",
        justify = "center",
    }, {
        phasePill(keyPrefix, noctalia.tr("phase.pomodoro"), 0, not isBreak, phaseColor, onPhaseColor),
        phasePill(keyPrefix, noctalia.tr("phase.short_break"), 1, isBreak and not isLongBreak, phaseColor, onPhaseColor),
        phasePill(keyPrefix, noctalia.tr("phase.long_break"), 2, isLongBreak, phaseColor, onPhaseColor),
    })

    -- 2. Timer visual (Circle ring OR Progress bar)
    local timerVisual
    local dotsNode = sessionDots(keyPrefix, stateVal, numberOfSessions, phaseColor)

    if not isBarStyle then
        local centerChildren = {
            ui.label({
                key = keyPrefix .. "-time",
                text = display,
                fontSize = 36,
                fontWeight = "bold",
                color = "on_surface",
                textAlign = "center",
                maxLines = 1,
            }),
            ui.label({
                key = keyPrefix .. "-status",
                text = statusText,
                fontSize = 12,
                color = "on_surface/0.7",
                textAlign = "center",
                maxLines = 1,
            }),
        }
        if dotsNode then
            table.insert(centerChildren, ui.box({ height = 4 }))
            table.insert(centerChildren, dotsNode)
        end

        timerVisual = ui.column({
            key = keyPrefix .. "-ring-stack",
            align = "center",
            gap = -RING_SIZE,
        }, {
            ui.ring({
                key = keyPrefix .. "-ring",
                progress = progress,
                fill = phaseColor,
                track = "on_surface/0.12",
                thickness = 6,
                width = RING_SIZE,
                height = RING_SIZE,
            }),
            ui.column({
                key = keyPrefix .. "-ring-overlay",
                width = RING_SIZE,
                height = RING_SIZE,
                align = "center",
                justify = "center",
                gap = 2,
            }, centerChildren),
        })
    else
        local barChildren = {
            ui.row({
                key = keyPrefix .. "-bar-header",
                align = "center",
                justify = "space_between",
                gap = 8,
            }, {
                ui.label({
                    text = statusText,
                    fontSize = 13,
                    fontWeight = "bold",
                    color = "on_surface/0.85",
                    flexGrow = 1,
                }),
                ui.label({
                    text = display,
                    fontSize = 15,
                    fontWeight = "bold",
                    color = "on_surface",
                }),
            }),
            ui.progress({
                key = keyPrefix .. "-bar-track",
                progress = math.max(0, math.min(1, 1 - progress)),
                fill = phaseColor,
                track = "on_surface/0.12",
                height = 8,
                radius = 4,
            }),
        }
        if dotsNode then
            table.insert(barChildren, dotsNode)
        end
        timerVisual = ui.column({
            key = keyPrefix .. "-bar-wrap",
            gap = 10,
            paddingV = 8,
            align = "stretch",
        }, barChildren)
    end

    -- 3. Controls row: (+1) (Reset) (Play/Pause) (Skip) (-1)
    local controlsRow = ui.row({
        key = keyPrefix .. "-controls",
        gap = 8,
        align = "center",
        justify = "center",
    }, {
        controlPill({
            key = keyPrefix .. "-btn-plus1",
            label = "+1",
            tooltip = noctalia.tr("controls.plus_one"),
            isBarStyle = isBarStyle,
            phaseColor = phaseColor,
            onPhaseColor = onPhaseColor,
            onClick = function()
                common.sendCmd("increment_time", { seconds = 60 })
            end,
        }),
        controlPill({
            key = keyPrefix .. "-btn-reset",
            glyph = "arrow-back-up",
            tooltip = noctalia.tr("controls.reset"),
            isBarStyle = isBarStyle,
            phaseColor = phaseColor,
            onPhaseColor = onPhaseColor,
            onClick = function()
                common.sendCmd("reset")
            end,
        }),
        controlPill({
            key = keyPrefix .. "-btn-toggle",
            glyph = (timerState == 1) and "player-pause" or "player-play",
            tooltip = (timerState == 1) and noctalia.tr("controls.pause") or noctalia.tr("controls.start"),
            isBarStyle = isBarStyle,
            isPrimary = true,
            phaseColor = phaseColor,
            onPhaseColor = onPhaseColor,
            onClick = function()
                common.sendCmd("toggle")
            end,
        }),
        controlPill({
            key = keyPrefix .. "-btn-skip",
            glyph = "player-skip-forward",
            tooltip = noctalia.tr("controls.skip"),
            isBarStyle = isBarStyle,
            phaseColor = phaseColor,
            onPhaseColor = onPhaseColor,
            onClick = function()
                common.sendCmd("skip")
            end,
        }),
        controlPill({
            key = keyPrefix .. "-btn-minus1",
            label = "-1",
            tooltip = noctalia.tr("controls.minus_one"),
            isBarStyle = isBarStyle,
            phaseColor = phaseColor,
            onPhaseColor = onPhaseColor,
            onClick = function()
                common.sendCmd("decrement_time", { seconds = 60 })
            end,
        }),
    })

    return ui.column({
        key = keyPrefix .. "-timer-section",
        gap = 10,
        align = "stretch",
    }, {
        pillsRow,
        timerVisual,
        controlsRow,
    })
end

return M
