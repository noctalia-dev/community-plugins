--!nonstrict
local K = require("./lib/kit.luau")
local COLORS = { K.accent, "secondary", "tertiary", K.accent }

local function render()
    local t = os.date("*t")
    local day = (t.hour * 3600 + t.min * 60 + t.sec) / 86400
    local n, first = K.today(), K.dayNumber(t.year, 1, 1)
    local month = K.dayNumber(t.year, t.month, 1)
    local monthLength = K.dayNumber(t.month == 12 and t.year + 1 or t.year, t.month % 12 + 1, 1) - month
    local yearLength = K.dayNumber(t.year + 1, 1, 1) - first
    local items = {
        { "Day", day, K.span((1 - day) * 86400) .. " left" },
        { "Week", ((n + 3) % 7 + day) / 7, (6 - (n + 3) % 7) .. " days left" }, -- weeks start on Monday
        { os.date("%B"), (n - month + day) / monthLength, (monthLength - (n - month) - 1) .. " days left" },
        { tostring(t.year), (n - first + day) / yearLength, (yearLength - (n - first) - 1) .. " days left" },
    }
    local rows = {}
    for i, it in ipairs(items) do
        rows[i] = K.col(
            {
                K.row({
                    K.text(it[1], 13, "on_surface", "bold"),
                    K.note(it[3]),
                    K.space(),
                    K.text(math.floor(it[2] * 100) .. "%", 13, COLORS[i], "bold"),
                }),
                K.bar(it[2], COLORS[i], { height = 8, radius = K.r(4) }),
            },
            { gap = 4, key = it[1] }
        )
    end
    K.show("hourglass-high", "Time Progress", rows)
end

K.every(30, render)
function update()
    K.tick()
end
