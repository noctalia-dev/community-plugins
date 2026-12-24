--!nonstrict
local K = require("./lib/kit.luau")
local ids, cur = K.cfg("coins", {}), K.cfg("currency", "usd")
local data, err, job
local SIGN = { usd = "$", eur = "€", gbp = "£", jpy = "¥" }

local function render()
    local rows = {}
    for _, d in ipairs(data or {}) do
        local change = tonumber(d.price_change_percentage_24h) or 0
        local color = change >= 0 and "tertiary" or "error"
        local src, line, lo, hi = d.sparkline_in_7d and d.sparkline_in_7d.price or {}, {}, math.huge, -math.huge
        for i = 1, #src, 4 do
            lo, hi = math.min(lo, src[i]), math.max(hi, src[i])
        end
        for i = 1, #src, 4 do
            table.insert(line, hi > lo and 0.1 + (src[i] - lo) / (hi - lo) * 0.8 or 0.5)
        end
        local p = d.current_price
        table.insert(
            rows,
            K.tile({
                K.col(
                    { K.text(string.upper(d.symbol), 13, "on_surface", "bold"), K.line(d.name, 80, 10, K.muted) },
                    { gap = 0 }
                ),
                K.space(),
                #line > 3 and K.graph(line, color, 30, { width = 74, raw = true, lineWidth = 1.5 }) or nil,
                K.col(
                    {
                        K.text(
                            (SIGN[cur] or "") .. K.comma(p, p < 1 and 4 or p < 1000 and 2 or 0),
                            13,
                            "on_surface",
                            "bold"
                        ),
                        K.text(string.format("%+.1f%%", change), 11, color, "bold"),
                    },
                    { gap = 0, align = "end", width = 74 }
                ),
            }, {
                key = d.id,
                onClick = function()
                    K.open("https://www.coingecko.com/en/coins/" .. d.id)
                end,
            })
        )
    end
    if #rows == 0 then
        rows = {
            K.empty(
                "currency-bitcoin",
                err
                    or (#ids == 0 and "Add coins in this widget's settings.")
                    or data and "None of these coins were found."
                    or "Loading..."
            ),
        }
    end
    K.show(
        "currency-bitcoin",
        "Crypto",
        rows,
        { gap = 6, right = { K.icon("refresh", function()
            job.now()
        end) } }
    )
end

local function fetch()
    if #ids == 0 then
        return render()
    end
    K.get(
        "https://api.coingecko.com/api/v3/coins/markets?vs_currency="
            .. cur
            .. "&ids="
            .. K.enc(table.concat(ids, ","))
            .. "&sparkline=true",
        function(d, e)
            if d then
                data, err = d, nil
            else
                err = e
                if job then
                    job.soon(120)
                end
            end
            render()
        end
    )
end

render()
job = K.every(300, fetch)
function update()
    K.tick()
end
