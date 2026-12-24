--!nonstrict
-- Text entry for the desktop widgets, which cannot take keyboard input themselves.
-- A widget publishes "prompt.request" and opens this panel; the answer goes back in
-- "prompt.result". See K.ask in lib/kit.luau.
local request, values = nil, {}

local function submit()
    if not request then
        return
    end
    noctalia.state.set("prompt.result", { id = request.id, values = values })
    request = nil
    panel.close()
end

local function render()
    if not request then
        return panel.render(ui.label({ text = "Open this from a widget.", color = "on_surface_variant" }))
    end
    local rows = {
        ui.row({ key = "head", gap = 10, align = "center" }, {
            ui.glyph({ name = request.glyph or "pencil", size = 20, color = "primary" }),
            ui.label({ text = request.title or "", fontSize = 16, fontWeight = "bold", flexGrow = 1 }),
            ui.button({
                glyph = "close",
                variant = "ghost",
                controlSize = "sm",
                onClick = function()
                    panel.close()
                end,
            }),
        }),
    }
    for i, f in ipairs(request.fields) do
        local id = request.id .. f.key
        if f.label then
            table.insert(
                rows,
                ui.label({ key = "l" .. id, text = f.label, fontSize = 12, color = "on_surface_variant" })
            )
        end
        table.insert(
            rows,
            ui.input({
                key = "i" .. id,
                value = f.value,
                placeholder = f.placeholder,
                focus = i == 1,
                password = f.password,
                multiline = f.multiline,
                height = f.multiline and 220 or nil,
                onChange = function(v)
                    values[f.key] = v
                end,
                onSubmit = function(v)
                    values[f.key] = v
                    submit()
                end,
            })
        )
        if f.multiline then
            table.insert(
                rows,
                ui.label({ key = "h" .. id, text = "Ctrl+Enter saves", fontSize = 11, color = "on_surface_variant" })
            )
        end
    end
    table.insert(
        rows,
        ui.row({ key = "foot", gap = 8, justify = "end" }, {
            ui.button({
                text = "Cancel",
                variant = "ghost",
                onClick = function()
                    panel.close()
                end,
            }),
            ui.button({ text = request.button or "Save", variant = "primary", onClick = submit }),
        })
    )
    panel.render(ui.column({ gap = 10, padding = 6 }, rows))
end

function onOpen()
    request = noctalia.state.get("prompt.request")
    values = {}
    if request then
        for _, f in ipairs(request.fields) do
            values[f.key] = f.value or ""
        end
    end
    render()
end

function onClose()
    request = nil
end
