--!nonstrict
-- Carriers have no free tracking API, so this keeps your numbers and opens the carrier's page.
local K = require("./lib/kit.luau")
local store = K.store("packages", { list = {} })
local render
local CARRIERS = {
    { "UPS", { "^1Z%w%w%w%w%w%w%w%w%w%w%w%w%w%w%w%w$" }, "https://www.ups.com/track?tracknum=" },
    {
        "USPS",
        { "^9[1-5]" .. ("%d"):rep(18) .. "%d*$", "^%u%u" .. ("%d"):rep(9) .. "US$" },
        "https://tools.usps.com/go/TrackConfirmAction?tLabels=",
    },
    {
        "FedEx",
        { "^" .. ("%d"):rep(12) .. "$", "^" .. ("%d"):rep(15) .. "$" },
        "https://www.fedex.com/fedextrack/?trknbr=",
    },
    { "Amazon", { "^TBA%d+$" }, "https://track.amazon.com/tracking/" },
    { "DHL", { "^" .. ("%d"):rep(10) .. "$", "^JD%d+$" }, "https://www.dhl.com/en/express/tracking.html?AWB=" },
}
local function carrier(n)
    for _, c in ipairs(CARRIERS) do
        for _, p in ipairs(c[2]) do
            if n:match(p) then
                return c[1], c[3]
            end
        end
    end
    return "Other", "https://parcelsapp.com/en/tracking/"
end

local function add()
    K.ask(
        "Track a package",
        "package",
        {
            { key = "name", label = "What is it?", placeholder = "New keyboard" },
            { key = "n", label = "Tracking number", placeholder = "1Z..." },
        },
        function(v)
            local n = v.n:gsub("%s", ""):upper()
            if n == "" then
                return
            end
            table.insert(store.data.list, 1, { name = K.trim(v.name), n = n, at = os.time() })
            store.save()
            render()
        end,
        "Add"
    )
end

function render()
    local rows = {}
    for i, p in ipairs(store.data.list) do
        local c, url = carrier(p.n)
        table.insert(
            rows,
            K.tile({
                K.glyph(p.done and "package-off" or "truck-delivery", 20, p.done and K.muted or K.accent),
                K.col(
                    {
                        K.line(p.name ~= "" and p.name or p.n, 140, 13, p.done and K.muted or "on_surface", "bold"),
                        K.line(c .. ", added " .. K.ago(p.at), 140, 11, K.muted),
                    },
                    { gap = 0 }
                ),
                K.space(),
                K.icon("external-link", function()
                    K.open(url .. K.enc(p.n))
                end),
                K.icon(p.done and "trash" or "check", function()
                    if p.done then
                        table.remove(store.data.list, i)
                    else
                        p.done = true
                    end
                    store.save()
                    render()
                end),
            }, { key = p.n })
        )
    end
    if #rows == 0 then
        rows = {
            K.empty(
                "package",
                "Keep tracking numbers here and open the carrier's page in one click.",
                "Add a package",
                add
            ),
        }
    end
    K.show("package", "Packages", rows, { gap = 6, right = #store.data.list > 0 and { K.icon("plus", add) } or nil })
end

store.changed = render
K.every(60, render)
function update()
    K.tick()
end
