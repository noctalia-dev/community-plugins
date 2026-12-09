-- keep constant width
local function formatPercentage(value)
    local text = tostring(value) .. "%"
    return string.rep(" ", 4 - #text) .. text
end

local colorKeyMap = {
    primary   = 0,
    secondary = 1,
    tertiary  = 2,
    error     = 3,
}

local function createPanel()
    local dependenciesAvailable = noctalia.state.get("dependencies-available") or false

    if not dependenciesAvailable then
        return ui.column({
            gap = 8,
            padding = 0,
        }, {
            ui.row({ gap = 8, align = "center" }, {
                ui.glyph({ name = "exclamation-triangle", size = 18, color = "text-muted"}),
                ui.label({ text = noctalia.tr("panel.dependencies.missing"), fontWeight = "bold", fontSize = 14 }),
            }),
        })
    end

    local activeProfile = noctalia.state.get("active-profile") or "unknown"
    local manualFanSpeed = noctalia.state.get("manual-fan-speed") or 0
    local keyboardColor = noctalia.state.get("keyboard-color") or "#FFFFFF"
    local keyboardBrightness = noctalia.state.get("keyboard-brightness") or 0
    local syncKeyboardColor = noctalia.state.get("sync-keyboard-color") or false
    local systemColorKey = noctalia.state.get("system-color-key") or "secondary"

    local selectedColorKeyIndex = colorKeyMap[systemColorKey]

    return ui.column({
        gap = 8,
        padding = 0,
    }, {

        -- COOLING PROFILES

        ui.row({ gap = 8, align = "center" }, {
            ui.glyph({ name = "car-fan", size = 18, color = "text-muted"}),
            ui.label({ text = noctalia.tr("panel.cooling.title"), fontWeight = "bold", fontSize = 14 }),
        }),

        ui.row({ gap = 8, align = "center" }, {
            ui.button({
                text = noctalia.tr("panel.cooling.quiet"),
                flexGrow = 1,
                selected = activeProfile == "quiet",
                onClick = function() 
                    noctalia.state.set("active-profile", "quiet")
                end,
            }),
            ui.button({
                text = noctalia.tr("panel.cooling.balanced"),
                flexGrow = 1,
                selected = activeProfile == "balanced",
                onClick = function() 
                    noctalia.state.set("active-profile", "balanced")
                end,
            }),
            ui.button({
                text = noctalia.tr("panel.cooling.performance"),
                flexGrow = 1,
                selected = activeProfile == "performance",
                onClick = function() 
                    noctalia.state.set("active-profile", "performance")
                end,
            }),
            ui.button({
                text = noctalia.tr("panel.cooling.max"),
                flexGrow = 1,
                selected = activeProfile == "max",
                onClick = function() 
                    noctalia.state.set("active-profile", "max")
                end,
            }),
        }),

        ui.row({ gap = 24, align = "center" }, {
            ui.button({
                text = noctalia.tr("panel.cooling.manual"),
                flexGrow = 1,
                selected = activeProfile == "manual",
                onClick = function() 
                    noctalia.state.set("active-profile", "manual")
                end,
            }),

            ui.row({ gap = 8, align = "center", flexGrow = 3 }, {
                ui.slider({
                    value = manualFanSpeed,
                    enabled = activeProfile == "manual",
                    min = 0,
                    max = 100,
                    step = 1,
                    flexGrow = 1,

                    onChange = function(value)
                        speed = math.max(tonumber(value), 30)

                        noctalia.state.set("manual-fan-speed", tonumber(speed))
                        rerender()
                    end,

                    onDragEnd = function()
                        -- onChange() dublicate
                        -- noctalia.state.set("manual-fan-speed", tonumber(value))
                        -- panel.render(createPanel())
                    end,
                }),

                ui.label({
                    text = formatPercentage(manualFanSpeed),
                    flexGrow = 0,
                }),
            }),
        }),

        -- KEYBOARD BACKLIGHT

        ui.column({ height = 12 }, {}),

        ui.column({ gap = 0 }, {
            ui.row({ gap = 8, align = "center" }, {
                ui.glyph({ name = "keyboard", size = 18, color = "text-muted"}),
                ui.label({ text = noctalia.tr("panel.keyboard.title"), fontWeight = "bold", fontSize = 14 }),
            }),

            ui.row({ gap = 24, align = "center" }, {
                ui.label({
                    text = noctalia.tr("panel.keyboard.brightness"),
                    align = "center",
                    flexGrow = 1,
                }),

                ui.row({ gap = 8, align = "center", flexGrow = 3 }, {
                    ui.slider({
                        value = keyboardBrightness,
                        min = 0,
                        max = 100,
                        step = 1,
                        flexGrow = 3,
                        onChange = function(value)
                            noctalia.state.set("keyboard-brightness", tonumber(value))
                            rerender()
                        end,
                    }),
                    ui.label({
                        text = formatPercentage(keyboardBrightness),
                        flexGrow = 0,
                    }),
                }),
            }),

            ui.row({ gap = 24, align = "center" }, {
                ui.label({
                    text = noctalia.tr("panel.keyboard.as_in_system"),
                    flexGrow = 0,
                }),
                ui.spacer({ flexGrow = 1 }),
                ui.select({
                    enabled = syncKeyboardColor,
                    options = {
                        noctalia.tr("panel.keyboard.primary"),
                        noctalia.tr("panel.keyboard.secondary"),
                        noctalia.tr("panel.keyboard.tertiary"),
                        noctalia.tr("panel.keyboard.error"),
                    },
                    selectedIndex = selectedColorKeyIndex,
                    controlSize = "md",
                    onChange = function(index)
                        local numericIndex = tonumber(index)
                        if numericIndex == nil then
                            return
                        end

                        local colorKey = numericIndex == 0 and "primary"
                            or numericIndex == 1 and "secondary"
                            or numericIndex == 2 and "tertiary"
                            or numericIndex == 3 and "error"
                            or nil

                        if not colorKey then
                            return
                        end

                        noctalia.state.set("system-color-key", colorKey)
                        rerender()
                    end,
                }),
                ui.toggle({
                    flexGrow = 0,
                    checked = syncKeyboardColor,
                    onChange = function(value)
                        noctalia.state.set("sync-keyboard-color", value == "true")
                        rerender()
                    end,
                }),
            }),

            ui.column({ height = 4 }, {}),

            ui.row({ gap = 8, align = "center", height = 20 }, {
                ui.colorPicker({
                    value = keyboardColor,
                    width = 100,
                    height = 20,
                    flexGrow = 3,
                    inputs = "hex",
                    enabled = not syncKeyboardColor,
                    -- visible = not syncKeyboardColor,
                    onChange = function(color)
                        noctalia.state.set("keyboard-color", color)
                    end,
                    onChangeEnd = function(color)
                        noctalia.state.set("keyboard-color", color)
                    end,
                }),
            }),
        }),
    })
end

function rerender() 
    panel.render(createPanel())
end

noctalia.state.watch("active-profile", function(profile)
    rerender()
end)

noctalia.state.watch("manual-fan-speed", function(speed)
    rerender()
end)

noctalia.state.watch("keyboard-brightness", function(brightness)
    rerender()
end)

noctalia.state.watch("keyboard-color", function(color)
    rerender()
end)

noctalia.state.watch("sync-keyboard-color", function(sync)
    rerender()
end)

noctalia.state.watch("dependencies-available", function(available)
    rerender()
end)

function onOpen()
    rerender()
end
