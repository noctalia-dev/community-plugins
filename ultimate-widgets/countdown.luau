--!nonstrict
local K = require("./lib/kit.luau")
local store = K.store("countdowns", { list = {} })
local editing = false
local render

local function parse(s)
    local y, m, d = s:match("^%s*(%d%d%d%d)[-./](%d%d?)[-./](%d%d?)%s*$")
    y, m, d = tonumber(y), tonumber(m), tonumber(d)
    if not y or m < 1 or m > 12 or d < 1 then
        return nil
    end
    local length = K.dayNumber(m == 12 and y + 1 or y, m == 12 and 1 or m + 1, 1) - K.dayNumber(y, m, 1)
    if d > length then
        return nil
    end
    return { y = y, m = m, d = d }
end

local function add()
    K.ask("New countdown", "calendar-plus", {
        { key = "name", label = "What are you waiting for?", placeholder = "Vacation" },
        { key = "date", label = "Date (year-month-day)", placeholder = os.date("%Y-12-31") },
    }, function(v)
        local d = parse(v.date)
        if not d or K.trim(v.name) == "" then
            return noctalia.notifyError(
                "Countdown not added",
                "It needs a name and a date like " .. os.date("%Y-12-31") .. "."
            )
        end
        d.name = K.trim(v.name)
        table.insert(store.data.list, d)
        store.save()
        render()
    end, "Add")
end

function render()
    local today = K.today()
    local list = {}
    for i, e in ipairs(store.data.list) do
        table.insert(list, { e = e, i = i, left = K.dayNumber(e.y, e.m, e.d) - today })
    end
    table.sort(list, function(a, b)
        if (a.left < 0) ~= (b.left < 0) then
            return b.left < 0
        end
        return math.abs(a.left) < math.abs(b.left)
    end)
    local rows = {}
    for i, it in ipairs(list) do
        local big = i == 1
        local left = it.left
        local word = left == 0 and "Today!" or (math.abs(left) == 1 and "day" or "days") .. (left < 0 and " ago" or "")
        table.insert(
            rows,
            K.tile({
                K.col(
                    {
                        K.line(it.e.name, 165, big and 16 or 13, "on_surface", "bold"),
                        K.note(
                            os.date(
                                "%a, %b %d, %Y",
                                os.time({ year = it.e.y, month = it.e.m, day = it.e.d, hour = 12 })
                            )
                        ),
                    },
                    { gap = 1 }
                ),
                K.space(),
                left ~= 0 and K.text(math.abs(left), big and 32 or 20, left < 0 and K.muted or K.accent, "heavy")
                    or nil,
                left == 0 and K.badge(word, "tertiary") or K.note(word),
                editing and K.icon("trash", function()
                    table.remove(store.data.list, it.i)
                    store.save()
                    render()
                end) or nil,
            }, { key = "c" .. it.i, fill = big and K.alpha(K.accent, 0.12) or K.soft })
        )
    end
    if #rows == 0 then
        rows = { K.empty("confetti", "Count down to a trip, a birthday or a release.", "Add a countdown", add) }
    end
    K.show(
        "calendar-time",
        "Countdown",
        rows,
        {
            gap = 6,
            right = #list > 0 and {
                K.icon(editing and "check" or "pencil", function()
                    editing = not editing
                    render()
                end),
                K.icon("plus", add),
            } or nil,
        }
    )
end

store.changed = render
K.every(30, render)
function update()
    K.tick()
end
