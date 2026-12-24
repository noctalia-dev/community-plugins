--!nonstrict
local K = require("./lib/kit.luau").sized()
local calc = require("./lib/calc.luau")
local store = K.store("calculator", { history = {} })
local expr, result, fresh, render = "", nil, false, nil

local function fmt(n)
    if n ~= n then
        return "Not a number"
    elseif n == math.huge or n == -math.huge then
        return "Too large"
    end
    if n == math.floor(n) and math.abs(n) < 1e15 then
        return K.comma(n, 0)
    end
    local s = string.format("%.10g", n)
    local int, frac = s:match("^(-?%d+)(%.%d+)$")
    return int and (int == "-0" and "-0" or K.comma(tonumber(int), 0)) .. frac or s
end
local function plain(n)
    return string.format("%.12g", n)
end

local function equals()
    local v, e = calc(expr)
    if not v then
        result = e
        return render()
    end
    table.insert(store.data.history, 1, { e = expr, v = plain(v) })
    while #store.data.history > 20 do
        table.remove(store.data.history)
    end
    store.save()
    expr, result, fresh = plain(v), nil, true
    render()
end
local function press(k)
    result = nil
    if k == "C" then
        expr = ""
    elseif k == "back" then
        expr = expr:gsub("[%z\1-\127\194-\244][\128-\191]*$", "")
    elseif k == "=" then
        return equals()
    else
        -- A digit after a result starts over; an operator continues from it.
        if fresh and k:match("^[%d.(]") then
            expr = ""
        end
        expr ..= k
    end
    fresh = false
    render()
end

local KEYS = {
    { "C", "error" },
    { "(", "op" },
    { ")", "op" },
    { "÷", "op" },
    { "7" },
    { "8" },
    { "9" },
    { "×", "op" },
    { "4" },
    { "5" },
    { "6" },
    { "-", "op" },
    { "1" },
    { "2" },
    { "3" },
    { "+", "op" },
    { "0" },
    { "." },
    { "%", "op" },
    { "=", "eq" },
}

function render()
    local live = not fresh and expr ~= "" and calc(expr)
    local keys = {}
    for i, k in ipairs(KEYS) do
        local kind = k[2]
        keys[i] = ui.column(
            {
                key = "k" .. i,
                width = 72,
                height = 36,
                radius = K.r(12),
                align = "center",
                justify = "center",
                fill = kind == "eq" and K.accent
                    or kind == "op" and K.alpha(K.accent, 0.16)
                    or kind == "error" and "error/0.16"
                    or K.soft,
                onClick = function()
                    press(k[1])
                end,
            },
            {
                K.text(
                    k[1],
                    17,
                    kind == "eq" and K.on(K.accent)
                        or kind == "op" and K.accent
                        or kind == "error" and "error"
                        or "on_surface",
                    "medium"
                ),
            }
        )
    end
    local pad = ui.column({ key = "pad", width = 308, gap = 6 }, {
        K.box(
            {
                K.text(
                    expr == "" and "0" or #expr > 17 and "…" .. expr:sub(-16) or expr,
                    26,
                    "on_surface",
                    "bold",
                    { maxLines = 1 }
                ),
                K.text(
                    result or live and expr:find("[^%d.]") and "= " .. fmt(live) or " ",
                    12,
                    result and "error" or K.accent,
                    "medium"
                ),
            },
            { align = "end", gap = 0, padding = 6, paddingH = 12 }
        ),
        K.grid(keys, 4, 6),
    })
    local tools = {
        K.icon("keyboard", function()
            K.ask1("Calculate", "calculator", "sqrt(2) * 3^2 + 10%", expr, function(v)
                expr, fresh = v, false
                equals()
            end, "Calculate")
        end),
        K.icon("copy", function()
            local v = calc(expr)
            noctalia.copyToClipboard(v and plain(v) or expr, "text/plain")
        end),
        K.icon("backspace", function()
            press("back")
        end),
    }
    if K.size == "large" then
        return K.show("calculator", "Calculator", { pad }, { gap = 6, right = tools })
    end
    local rows = {}
    for i = 1, math.min(6, #store.data.history) do
        local h = store.data.history[i]
        rows[i] = ui.column({
            key = "h" .. i,
            width = 324,
            height = 42,
            align = "end",
            justify = "center",
            paddingH = 10,
            radius = K.r(10),
            fill = K.soft,
            onClick = function()
                expr, result, fresh = h.v, nil, true
                render()
            end,
        }, { K.line(h.e, 300, 10, K.muted), K.line("= " .. fmt(tonumber(h.v)), 300, 13, "on_surface", "bold") })
    end
    if #rows == 0 then
        rows[1] = K.empty("history", "Your results show up here. Click one to use it again.")
    end
    K.show(
        "calculator",
        "Calculator",
        {
            ui.row(
                { key = "sides", gap = 28 },
                { pad, ui.column({ key = "history", width = 324, height = K.ih - 30, gap = 4 }, rows) }
            ),
        },
        { gap = 6, right = tools }
    )
end

store.changed = function()
    render()
end
render()
