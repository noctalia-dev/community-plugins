local state = {
    trigger = "",
    variants = {},
    index = 1,
}

local function tr(key)
    return noctalia.tr(key)
end

local function log(msg)
    noctalia.log("[quick-accentuation] " .. msg)
end

local function normalizeVariants(char, list)
    if type(list) ~= "table" or #list == 0 then
        return { char }
    end

    local out = {}
    for _, value in list do
        if type(value) == "string" and value ~= "" then
            table.insert(out, value)
        end
    end
    if #out == 0 then
        return { char }
    end
    return out
end

local function currentChar()
    local value = state.variants[state.index]
    if value == nil then
        return state.trigger
    end
    return value
end

local function activatorLabel()
    local key = noctalia.getConfig("activator_key")
    if type(key) ~= "string" or key == "" then
        return "Space"
    end
    key = string.lower(key)
    if key == " " or key == "spacebar" then
        return "Space"
    end
    return string.upper(string.sub(key, 1, 1)) .. string.sub(key, 2)
end

local function render()
    if state.trigger == "" or #state.variants == 0 then
        panel.render(ui.column({
            padding = 18,
            gap = 8,
            align = "center",
            justify = "center",
        }, {
            ui.label({
                text = tr("panel.no_trigger"),
                fontSize = 14,
                color = "on_surface",
            }),
        }))
        return
    end

    local chips = {}
    for i, char in state.variants do
        local selected = (i == state.index)
        table.insert(chips, ui.column({
            width = 42,
            height = 44,
            radius = 10,
            fill = selected and "primary" or "surface_container_high/0.85",
            align = "center",
            justify = "center",
        }, {
            ui.label({
                text = char,
                fontSize = 22,
                fontWeight = selected and "bold" or "normal",
                color = selected and "on_primary" or "on_surface",
            }),
        }))
    end

    local header = ui.row({
        gap = 10,
        align = "center",
        justify = "space_between",
    }, {
        ui.row({ gap = 8, align = "center" }, {
            ui.glyph({ name = "language", size = 18, color = "primary" }),
            ui.label({
                text = tr("panel.title") .. "  " .. string.upper(state.trigger),
                fontSize = 14,
                fontWeight = "bold",
                color = "on_surface",
            }),
        }),
        ui.label({
            text = currentChar(),
            fontSize = 28,
            fontWeight = "heavy",
            color = "primary",
        }),
    })

    local chipRow = ui.row({
        gap = 5,
        align = "center",
        justify = "center",
    }, chips)

    local function hintItem(width, color, children, actionText)
        local band = 6
        local side = 2
        return ui.column({
            width = width,
            gap = 8,
            align = "center",
            justify = "center",
        }, {
            ui.column({
                width = width,
                radius = 7,
                fill = color,
                align = "center",
            }, {
                ui.row({
                    width = width - side * 2,
                    height = 32,
                    radius = 6,
                    fill = "surface_container_highest",
                    border = color,
                    borderWidth = 1,
                    align = "center",
                    justify = "center",
                }, children),
                ui.row({ width = width, height = band }),
            }),
            ui.label({
                text = actionText,
                fontSize = 10,
                color = "on_surface",
                opacity = 0.8,
            }),
        })
    end

    local hint = ui.row({
        gap = 14,
        align = "center",
        justify = "center",
        wrap = true,
    }, {
        hintItem(110, "primary", {
            ui.label({
                text = activatorLabel(),
                fontSize = 11,
                color = "on_surface",
            }),
        }, tr("panel.hint_next")),
        hintItem(48, "error", {
            ui.label({
                text = "Esc",
                fontSize = 11,
                fontWeight = "bold",
                color = "on_surface",
            }),
        }, tr("panel.hint_cancel")),
        hintItem(110, "tertiary", {
            ui.label({
                text = "Backspace",
                fontSize = 11,
                color = "on_surface",
            }),
        }, tr("panel.hint_config")),
    })

    panel.render(ui.column({
        padding = 16,
        gap = 12,
        align = "stretch",
        justify = "center",
    }, {
        header,
        ui.separator({ thickness = 1, color = "outline_variant/0.25", spacing = 0 }),
        chipRow,
        hint,
    }))
end

local function parseContext(context)
    if type(context) ~= "string" or context == "" then
        return nil
    end

                local char, index_text, packed = string.match(context, "^([^|]*)|([^|]*)|(.*)$")
    if char == nil or char == "" or packed == nil then
        return nil
    end

    local variants = {}
    for value in string.gmatch(packed, "[^,]+") do
        if value ~= "" then
            table.insert(variants, value)
        end
    end
    variants = normalizeVariants(char, variants)

    local index = tonumber(index_text) or 1
    if index < 1 or index > #variants then
        index = 1
    end

    return {
        trigger = string.sub(char, 1, 1),
        variants = variants,
        index = index,
    }
end

function onOpen(context)
    local parsed = parseContext(context)
    if parsed == nil then
        state.trigger = ""
        state.variants = {}
        state.index = 1
        render()
        return
    end

    state.trigger = parsed.trigger
    state.variants = parsed.variants
    state.index = parsed.index
    log("panel opened (" .. #state.variants .. " variants)")
    render()
end

function onClose()
    state.trigger = ""
    state.variants = {}
    state.index = 1
end

function onIpc(event, payload)
    if event == "cycle" then
        if #state.variants == 0 then
            return
        end
        local requested = tonumber(payload)
        if requested ~= nil and requested >= 1 and requested <= #state.variants then
            state.index = math.floor(requested)
        else
            state.index = (state.index % #state.variants) + 1
        end
        render()
    elseif event == "prev" then
        if #state.variants == 0 then
            return
        end
        state.index = state.index - 1
        if state.index < 1 then
            state.index = #state.variants
        end
        render()
    elseif event == "close" then
        panel.close()
    elseif event == "status" then
        log("panel status index=" .. tostring(state.index) .. " variants=" .. tostring(#state.variants))
    else
        log("unknown ipc event: " .. tostring(event))
    end
end
