--!nonstrict
-- Pure helpers shared by service, panel and widgets.
-- Items are checklist entries: { id, title, date = "YYYY-MM-DD", done }.
-- (The list is still called "events" in calendar.json so old data keeps loading.)

local M = {}

M.COLOR = "primary"

function M.defaultData()
    return { version = 1, events = {} }
end

function M.dateKey(year, month, day)
    return string.format("%04d-%02d-%02d", year, month, day)
end

function M.trim(text)
    return (string.gsub(tostring(text or ""), "^%s*(.-)%s*$", "%1"))
end

-- Open items first, then by title.
function M.compareItems(a, b)
    local aDone = a.done == true
    local bDone = b.done == true
    if aDone ~= bDone then
        return bDone
    end
    return tostring(a.title) < tostring(b.title)
end

-- { ["2026-12-09"] = { item, ... } }
function M.itemsByDate(data)
    local byDate = {}
    if type(data) ~= "table" or type(data.events) ~= "table" then
        return byDate
    end
    for _, ev in ipairs(data.events) do
        if type(ev.date) == "string" then
            local list = byDate[ev.date]
            if list == nil then
                list = {}
                byDate[ev.date] = list
            end
            table.insert(list, ev)
        end
    end
    for _, list in pairs(byDate) do
        table.sort(list, M.compareItems)
    end
    return byDate
end

function M.openCount(list)
    local n = 0
    for _, ev in ipairs(list or {}) do
        if ev.done ~= true then n += 1 end
    end
    return n
end

-- Open items from today on. today is "YYYY-MM-DD".
function M.upcoming(data, limit, today)
    local out = {}
    if type(data) ~= "table" or type(data.events) ~= "table" then
        return out
    end
    for _, ev in ipairs(data.events) do
        if ev.done ~= true and type(ev.date) == "string" and ev.date >= today then
            table.insert(out, { id = ev.id, title = ev.title, date = ev.date, color = M.COLOR })
        end
    end
    table.sort(out, function(a, b)
        if a.date ~= b.date then
            return a.date < b.date
        end
        return tostring(a.title) < tostring(b.title)
    end)
    while #out > limit do
        table.remove(out)
    end
    return out
end

return M
