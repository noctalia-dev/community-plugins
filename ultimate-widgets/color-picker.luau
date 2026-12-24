--!nonstrict
local K = require("./lib/kit.luau")
local store = K.store("colors", { list = {}, format = "hex" })
local waiting, before, render = 0, nil, nil

local function rgb(hex)
    return tonumber(hex:sub(2, 3), 16), tonumber(hex:sub(4, 5), 16), tonumber(hex:sub(6, 7), 16)
end
local function format(hex)
    local r, g, b = rgb(hex)
    if store.data.format == "rgb" then
        return string.format("rgb(%d, %d, %d)", r, g, b)
    end
    if store.data.format == "hsl" then
        r, g, b = r / 255, g / 255, b / 255
        local hi, lo = math.max(r, g, b), math.min(r, g, b)
        local l, d, h, s = (hi + lo) / 2, hi - lo, 0, 0
        if d > 0 then
            s = d / (1 - math.abs(2 * l - 1))
            h = 60 * (hi == r and (g - b) / d % 6 or hi == g and (b - r) / d + 2 or (r - g) / d + 4)
        end
        return string.format("hsl(%d, %d%%, %d%%)", K.round(h), K.round(s * 100), K.round(l * 100))
    end
    return hex
end
local function add(hex)
    hex = hex:upper()
    for i, c in ipairs(store.data.list) do
        if c == hex then
            table.remove(store.data.list, i)
            break
        end
    end
    table.insert(store.data.list, 1, hex)
    while #store.data.list > 16 do
        table.remove(store.data.list)
    end
    store.save()
    noctalia.copyToClipboard(format(hex), "text/plain")
    render()
end

function render()
    local now = store.data.list[1]
    local out = {}
    if now then
        local r, g, b = rgb(now)
        local ink = (r * 299 + g * 587 + b * 114) / 1000 > 140 and "#000000" or "#ffffff"
        table.insert(
            out,
            ui.column({
                height = 70,
                radius = K.r(14),
                fill = now,
                align = "center",
                justify = "center",
                onClick = function()
                    noctalia.copyToClipboard(format(now), "text/plain")
                end,
            }, { K.text(format(now), 18, ink, "bold"), K.text("Click to copy", 10, ink) })
        )
        local shades = {}
        for i = 1, 9 do
            local k = i / 5
            local function mix(v)
                return math.floor(k <= 1 and v * k or v + (255 - v) * (k - 1))
            end
            local c = string.format("#%02X%02X%02X", mix(r), mix(g), mix(b))
            shades[i] = ui.box({
                key = "s" .. i,
                width = 30,
                height = 24,
                radius = K.r(7),
                fill = c,
                onClick = function()
                    add(c)
                end,
            })
        end
        table.insert(out, K.row(shades, { gap = 3, justify = "space_between" }))
        local old = {}
        for i = 2, #store.data.list do
            local c = store.data.list[i]
            table.insert(
                old,
                ui.box({
                    key = "o" .. i,
                    width = 32,
                    height = 32,
                    radius = K.r(10),
                    fill = c,
                    onClick = function()
                        add(c)
                    end,
                })
            )
        end
        if #old > 0 then
            table.insert(out, K.grid(old, 8, 5))
        end
        table.insert(
            out,
            K.chips({ { "hex", "HEX" }, { "rgb", "RGB" }, { "hsl", "HSL" } }, store.data.format, function(f)
                store.data.format = f
                store.save()
                render()
            end, { grow = true })
        )
    end
    table.insert(
        out,
        K.row({
            K.btn(waiting > 0 and "Click a pixel..." or "Pick from screen", function()
                before, waiting = noctalia.clipboardText(), 60
                K.msg("color-pick")
                render()
            end, { variant = "primary", glyph = "color-picker", flexGrow = 1 }),
            K.icon("palette", function()
                noctalia.openColorPicker(now or noctalia.getColor("primary") or "#FFFFFF", function(c)
                    if c then
                        add(c)
                    end
                end)
            end, { variant = "secondary", width = 32, height = 32 }),
        })
    )
    K.show("color-picker", "Color Picker", out)
end

store.changed = function()
    render()
end
render()
-- The shell copies the picked color, so watch the clipboard for it.
K.every(0.5, function()
    if waiting <= 0 then
        return
    end
    waiting -= 0.5
    local t = noctalia.clipboardText()
    if t and t ~= before and t:match("^#%x%x%x%x%x%x$") then
        waiting = 0
        add(t)
    elseif waiting <= 0 then
        render()
    end
end)
function update()
    K.tick()
end
