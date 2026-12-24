--!nonstrict
local K = require("./lib/kit.luau")
local base, show = K.cfg("base", "USD"):upper(), K.cfg("currencies", {})
local store = K.store("currency", { amount = 100 })
local rates, date, err, job, render = nil, nil, nil, nil, nil

function render()
    local rows = {
        K.tile(
            {
                K.badge(base),
                K.space(),
                K.text(K.comma(store.data.amount, store.data.amount % 1 == 0 and 0 or 2), 24, "on_surface", "bold"),
                K.glyph("pencil", 14, K.muted),
            },
            {
                fill = K.alpha(K.accent, 0.12),
                onClick = function()
                    K.ask1("Amount in " .. base, "coins", "100", tostring(store.data.amount), function(v)
                        local n = tonumber((v:gsub(",", "")))
                        if n then
                            store.data.amount = n
                            store.save()
                            render()
                        end
                    end, "Convert")
                end,
            }
        ),
    }
    for _, c in ipairs(show) do
        c = c:upper()
        local r = rates and rates[c]
        if c ~= base then
            table.insert(
                rows,
                K.tile(
                    {
                        K.text(c, 13, "on_surface", "bold"),
                        K.note(
                            r and "1 " .. base .. " = " .. string.format("%.5g", r) or rates and "Not available" or ""
                        ),
                        K.space(),
                        r and K.text(K.comma(store.data.amount * r, 2), 16, K.accent, "bold") or nil,
                    },
                    {
                        key = c,
                        onClick = r and function()
                            noctalia.copyToClipboard(string.format("%.2f", store.data.amount * r), "text/plain")
                        end or nil,
                    }
                )
            )
        end
    end
    table.insert(rows, K.note(err or date and "European Central Bank rates, " .. date or "Loading..."))
    K.show("coins", "Currency", rows, { gap = 6 })
end

store.changed = function()
    render()
end
render()
job = K.every(6 * 3600, function()
    K.get("https://api.frankfurter.dev/v1/latest?base=" .. K.enc(base), function(d, e)
        if d and d.rates then
            rates, date, err = d.rates, d.date, nil
        else
            err = e
            if job then
                job.soon(120)
            end
        end
        render()
    end)
end)
function update()
    K.tick()
end
