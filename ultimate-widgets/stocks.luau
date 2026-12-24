--!nonstrict
local K = require("./lib/kit.luau")
local symbols = K.cfg("symbols", {})
local data, errs, job = {}, {}, nil

local function render()
    local rows = {}
    for i, sym in ipairs(symbols) do
        local d = data[sym]
        if d then
            local up = d.change >= 0
            local color = up and "tertiary" or "error"
            table.insert(
                rows,
                K.tile({
                    K.col({ K.text(sym, 13, "on_surface", "bold"), K.line(d.name, 84, 10, K.muted) }, { gap = 0 }),
                    K.space(),
                    #d.line > 3 and K.graph(d.line, color, 30, { width = 70, raw = true, lineWidth = 1.5 }) or nil,
                    K.col(
                        {
                            K.text(K.comma(d.price, 2), 13, "on_surface", "bold"),
                            K.text(string.format("%+.2f%%", d.change), 11, color, "bold"),
                        },
                        { gap = 0, align = "end", width = 74 }
                    ),
                }, {
                    key = sym,
                    onClick = function()
                        K.open("https://finance.yahoo.com/quote/" .. K.enc(sym))
                    end,
                })
            )
        else
            table.insert(
                rows,
                K.tile(
                    { K.text(sym, 13, "on_surface", "bold"), K.space(), K.note(errs[sym] or "Loading...") },
                    { key = sym }
                )
            )
        end
    end
    if #rows == 0 then
        rows = { K.empty("chart-line", "Add ticker symbols in this widget's settings.") }
    end
    K.show(
        "chart-line",
        "Stocks",
        rows,
        { gap = 6, right = { K.icon("refresh", function()
            job.now()
        end) } }
    )
end

local function fetch()
    for _, sym in ipairs(symbols) do
        K.get(
            "https://query1.finance.yahoo.com/v8/finance/chart/" .. K.enc(sym) .. "?range=1d&interval=15m",
            function(d, e)
                local r = d and d.chart and d.chart.result and d.chart.result[1]
                if r and r.meta.regularMarketPrice then
                    local m, close =
                        r.meta,
                        r.indicators and r.indicators.quote and r.indicators.quote[1] and r.indicators.quote[1].close
                            or {}
                    local lo, hi, pts, line = math.huge, -math.huge, {}, {}
                    for j = 1, #(r.timestamp or {}) do
                        if type(close[j]) == "number" then
                            table.insert(pts, close[j])
                            lo, hi = math.min(lo, close[j]), math.max(hi, close[j])
                        end
                    end
                    for j, v in ipairs(pts) do
                        line[j] = hi > lo and 0.1 + (v - lo) / (hi - lo) * 0.8 or 0.5
                    end
                    local prev = m.chartPreviousClose or m.previousClose or m.regularMarketPrice
                    data[sym] = {
                        name = m.shortName or m.longName or "",
                        price = m.regularMarketPrice,
                        change = (m.regularMarketPrice / prev - 1) * 100,
                        line = line,
                    }
                else
                    errs[sym] = e or "Not found"
                    if job then
                        job.soon(120)
                    end
                end
                render()
            end
        )
    end
end

render()
job = K.every(300, fetch)
function update()
    K.tick()
end
