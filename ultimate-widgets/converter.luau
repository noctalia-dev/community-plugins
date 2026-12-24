--!nonstrict
local K = require("./lib/kit.luau")
local KINDS = {
    {
        "Length",
        "ruler-2",
        {
            { "mm", 0.001 },
            { "cm", 0.01 },
            { "m", 1 },
            { "km", 1000 },
            { "in", 0.0254 },
            { "ft", 0.3048 },
            { "yd", 0.9144 },
            { "mi", 1609.344 },
        },
    },
    {
        "Weight",
        "weight",
        {
            { "g", 0.001 },
            { "kg", 1 },
            { "t", 1000 },
            { "oz", 0.028349523125 },
            { "lb", 0.45359237 },
            { "st", 6.35029318 },
        },
    },
    { "Temp", "temperature", { { "°C" }, { "°F" }, { "K" } } },
    {
        "Volume",
        "cup",
        {
            { "ml", 0.001 },
            { "l", 1 },
            { "tsp", 0.00492892159375 },
            { "tbsp", 0.01478676478125 },
            { "cup", 0.2365882365 },
            { "pt", 0.473176473 },
            { "gal", 3.785411784 },
        },
    },
    { "Speed", "gauge", { { "km/h", 1 / 3.6 }, { "mph", 0.44704 }, { "m/s", 1 }, { "kn", 1852 / 3600 } } },
    {
        "Data",
        "database",
        {
            { "KB", 1e3 },
            { "MB", 1e6 },
            { "GB", 1e9 },
            { "TB", 1e12 },
            { "MiB", 2 ^ 20 },
            { "GiB", 2 ^ 30 },
            { "TiB", 2 ^ 40 },
        },
    },
}
local START = { { 4, 5 }, { 2, 5 }, { 1, 2 }, { 5, 1 }, { 1, 2 }, { 3, 6 } }
local store = K.store("converter", { kind = 1, from = START[1][1], to = START[1][2], value = 1 })
local render

local function convert(kind, v, a, b)
    if kind == 3 then
        local c = a == 1 and v or a == 2 and (v - 32) / 1.8 or v - 273.15
        return b == 1 and c or b == 2 and c * 1.8 + 32 or c + 273.15
    end
    local u = KINDS[kind][3]
    return v * u[a][2] / u[b][2]
end
local function save()
    store.save()
    render()
end

function render()
    local d = store.data
    local units = KINDS[d.kind][3]
    local tabs = {}
    for i, k in ipairs(KINDS) do
        local on = i == d.kind
        tabs[i] = ui.column(
            {
                key = "t" .. i,
                width = 45,
                height = 42,
                radius = K.r(12),
                align = "center",
                justify = "center",
                gap = 1,
                fill = on and K.accent or K.soft,
                onClick = function()
                    d.kind, d.from, d.to = i, START[i][1], START[i][2]
                    save()
                end,
            },
            {
                K.glyph(k[2], 17, on and K.on(K.accent) or "on_surface"),
                K.text(k[1], 8, on and K.on(K.accent) or K.muted, "bold"),
            }
        )
    end
    local function picker(which)
        local chips = {}
        for i, u in ipairs(units) do
            local on = d[which] == i
            chips[i] = ui.row({
                key = which .. i,
                width = 70,
                height = 24,
                radius = K.r(8),
                align = "center",
                justify = "center",
                fill = on and K.alpha(K.accent, 0.25) or K.soft,
                onClick = function()
                    d[which] = i
                    save()
                end,
            }, { K.text(u[1], 11, on and K.accent or "on_surface", on and "bold" or "normal") })
        end
        return K.grid(chips, 4, 5)
    end
    local function number(n)
        return (string.format("%.7g", n))
    end
    K.show(
        "transform",
        "Converter",
        {
            K.row(tabs, { justify = "space_between", gap = 5 }),
            K.tile(
                {
                    K.icon("minus", function()
                        d.value -= 1
                        save()
                    end),
                    K.space(),
                    K.text(number(d.value), 24, "on_surface", "bold"),
                    K.text(units[d.from][1], 14, K.muted),
                    K.space(),
                    K.icon("plus", function()
                        d.value += 1
                        save()
                    end),
                },
                {
                    onClick = function()
                        K.ask1("Value to convert", "transform", "12.5", number(d.value), function(v)
                            local n = tonumber((v:gsub(",", ".")))
                            if n then
                                d.value = n
                                save()
                            end
                        end, "Convert")
                    end,
                }
            ),
            picker("from"),
            K.row({
                ui.separator({ flexGrow = 1, color = "on_surface/0.1" }),
                K.icon("arrows-exchange", function()
                    d.from, d.to = d.to, d.from
                    save()
                end),
                ui.separator({ flexGrow = 1, color = "on_surface/0.1" }),
            }),
            K.row(
                {
                    K.text(number(convert(d.kind, d.value, d.from, d.to)), 28, K.accent, "bold"),
                    K.text(units[d.to][1], 15, K.muted),
                },
                { justify = "center" }
            ),
            picker("to"),
        },
        {
            gap = 8,
            right = {
                K.icon("copy", function()
                    noctalia.copyToClipboard(number(convert(d.kind, d.value, d.from, d.to)), "text/plain")
                end),
            },
        }
    )
end

store.changed = function()
    render()
end
render()
