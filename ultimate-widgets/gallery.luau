--!nonstrict
-- Lists every widget and adds it to the desktop, since the editor's own menu gets long.
local K = "jgarza/ultimate-widgets"
local catalog = require("./lib/catalog.luau")
local cat, query, placed, order, busy, render = "all", "", {}, {}, false, nil

local function msg(...)
    return { "noctalia", "msg", ... }
end
local function refresh()
    placed, order = {}, {}
    for _, id in ipairs(noctalia.getSetting("desktop_widgets.widget_order") or {}) do
        table.insert(order, id)
    end
    for id, w in pairs(noctalia.getSetting("desktop_widgets.widget") or {}) do
        local kind = type(w) == "table"
            and type(w.type) == "string"
            and w.type:sub(1, #K + 1) == K .. ":"
            and w.type:sub(#K + 2)
        if kind then
            placed[kind] = (placed[kind] or 0) + 1
        end
    end
end

-- Grid cells of 160 px with 16 px between them; the same numbers as K.SIZES in lib/kit.luau.
local SIZES = {
    small = { 160, 160, "S", "Small" },
    medium = { 336, 160, "M", "Medium" },
    large = { 336, 336, "L", "Large" },
    xlarge = { 688, 336, "XL", "Extra large" },
    free = { 336, 336, "Free", "Free: grows with the list" },
}

-- The first grid spot, row by row, that touches no other widget.
local function slot(out, size, taken)
    local boxes = {}
    for _, o in ipairs(taken) do
        local s = SIZES[type(o.settings) == "table" and o.settings.size or ""]
        local bw, bh = tonumber(o.box_width) or 0, tonumber(o.box_height) or 0
        -- 0 means the widget was never resized by hand.
        if bw <= 0 or bh <= 0 then
            bw, bh = s and s[1] or 340, s and s[2] or 320
        end
        table.insert(boxes, { o.cx - bw / 2, o.cy - bh / 2, o.cx + bw / 2, o.cy + bh / 2 })
    end
    local w, h = size[1], size[2]
    local cols, rows = (out.width - 32) // 176, (out.height - 96) // 176
    local left, top = (out.width - cols * 176 + 16) // 16 * 8, (out.height - rows * 176 + 16) // 16 * 8
    for r = 0, rows - (h + 16) // 176 do
        for c = 0, cols - (w + 16) // 176 do
            local x, y, free = left + c * 176, top + r * 176, true
            for _, b in ipairs(boxes) do
                if x < b[3] + 8 and x + w > b[1] - 8 and y < b[4] + 8 and y + h > b[2] - 8 then
                    free = false
                    break
                end
            end
            if free then
                return x + w / 2, y + h / 2
            end
        end
    end
end

local function add(w, size)
    if busy then
        return
    end
    busy = true
    refresh()
    local out
    for _, o in ipairs(noctalia.outputs()) do
        if o.name == noctalia.focusedOutputName() then
            out = o
        end
    end
    if not out then
        busy = false
        return noctalia.notifyError("No screen found")
    end
    -- Use the spot that is farthest from every widget already there.
    local taken, cx, cy, far = {}, out.width / 2, out.height / 2, -1
    for _, o in pairs(noctalia.getSetting("desktop_widgets.widget") or {}) do
        if type(o) == "table" and o.output == out.name and tonumber(o.cx) and tonumber(o.cy) then
            table.insert(taken, o)
        end
    end
    for gx = 0, 8 do
        for gy = 0, 4 do
            local x, y = 200 + (out.width - 400) * gx / 8, 220 + (out.height - 440) * gy / 4
            local near = 1e9
            for _, o in ipairs(taken) do
                near = math.min(near, ((o.cx - x) / 1.2) ^ 2 + (o.cy - y) ^ 2)
            end
            if near > far then
                cx, cy, far = x, y, near
            end
        end
    end
    if size then
        local x, y = slot(out, SIZES[size], taken)
        if x then
            cx, cy = x, y
        end
    end
    local id = string.format("uw-%s-%x", w.id, math.floor(noctalia.nowMs()) % 0x100000000)
    local value = string.format(
        '{ type = "%s:%s", output = "%s", cx = %.1f, cy = %.1f, placement_width = %.1f, placement_height = %.1f%s }',
        K,
        w.id,
        out.name,
        cx,
        cy,
        out.width,
        out.height,
        size and string.format(', settings = { size = "%s" }', size) or ""
    )
    table.insert(order, id)
    local ids = {}
    for i, o in ipairs(order) do
        ids[i] = noctalia.json.encode(o)
    end
    local function fail(r)
        busy = false
        noctalia.notifyError("Could not add " .. w.name, r.stderr ~= "" and r.stderr or r.stdout)
        render()
    end
    noctalia.runAsync(msg("config-set", "desktop_widgets.widget." .. id, value), function(r)
        if r.exitCode ~= 0 then
            return fail(r)
        end
        noctalia.runAsync(
            msg("config-set", "desktop_widgets.widget_order", "[" .. table.concat(ids, ", ") .. "]"),
            function(r2)
                if r2.exitCode ~= 0 then
                    return fail(r2)
                end
                busy = false
                placed[w.id] = (placed[w.id] or 0) + 1
                render()
            end
        )
    end)
end

function render()
    local tabs = { { id = "all", name = "All", glyph = "apps" } }
    for _, c in ipairs(catalog.categories) do
        table.insert(tabs, c)
    end
    local side = {}
    for i, c in ipairs(tabs) do
        local on = c.id == cat and query == ""
        side[i] = ui.row(
            {
                key = c.id,
                gap = 9,
                paddingH = 10,
                paddingV = 8,
                radius = 10,
                align = "center",
                fill = on and "primary" or "surface/0",
                onClick = function()
                    cat = c.id
                    query = ""
                    render()
                end,
            },
            {
                ui.glyph({ name = c.glyph, size = 16, color = on and "on_primary" or "primary" }),
                ui.label({
                    text = c.name,
                    fontSize = 13,
                    color = on and "on_primary" or "on_surface",
                    fontWeight = on and "bold" or "normal",
                }),
            }
        )
    end
    local found = {}
    for _, w in ipairs(catalog.widgets) do
        if query ~= "" then
            local s = noctalia.fuzzyScore(query, w.name .. " " .. w.id .. " " .. w.desc)
            local direct = (w.name .. " " .. w.id .. " " .. w.desc):lower():find(query:lower(), 1, true)
            if direct or (s and #query > 2 and (w.name:lower():find(query:sub(1, 3):lower(), 1, true))) then
                table.insert(found, w)
            end
        elseif cat == "all" or w.cat == cat then
            table.insert(found, w)
        end
    end
    local rows = {}
    for i = 1, #found, 2 do
        local pair, tall = {}, found[i].sizes or found[i + 1] and found[i + 1].sizes
        for j = i, math.min(i + 1, #found) do
            local w = found[j]
            local sizes = {}
            for n, z in ipairs(w.sizes or {}) do
                sizes[n] = ui.row({
                    key = z,
                    tooltip = "Add " .. SIZES[z][4],
                    fill = "primary/0.18",
                    radius = 8,
                    height = 24,
                    width = z == "free" and 42 or 32,
                    align = "center",
                    justify = "center",
                    onClick = function()
                        add(w, z)
                    end,
                }, {
                    ui.label({ text = SIZES[z][3], fontSize = 11, fontWeight = "bold", color = "primary" }),
                })
            end
            table.insert(
                pair,
                ui.row(
                    {
                        key = w.id,
                        width = 264,
                        height = tall and 98 or 68,
                        gap = 10,
                        padding = 10,
                        radius = 14,
                        align = "center",
                        fill = "on_surface/0.06",
                    },
                    {
                        ui.column(
                            {
                                width = 36,
                                height = 36,
                                radius = 11,
                                fill = "primary/0.16",
                                align = "center",
                                justify = "center",
                            },
                            { ui.glyph({ name = w.glyph, size = 19, color = "primary" }) }
                        ),
                        ui.column(
                            { gap = 1, width = w.sizes and 198 or 152 },
                            {
                                ui.label({
                                    text = w.name .. (placed[w.id] and "  •" or ""),
                                    fontSize = 13,
                                    fontWeight = "bold",
                                    maxWidth = 152,
                                    maxLines = 1,
                                }),
                                ui.label({
                                    text = w.desc,
                                    fontSize = 11,
                                    color = "on_surface_variant",
                                    maxWidth = w.sizes and 198 or 152,
                                    maxLines = 2,
                                }),
                                w.sizes and ui.row({ key = "sizes", gap = 4, paddingV = 3 }, sizes)
                                    or ui.spacer({ key = "sizes" }),
                            }
                        ),
                        not w.sizes and ui.button({
                            glyph = placed[w.id] and "check" or "plus",
                            variant = placed[w.id] and "secondary" or "primary",
                            width = 32,
                            height = 32,
                            tooltip = placed[w.id] and "Add another" or "Add to desktop",
                            onClick = function()
                                add(w)
                            end,
                        }) or ui.spacer({ key = "none" }),
                    }
                )
            )
        end
        table.insert(rows, ui.row({ key = "r" .. i, gap = 8 }, pair))
    end
    if #rows == 0 then
        table.insert(rows, ui.label({ key = "none", text = "No widget matches.", color = "on_surface_variant" }))
    end
    panel.render(ui.column({ gap = 12, padding = 4 }, {
        ui.row({ key = "head", gap = 10, align = "center" }, {
            ui.glyph({ name = "layout-dashboard", size = 22, color = "primary" }),
            ui.label({ text = "Widget Gallery", fontSize = 18, fontWeight = "bold" }),
            ui.label({ text = #catalog.widgets .. " widgets", fontSize = 12, color = "on_surface_variant" }),
            ui.spacer({ flexGrow = 1 }),
            ui.button({
                glyph = "pencil",
                text = "Arrange",
                variant = "secondary",
                controlSize = "sm",
                tooltip = "Move, resize, set up or delete widgets",
                onClick = function()
                    panel.close()
                    noctalia.runAsync(msg("desktop-widgets-edit"))
                end,
            }),
            ui.button({
                glyph = "close",
                variant = "ghost",
                controlSize = "sm",
                onClick = function()
                    panel.close()
                end,
            }),
        }),
        ui.input({
            key = "search",
            placeholder = "Search widgets",
            focus = true,
            onChange = function(v)
                query = v
                render()
            end,
        }),
        ui.row(
            { key = "main", gap = 14, height = 496, align = "stretch" },
            {
                ui.column({ key = "side", gap = 2, width = 165 }, side),
                ui.scroll({ key = "list-" .. cat, flexGrow = 1, gap = 8 }, rows),
            }
        ),
    }))
end

function onOpen(context)
    refresh()
    query = ""
    if context and context ~= "" then
        cat = context
    end
    render()
end
function onConfigChanged()
    refresh()
    render()
end
