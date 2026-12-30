--!nonstrict
-- To Do — launcher provider (prefix /todo): type a task, Enter adds it at the
-- top of the list. Writing goes through storage.addFromOutside, the same path
-- as the bar widget's middle click.

local storage = require("./storage.luau")

local pending = nil -- text of the row on screen

function onQuery(query)
    pending = storage.cleanText(query)
    if pending == nil then
        launcher.setResults(query, { { title = noctalia.tr("launcher.hint"), glyph = "checklist" } })
        return
    end
    launcher.setResults(query, { { id = "add", title = pending, subtitle = noctalia.tr("launcher.add"), glyph = "plus" } })
end

function onActivate(id)
    if id ~= "add" or pending == nil then
        return
    end
    local text = pending
    pending = nil
    storage.addFromOutside(text)
end
