--!nonstrict
local K = require("./lib/kit.luau").sized()
local style, date = K.cfg("style", "stacked"), K.cfg("show_date", true)
local seconds = K.cfg("show_seconds", false) and K.size ~= "small"

-- Seven days with today marked, for the large size.
local function week(t)
    local cells = {}
    for i = -3, 3 do
        local d = os.time({ year = t.year, month = t.month, day = t.day + i, hour = 12 })
        local on = i == 0
        cells[i + 4] = ui.column(
            {
                key = "w" .. i,
                width = 40,
                height = 50,
                radius = K.r(12),
                align = "center",
                justify = "center",
                fill = on and K.accent or K.soft,
            },
            {
                K.text(os.date("%a", d):sub(1, 2), 10, on and K.on(K.accent) or K.muted, "medium"),
                K.text(tonumber(os.date("%d", d)), 14, on and K.on(K.accent) or "on_surface", "bold"),
            }
        )
    end
    return ui.row({ key = "week", gap = 4 }, cells)
end

-- Large digits without the tall line box around them, so they can sit close together.
local function big(text, size, color, weight)
    return ui.column(
        { height = size * 0.78, align = "center" },
        { K.text(text, size, color, weight, { translateY = -0.32 * size }) }
    )
end

local function digits(h, m, s, w, tall, font, gap)
    local cells, all = {}, string.format("%02d", tonumber(h)) .. m .. s
    for i = 1, #all do
        cells[i] = ui.column(
            {
                key = "d" .. i,
                width = w,
                height = tall,
                radius = K.r(12),
                align = "center",
                justify = "center",
                fill = i <= 2 and K.alpha(K.accent, 0.2) or K.soft,
            },
            { K.text(all:sub(i, i), font, i <= 2 and K.accent or "on_surface", "bold", { baseline = "inkCentered" }) }
        )
    end
    return cells, gap
end

local function render()
    local t = os.date("*t")
    local h = K.is24() and string.format("%02d", t.hour) or tostring((t.hour + 11) % 12 + 1)
    local m, s = string.format("%02d", t.min), string.format("%02d", t.sec)
    local ampm = not K.is24() and (t.hour < 12 and "AM" or "PM") or nil
    local small, large = K.size == "small", K.size == "large"
    local day = os.date(small and "%a, %b " or "%A, %B ") .. t.day
    local out = {}
    if style == "stacked" then
        local size = large and 112 or 72
        table.insert(
            out,
            K.row({
                K.col(
                    { big(h, size, K.accent, "heavy"), big(m, size, "on_surface", "heavy") },
                    { gap = large and 12 or 8, align = "center" }
                ),
                (date or seconds or ampm)
                        and K.col({
                            date and K.text(os.date("%a"):upper(), small and 11 or 16, K.accent, "bold") or nil,
                            date and K.text(t.day, small and 20 or 34, "on_surface", "bold") or nil,
                            date and not small and K.text(os.date("%B"), 14, K.muted) or nil,
                            (seconds or ampm)
                                    and K.row(
                                        { seconds and K.badge(s .. "s") or nil, ampm and K.badge(ampm) or nil },
                                        { gap = 4 }
                                    )
                                or nil,
                        }, { gap = 0 })
                    or nil,
            }, { gap = small and 10 or 26 })
        )
    elseif style == "tiles" then
        if small then
            table.insert(out, K.grid(digits(h, m, "", 50, date and 50 or 58, 34), 2, 5))
        else
            local cells =
                digits(h, m, seconds and s or "", seconds and 44 or 60, large and 100 or 80, seconds and 40 or 52)
            table.insert(cells, 3, K.text(":", 26, K.muted, "bold", { key = "c1" }))
            if seconds then
                table.insert(cells, 6, K.text(":", 26, K.muted, "bold", { key = "c2" }))
            end
            table.insert(out, K.row(cells, { gap = 4 }))
        end
        if date then
            table.insert(
                out,
                K.text(
                    small and day .. (ampm and " " .. ampm or "") or day .. (ampm and "  ·  " .. ampm or ""),
                    small and 11 or 15,
                    K.muted,
                    "medium"
                )
            )
        end
    else
        local size = small and 40 or large and 88 or 74
        table.insert(
            out,
            K.row(
                {
                    big(h, size, K.accent, "bold"),
                    big(":", size, K.muted, "light"),
                    big(m, size, "on_surface", "light"),
                    seconds and K.text(s, 22, K.muted, "medium") or nil,
                    ampm and not small and K.text(ampm, 18, K.muted) or nil,
                },
                { gap = small and 3 or 6, justify = "center" }
            )
        )
        if small and ampm then
            table.insert(out, K.badge(ampm))
        end
        if date then
            table.insert(out, K.text(day, small and 12 or large and 18 or 16, K.muted, "medium"))
        end
    end
    if large then
        table.insert(out, week(t))
    end
    K.frame(out, { gap = small and 6 or large and 22 or 14, align = "center", justify = "center" })
end

K.every(1, render)
function update()
    K.tick()
end
